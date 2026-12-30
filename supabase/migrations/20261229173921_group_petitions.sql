-- Internal group petitions only. Keep established polls and their editable
-- outcomes independent. No raw ballots or drafts enter the public snapshot.
create schema petition_private;
revoke all on schema petition_private from public, anon, authenticated;
grant usage on schema petition_private to authenticated;

create table petition_private.petitions (
  id bigint generated always as identity primary key,
  community_id uuid not null references public.communities(id) on delete cascade,
  author_id uuid references public.profiles(id) on delete set null,
  title text not null check (char_length(title) between 1 and 140),
  objective text not null check (char_length(objective) between 1 and 500),
  background text not null check (char_length(background) between 1 and 3000),
  arguments text not null check (char_length(arguments) between 1 and 3000),
  revision integer not null default 1,
  phase text not null default 'draft' check (phase in ('draft','review','voting')),
  created_at timestamptz not null default clock_timestamp(),
  quorum integer check (quorum > 0),
  deadline timestamptz,
  check ((phase = 'voting' and quorum is not null and deadline is not null)
      or (phase <> 'voting' and quorum is null and deadline is null))
);
create index petitions_group_page on petition_private.petitions(community_id, id desc);
create index petitions_author on petition_private.petitions(author_id);

create table petition_private.comments (
  id bigint generated always as identity primary key,
  petition_id bigint not null references petition_private.petitions(id) on delete cascade,
  revision integer not null,
  author_id uuid references public.profiles(id) on delete set null,
  body text not null check (char_length(body) between 1 and 2000),
  created_at timestamptz not null default clock_timestamp()
);
create index petition_discussion on petition_private.comments(petition_id, revision, id desc);
create index petition_comment_author on petition_private.comments(author_id);

-- A valid vote remains counted if the voter subsequently leaves or deletes
-- their account. The identity is never returned by the read function.
create table petition_private.ballots (
  id bigint generated always as identity primary key,
  petition_id bigint not null references petition_private.petitions(id) on delete cascade,
  voter_id uuid references public.profiles(id) on delete set null,
  approve boolean not null,
  unique (petition_id, voter_id)
);
create index petition_voter on petition_private.ballots(voter_id);

-- Default-deny RLS, including for managers. Only checked functions have access.
alter table petition_private.petitions enable row level security;
alter table petition_private.comments enable row level security;
alter table petition_private.ballots enable row level security;
revoke all on all tables in schema petition_private from public, anon, authenticated;
revoke all on all sequences in schema petition_private from public, anon, authenticated;

create function petition_private.electorate(cid uuid) returns integer
language sql stable set search_path = '' as $$
  select count(*)::integer
  from public.community_members m
  join public.profiles u on u.id = m.user_id and u.role = 'member'
  join public.communities g on g.id = m.community_id
  where m.community_id = cid and (g.parent_id is null or exists (
    select 1 from public.community_members pm
    where pm.community_id = g.parent_id and pm.user_id = m.user_id
  ));
$$;

-- Keyset pagination with one extra row. A target selects a single petition
-- and pages its current discussion instead. Results depend on server time.
create function petition_private.page(cid uuid, target bigint, before_id bigint)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  manager boolean;
  items jsonb;
  discussion jsonb := '[]';
begin
  if not (public.is_participant() and public.is_member(cid)) then
    raise insufficient_privilege using message = 'Group membership required.';
  end if;
  manager := public.can_manage(cid);
  with visible as (
    select p.* from petition_private.petitions p
    where p.community_id = cid
      and (p.phase <> 'draft' or p.author_id = actor or manager)
      and (case when target is null then before_id is null or p.id < before_id
                else p.id = target end)
    order by p.id desc limit 21
  )
  select coalesce(jsonb_agg((to_jsonb(p) - 'phase') || jsonb_build_object(
    'status', case when p.deadline <= statement_timestamp() then
        case when b.turnout >= p.quorum and b.yes_votes * 2 > b.turnout
             then 'approved' else 'rejected' end else p.phase end,
    'total_votes', b.turnout,
    'approvals', case when p.deadline <= statement_timestamp() then b.yes_votes end,
    'my_vote', b.mine,
    'comment_count', (select count(*) from petition_private.comments d
      where d.petition_id = p.id and d.revision = p.revision)
  ) order by p.id desc), '[]') into items
  from visible p cross join lateral (
    select count(*) as turnout, count(*) filter (where v.approve) as yes_votes,
      bool_or(v.approve) filter (where v.voter_id = actor) as mine
    from petition_private.ballots v where v.petition_id = p.id
  ) b;

  if target is not null and jsonb_array_length(items) = 1 then
    select coalesce(jsonb_agg(d order by d.id desc), '[]') into discussion from (
      select id, author_id, body, created_at from petition_private.comments
      where petition_id = target and revision = (items->0->>'revision')::integer
        and (before_id is null or id < before_id)
      order by id desc limit 21
    ) d;
  end if;
  return jsonb_build_object('items', items, 'comments', discussion,
    'eligible', petition_private.electorate(cid), 'server_time', statement_timestamp());
