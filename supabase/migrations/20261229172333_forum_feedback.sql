-- Forum votes stay separate from group helpful_votes, which intentionally
-- have different eligibility and visibility rules.
create schema if not exists forum_private;
revoke all on schema forum_private from public, anon;
grant usage on schema forum_private to authenticated;

create table forum_private.ratings (
  id bigint generated always as identity primary key,
  post_id uuid references public.forum_posts(id) on delete cascade,
  reply_id uuid references public.forum_replies(id) on delete cascade,
  voter_id uuid not null references public.profiles(id) on delete cascade,
  rating text not null check (rating in ('helpful','credible')),
  check (num_nonnulls(post_id,reply_id) = 1)
);
create unique index forum_post_vote on forum_private.ratings(post_id,voter_id,rating)
  where post_id is not null;
create unique index forum_reply_vote on forum_private.ratings(reply_id,voter_id,rating)
  where reply_id is not null;
create index forum_voter on forum_private.ratings(voter_id);
alter table forum_private.ratings enable row level security;
revoke all on forum_private.ratings from public, anon, authenticated;

-- Forum reports use the platform queue. Prevent direct creation, changes
-- to the target of an existing report, and bypassing the decision log.
alter table public.content_reports drop constraint content_reports_content_type_check,
  add constraint content_reports_content_type_check check (
    content_type in ('discussion','reply','review','concern','forum_post','forum_reply')
  );
create unique index one_forum_report on public.content_reports(content_type,content_id,reporter_id)
  where content_type in ('forum_post','forum_reply');
create policy "Forum reports require submission function" on public.content_reports
  as restrictive for insert to authenticated
  with check (content_type not in ('forum_post','forum_reply'));
create policy "Forum decisions require review function" on public.content_reports
  as restrictive for update to authenticated
  using (content_type not in ('forum_post','forum_reply'))
  with check (content_type not in ('forum_post','forum_reply'));

