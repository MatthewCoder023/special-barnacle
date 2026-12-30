-- Publish only the immutable text of an approved group petition.
-- The public identifier is distinct from the internal draft identifier.
create table petition_private.publications (
  id bigint generated always as identity primary key,
  petition_id bigint not null unique references petition_private.petitions(id) on delete cascade,
  published_by uuid references public.profiles(id) on delete set null,
  published_at timestamptz not null default clock_timestamp(),
  closed_by uuid references public.profiles(id) on delete set null,
  closed_at timestamptz,
  outcome text check (char_length(outcome) between 1 and 1000),
  final_supporters bigint,
  final_endorsements bigint,
  check ((closed_at is null and outcome is null and final_supporters is null and final_endorsements is null)
    or (closed_at is not null and outcome is not null and final_supporters is not null and final_endorsements is not null))
);
create index publications_publisher on petition_private.publications(published_by);
create index publications_closer on petition_private.publications(closed_by);

create table petition_private.supporters (
  publication_id bigint not null references petition_private.publications(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default clock_timestamp(),
  primary key (publication_id,user_id)
);
create index petition_supporter_user on petition_private.supporters(user_id);

create table petition_private.endorsements (
  publication_id bigint not null references petition_private.publications(id) on delete cascade,
  community_id uuid not null references public.communities(id) on delete cascade,
  endorsed_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default clock_timestamp(),
  primary key (publication_id,community_id)
);
create index petition_endorsing_group on petition_private.endorsements(community_id);
create index petition_endorsing_leader on petition_private.endorsements(endorsed_by);

-- No table policies or direct access. All client operations use checked RPCs.
alter table petition_private.publications enable row level security;
alter table petition_private.supporters enable row level security;
alter table petition_private.endorsements enable row level security;
revoke all on petition_private.publications, petition_private.supporters,
  petition_private.endorsements from public, anon, authenticated;
revoke all on sequence petition_private.publications_id_seq from public, anon, authenticated;

-- Keep older clients' vote status and response shape. Add a pointer only to
-- items already returned by the original group membership and draft checks.
create function petition_private.group_page(cid uuid, target bigint, before_id bigint)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  result jsonb;
  enriched jsonb;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  result := petition_private.page(cid,target,before_id);
  select coalesce(jsonb_agg(
    case when pub.id is null then row_item
      else row_item || jsonb_build_object('publication_id',pub.id,'closed_at',pub.closed_at)
    end order by ord), '[]') into enriched
  from jsonb_array_elements(result->'items') with ordinality as entries(row_item,ord)
  left join petition_private.publications pub on pub.petition_id = (row_item->>'id')::bigint;
  return jsonb_set(result,'{items}',enriched);
end;
$$;

create or replace function public.group_petitions(cid uuid, target bigint default null, before_id bigint default null)
returns jsonb language sql stable security invoker set search_path = '' as $$
  select petition_private.group_page(cid, target, before_id);
$$;

-- Public within EVyahe. Hide suspended groups and Tribes with an inactive parent.
create function petition_private.visible_group(cid uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (
    select 1 from public.communities g where g.id = cid and g.status = 'approved'
      and (g.parent_id is null or exists (select 1 from public.communities parent
        where parent.id = g.parent_id and parent.status = 'approved' and parent.parent_id is null))
  );
$$;

-- Explicit projection. No authors, private comments, ballots or supporter
-- identities. Only fetch long text and the caller's group choices on detail.
create function petition_private.directory(target bigint, before_id bigint, term text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  query_text text := lower(btrim(coalesce(term,'')));
  result jsonb;
begin
  if actor is null or not exists (select 1 from public.profiles where id = actor)
    then raise insufficient_privilege; end if;
  if char_length(query_text) > 140 then raise exception 'Search is too long.'; end if;
  with page as (
    select pub.id,pub.published_at,pub.closed_at,pub.outcome,
      pub.final_supporters,pub.final_endorsements,p.title,p.objective,
      case when target is not null then p.background end as background,
      case when target is not null then p.arguments end as arguments,
      p.deadline as approved_at, g.id as community_id, g.name as group_name
    from petition_private.publications pub
    join petition_private.petitions p on p.id = pub.petition_id
    join public.communities g on g.id = p.community_id
    where (target is null or pub.id = target)
      and (before_id is null or pub.id < before_id)
      and petition_private.visible_group(g.id)
      and (case when query_text ~ '^#[0-9]+$' then '#' || pub.id::text = query_text
        else query_text = '' or strpos(lower(p.title),query_text) > 0
          or strpos(lower(g.name),query_text) > 0 or strpos(lower(p.objective),query_text) > 0 end)
    order by pub.id desc limit 21
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,'community_id',a.community_id,'group_name',a.group_name,
    'title',a.title,'objective',a.objective,'background',a.background,'arguments',a.arguments,
    'approved_at',a.approved_at,'published_at',a.published_at,
    'closed_at',a.closed_at,'outcome',a.outcome,
    'supporters',coalesce(a.final_supporters,(select count(*) from petition_private.supporters s
      where s.publication_id = a.id)),
    'endorsements',coalesce(a.final_endorsements,(select count(*) from petition_private.endorsements e
      where e.publication_id = a.id and petition_private.visible_group(e.community_id))),
    'supported',exists (select 1 from petition_private.supporters s
      where s.publication_id = a.id and s.user_id = actor),
    'my_endorsements',case when target is not null then array(
      select e.community_id from petition_private.endorsements e
      join public.community_members m on m.community_id = e.community_id
        and m.user_id = actor and m.role = 'leader'
      where e.publication_id = a.id and public.is_leader(e.community_id)
    ) else array[]::uuid[] end
  ) order by a.id desc),'[]') into result from page a;
  return result;
end;
$$;

create function petition_private.act(action text, target bigint, cid uuid, expected integer, outcome text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  review jsonb;
  origin uuid;
  ended timestamptz;
  result bigint;
  final_note text;
begin
  if actor is null or not public.is_participant() then
    raise insufficient_privilege using message = 'Member account required.';
  end if;

  if action = 'publish' then
    if not public.is_leader(cid) then raise insufficient_privilege; end if;
    perform 1 from petition_private.petitions p
      where p.id = target and p.community_id = cid and p.revision = expected for update;
    if not found or not public.is_leader(cid) then raise insufficient_privilege; end if;
    -- Reuse the server's majority, deadline and quorum calculation. Never
    -- accept an outcome, status or vote count from the caller.
    review := petition_private.page(cid,target,null)->'items'->0;
    if review->>'status' is distinct from 'approved' then
      raise exception 'Only approved petitions can be published.';
    end if;
    insert into petition_private.publications(petition_id,published_by)
      values (target,actor) on conflict (petition_id) do nothing;
    select id into result from petition_private.publications where petition_id = target;
    return result;
  end if;

  -- Allow concurrent support while serializing closure against all changes.
  if action = 'close' then
    if not public.is_leader(cid) then raise insufficient_privilege; end if;
    perform 1 from petition_private.publications where id = target for update;
  else
    perform 1 from petition_private.publications where id = target for share;
  end if;
  select p.community_id, pub.closed_at into origin,ended
    from petition_private.publications pub join petition_private.petitions p on p.id = pub.petition_id
    where pub.id = target;
  if not found or not petition_private.visible_group(origin) or not public.is_participant()
    then raise insufficient_privilege; end if;
  if ended is not null then raise exception 'This petition has closed.'; end if;

  if action = 'support' then
    insert into petition_private.supporters(publication_id,user_id)
      values (target,actor) on conflict do nothing;
  elsif action = 'withdraw' then
    delete from petition_private.supporters where publication_id = target and user_id = actor;
  elsif action in ('endorse','revoke') then
    if cid = origin or not public.is_leader(cid) then raise insufficient_privilege; end if;
    if action = 'endorse' then
      insert into petition_private.endorsements(publication_id,community_id,endorsed_by)
        values (target,cid,actor) on conflict do nothing;
    else
      delete from petition_private.endorsements where publication_id = target and community_id = cid;
    end if;
  elsif action = 'close' then
    if cid is distinct from origin or not public.is_leader(origin) then raise insufficient_privilege; end if;
    final_note := regexp_replace(outcome, '^\s+|\s+$', '', 'g');
    if final_note is null or char_length(final_note) not between 1 and 1000 then
      raise exception 'Enter an outcome of up to 1000 characters.';
    end if;
    update petition_private.publications pub set closed_at = clock_timestamp(),
      closed_by = actor, outcome = final_note,
      final_supporters = (select count(*) from petition_private.supporters where publication_id = target),
      final_endorsements = (select count(*) from petition_private.endorsements e
        where e.publication_id = target and petition_private.visible_group(e.community_id))
      where pub.id = target;
  else
    raise exception 'Unknown petition action.';
  end if;
  return target;
end;
$$;

create function public.community_petitions(target bigint default null, before_id bigint default null, term text default '')
returns jsonb language sql stable security invoker set search_path = '' as $$
  select petition_private.directory(target,before_id,term);
$$;
create function public.change_public_petition(action text, target bigint, cid uuid default null,
  expected integer default null, outcome text default null)
returns bigint language sql security invoker set search_path = '' as $$
  select petition_private.act(action,target,cid,expected,outcome);
$$;

revoke execute on function petition_private.visible_group,petition_private.group_page,
  petition_private.directory,petition_private.act,public.community_petitions,
  public.change_public_petition,public.group_petitions from public,anon,authenticated;
grant execute on function petition_private.group_page,petition_private.directory,
  petition_private.act,public.community_petitions,public.change_public_petition,
  public.group_petitions to authenticated;