end;
$$;

create function petition_private.change(cid uuid, action text, target bigint,
  expected integer, details jsonb)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  p petition_private.petitions%rowtype;
  manager boolean;
  proposer boolean;
  minimum integer;
  heading text;
  goal text;
  context_text text;
  reasons text;
  note text;
begin
  if not (public.is_participant() and public.is_member(cid)) then
    raise insufficient_privilege using message = 'Group membership required.';
  end if;
  if action is distinct from 'create' then
    select * into p from petition_private.petitions
    where id = target and community_id = cid for update;
    if not found or not (public.is_participant() and public.is_member(cid)) or
       (p.phase = 'draft' and p.author_id is distinct from actor and not public.can_manage(cid)) then
      raise insufficient_privilege using message = 'Petition unavailable.';
    end if;
    if p.revision is distinct from expected then
      raise exception 'This petition changed. Refresh and try again.';
    end if;
  end if;
  manager := public.can_manage(cid);
  proposer := manager or (select members_can_propose from public.communities where id = cid);

  if action in ('create','edit','submit','redraft') and
      (not proposer or (action <> 'create' and p.author_id is distinct from actor and not manager)) then
    raise insufficient_privilege using message = 'Cannot manage this petition.';
  end if;

  if action in ('create','edit') then
    if jsonb_typeof(details->'title') is distinct from 'string'
      or jsonb_typeof(details->'objective') is distinct from 'string'
      or jsonb_typeof(details->'background') is distinct from 'string'
      or jsonb_typeof(details->'arguments') is distinct from 'string' then
      raise exception 'Complete all petition fields.';
    end if;
    heading := regexp_replace(details->>'title', '^\s+|\s+$', '', 'g');
    goal := regexp_replace(details->>'objective', '^\s+|\s+$', '', 'g');
    context_text := regexp_replace(details->>'background', '^\s+|\s+$', '', 'g');
    reasons := regexp_replace(details->>'arguments', '^\s+|\s+$', '', 'g');
    if action = 'create' and target is null then
      insert into petition_private.petitions(community_id, author_id, title, objective, background, arguments)
      values (cid, actor, heading, goal, context_text, reasons) returning id into target;
    elsif action = 'edit' and p.phase = 'draft' then
      update petition_private.petitions set title = heading, objective = goal,
        background = context_text, arguments = reasons, revision = revision + 1 where id = target;
    else
      raise exception 'Only drafts can be edited.';
    end if;
  elsif action = 'submit' and p.phase = 'draft' then
    update petition_private.petitions set phase = 'review' where id = target;
  elsif action = 'redraft' and p.phase = 'review' then
    -- The next review cannot inherit discussion from a previous revision.
    update petition_private.petitions set phase = 'draft', revision = revision + 1 where id = target;
  elsif action = 'comment' and p.phase = 'review' then
    if jsonb_typeof(details->'body') is distinct from 'string' then
      raise exception 'Enter a comment.';
    end if;
    note := regexp_replace(details->>'body', '^\s+|\s+$', '', 'g');
    insert into petition_private.comments(petition_id, revision, author_id, body)
      values (target, expected, actor, note);
  elsif action = 'start' and p.phase = 'review' and manager then
    if not exists (select 1 from petition_private.comments
        where petition_id = target and revision = expected) then
      raise exception 'Discuss the petition before opening the vote.';
    end if;
    minimum := (details->>'quorum')::integer;
    if minimum is null or minimum < 1 or minimum > petition_private.electorate(cid) then
      raise exception 'Choose a valid minimum turnout.';
    end if;
    update petition_private.petitions set phase = 'voting', quorum = minimum,
      deadline = clock_timestamp() + interval '168 hours' where id = target;
  elsif action = 'vote' and p.phase = 'voting' and p.deadline > clock_timestamp()
      and jsonb_typeof(details->'approve') = 'boolean' then
    insert into petition_private.ballots(petition_id, voter_id, approve)
      values (target, actor, (details->>'approve')::boolean)
      on conflict (petition_id, voter_id) do update set approve = excluded.approve;
  else
    raise exception 'Action unavailable. Refresh this petition.';
  end if;
  return target;
end;
$$;

create function public.group_petitions(cid uuid, target bigint default null, before_id bigint default null)
returns jsonb language sql stable security invoker set search_path = '' as $$
  select petition_private.page(cid, target, before_id);
$$;
create function public.change_petition(cid uuid, action text, target bigint default null,
  expected integer default null, details jsonb default '{}'::jsonb)
returns bigint language sql security invoker set search_path = '' as $$
  select petition_private.change(cid, action, target, expected, details);
$$;

revoke execute on all functions in schema petition_private from public, anon, authenticated;
revoke execute on function public.group_petitions, public.change_petition from public, anon, authenticated;
grant execute on function petition_private.page, petition_private.change,
  public.group_petitions, public.change_petition to authenticated;