-- Lock the actual contribution through the write. A concurrent deletion
-- either wins before this check or closes the submitted report on deletion.
create function forum_private.check_target(kind text, target uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  author uuid;
  heading text;
begin
  if kind = 'forum_post' then
    select p.author_id,p.title into author,heading from public.forum_posts p
      where p.id=target for key share;
  elsif kind = 'forum_reply' then
    select r.author_id,p.title into author,heading from public.forum_replies r
      join public.forum_posts p on p.id=r.post_id where r.id=target for key share of r;
  end if;
  if auth.uid() is null or author is null or author=auth.uid() then
    raise exception 'Contribution unavailable.' using errcode='42501';
  end if;
  return heading;
end;
$$;
revoke all on function forum_private.check_target(text,uuid) from public,anon,authenticated;

-- Aggregate only current verified members. Never expose the list of voters.
create function forum_private.feedback(kind text, target uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'helpful',count(*) filter (where v.rating='helpful'),
    'credible',count(*) filter (where v.rating='credible'),
    'my_helpful',coalesce(bool_or(v.rating='helpful' and v.voter_id=auth.uid()),false),
    'my_credible',coalesce(bool_or(v.rating='credible' and v.voter_id=auth.uid()),false),
    'reported',exists(select 1 from public.content_reports c
      where c.content_type in ('forum_post','forum_reply') and c.content_type=kind
        and c.content_id=target and c.reporter_id=auth.uid())
  )
  from forum_private.ratings v join public.profiles p on p.id=v.voter_id
  where auth.uid() is not null and p.role='member' and p.verification='verified'
    and ((kind='forum_post' and v.post_id=target) or (kind='forum_reply' and v.reply_id=target));
$$;

-- Use the desired state instead of a toggle so retrying a request is safe.
create function forum_private.rate(kind text, target uuid, signal text, selected boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if selected is null or signal is null or signal not in ('helpful','credible')
    or not exists (select 1 from public.profiles p where p.id=auth.uid()
      and p.role='member' and p.verification='verified') then
    raise exception 'Rating unavailable.' using errcode='42501';
  end if;
  perform forum_private.check_target(kind,target);
  if selected then
    insert into forum_private.ratings(post_id,reply_id,voter_id,rating)
      values(case when kind='forum_post' then target end,
             case when kind='forum_reply' then target end,auth.uid(),signal)
      on conflict do nothing;
  else
    delete from forum_private.ratings v where v.voter_id=auth.uid() and v.rating=signal
      and ((kind='forum_post' and v.post_id=target) or (kind='forum_reply' and v.reply_id=target));
  end if;
  return forum_private.feedback(kind,target);
end;
$$;

create function forum_private.report(kind text, target uuid, complaint text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  heading text;
begin
  if complaint is null or complaint not in
    ('Misleading information','Spam or selling','Harassment or abuse','Inappropriate content','Off-topic') then
    raise exception 'Choose a report reason.' using errcode='22023';
  end if;
  heading := forum_private.check_target(kind,target);
  insert into public.content_reports(reporter_id,content_type,content_id,content_title,reason,status)
    values(auth.uid(),kind,target,heading,complaint,'escalated')
    on conflict do nothing;
  return found;
end;
$$;

-- Covers duplicate reports by different readers and cascaded reply removals.
create function forum_private.close_reports() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.content_reports set status='removed'
    where content_type=tg_argv[0] and content_id=old.id and status='escalated';
  return null;
end;
$$;
revoke all on function forum_private.close_reports() from public, anon, authenticated;
create trigger close_forum_post_reports after delete on public.forum_posts
  for each row execute function forum_private.close_reports('forum_post');
create trigger close_forum_reply_reports after delete on public.forum_replies
  for each row execute function forum_private.close_reports('forum_reply');

create function forum_private.review(rid uuid, remove_content boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  item public.content_reports;
begin
  if not public.is_admin() or remove_content is null then
    raise exception 'Administrator required.' using errcode='42501';
  end if;
  select * into item from public.content_reports where id=rid and status='escalated'
    and community_id is null and content_type in ('forum_post','forum_reply');
  if not found then
    raise exception 'Report already handled or unavailable.' using errcode='P0002';
  end if;
  if remove_content then
    -- Serialize removal before locking any report rows, including siblings.
    if item.content_type='forum_post' then
      perform 1 from public.forum_posts where id=item.content_id for update;
    else
      perform 1 from public.forum_replies where id=item.content_id for update;
    end if;
    if not found then
      raise exception 'Contribution unavailable.' using errcode='P0002';
    end if;
  end if;
  update public.content_reports set status=case when remove_content then 'removed' else 'dismissed' end
    where id=rid and status='escalated' and content_id=item.content_id and content_type=item.content_type;
  if not found then
    raise exception 'Report already handled.' using errcode='P0002';
  end if;
  if remove_content then
    if item.content_type='forum_post' then
      delete from public.forum_posts where id=item.content_id;
    else
      delete from public.forum_replies where id=item.content_id;
    end if;
  end if;
  insert into public.audit_log(actor_id,action) values(auth.uid(),
    (case when remove_content then 'Removed ' else 'Dismissed report on ' end)
      ||item.content_type||' '||item.content_id||' (report '||rid||')');
end;
$$;

-- Decorate only the bounded Stage 12G pages. Keep the old endpoints available
-- to existing clients. All post and reply reads still pass through their RLS.
create function public.forum_feed_with_feedback(
  search_text text default '', topic text default null, unanswered boolean default false,
  before_time timestamptz default null, before_id uuid default null
) returns setof jsonb language sql stable security invoker set search_path = '' as $$
  select to_jsonb(p) || jsonb_build_object('feedback',forum_private.feedback('forum_post',p.id))
    from public.forum_feed(search_text,topic,unanswered,before_time,before_id) p
    order by p.created_at desc,p.id desc;
$$;

create function public.forum_thread_with_feedback(
  target uuid, before_time timestamptz default null, before_id uuid default null
) returns jsonb language sql stable security invoker set search_path = '' as $$
  with thread as materialized (select public.forum_thread(target,before_time,before_id) as data)
  select jsonb_build_object(
    'post', (data->'post') || jsonb_build_object('feedback',forum_private.feedback('forum_post',target)),
    'replies', coalesce((select jsonb_agg(r || jsonb_build_object(
      'feedback',forum_private.feedback('forum_reply',(r->>'id')::uuid)) order by pos)
      from jsonb_array_elements(data->'replies') with ordinality as items(r,pos)), '[]'::jsonb)
  ) from thread where data is not null;
$$;

create function public.set_forum_rating(kind text, target uuid, signal text, selected boolean)
returns jsonb language sql security invoker set search_path = '' as $$
  select forum_private.rate(kind,target,signal,selected);
$$;
create function public.report_forum_content(kind text, target uuid, complaint text)
returns boolean language sql security invoker set search_path = '' as $$
  select forum_private.report(kind,target,complaint);
$$;
create function public.review_forum_report(rid uuid, remove_content boolean)
returns void language sql security invoker set search_path = '' as $$
  select forum_private.review(rid,remove_content);
$$;

revoke all on function
  forum_private.feedback(text,uuid),forum_private.rate(text,uuid,text,boolean),
  forum_private.report(text,uuid,text),forum_private.review(uuid,boolean),
  public.forum_feed_with_feedback(text,text,boolean,timestamptz,uuid),
  public.forum_thread_with_feedback(uuid,timestamptz,uuid),
  public.set_forum_rating(text,uuid,text,boolean),public.report_forum_content(text,uuid,text),
  public.review_forum_report(uuid,boolean) from public,anon;
grant execute on function
  forum_private.feedback(text,uuid),forum_private.rate(text,uuid,text,boolean),
  forum_private.report(text,uuid,text),forum_private.review(uuid,boolean),
  public.forum_feed_with_feedback(text,text,boolean,timestamptz,uuid),
  public.forum_thread_with_feedback(uuid,timestamptz,uuid),
  public.set_forum_rating(text,uuid,text,boolean),public.report_forum_content(text,uuid,text),
  public.review_forum_report(uuid,boolean) to authenticated;
