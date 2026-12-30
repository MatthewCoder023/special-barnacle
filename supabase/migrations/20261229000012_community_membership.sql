-- Keep existing memberships and role names. An officer is a delegated
-- moderator, while only a leader (or a platform admin) can change rules.
create or replace function public.is_member(cid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.community_members m
    join public.communities c on c.id = m.community_id
    where c.id = cid and c.status = 'approved' and m.user_id = auth.uid()
      and (c.parent_id is null or exists (
        select 1 from public.community_members pm
        join public.communities p on p.id = pm.community_id
        where p.id = c.parent_id and p.status = 'approved' and p.parent_id is null
          and pm.user_id = m.user_id
      ))
  );
$$;

-- A pending creator can still see the pending group in My communities.
alter policy "members read their group's members" on public.community_members
  using (public.is_member(community_id) or public.is_admin()
    or (user_id = auth.uid() and role = 'leader' and exists (
      select 1 from public.communities c
      where c.id = community_id and c.status = 'pending' and c.created_by = auth.uid()
    )));

create or replace function public.can_manage(cid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_participant() and public.is_member(cid) and exists (
    select 1 from public.community_members
    where community_id = cid and user_id = auth.uid() and role in ('leader', 'officer')
  );
$$;

create or replace function public.is_leader(cid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_participant() and public.is_member(cid) and exists (
    select 1 from public.community_members
    where community_id = cid and user_id = auth.uid() and role = 'leader'
  );
$$;

alter policy "managers and admin update communities" on public.communities
  using (public.is_leader(id) or public.is_admin())
  with check (public.is_leader(id) or public.is_admin());

alter policy "leader assigns roles" on public.community_members
  using (public.is_admin() or (public.is_leader(community_id)
    and user_id <> auth.uid() and role <> 'leader'))
  with check (public.is_admin() or (public.is_leader(community_id)
    and user_id <> auth.uid() and role in ('member', 'officer')));

alter policy "leave or be removed" on public.community_members
  using (
    public.is_admin()
    or (role <> 'leader' and (user_id = auth.uid() or public.is_leader(community_id)))
    or (role = 'member' and public.can_manage(community_id))
  );

-- Changing an existing ballot needs the same active membership as casting it.
alter policy "members change vote while open" on public.votes
  using (user_id = auth.uid() and public.is_participant() and exists (
    select 1 from public.proposals p
    where p.id = proposal_id and not p.closed and p.deadline > now()
      and public.is_member(p.community_id)
  ))
  with check (user_id = auth.uid() and public.is_participant() and exists (
    select 1 from public.proposals p
    where p.id = proposal_id and not p.closed and p.deadline > now()
      and public.is_member(p.community_id)
  ));

-- RLS checks the actor. This trigger also checks the applicant, including
-- when a different person admits them. Hold the relevant rows until commit
-- so a cancelled request or lost parent membership cannot race admission.
create function public.guard_community_entry() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  grp public.communities%rowtype;
  applicant public.profiles%rowtype;
  requesting boolean := tg_table_name = 'join_requests';
begin
  if auth.uid() is null or public.is_admin() then return new; end if;
  -- Check the actor before looking up a different person's private rows.
  if new.user_id <> auth.uid() and (requesting or not public.can_manage(new.community_id)) then
    raise exception 'Cannot review this request.' using errcode = '42501';
  end if;

  select * into strict grp from public.communities where id = new.community_id for share;
  if grp.parent_id is not null then
    perform 1 from public.community_members m
      join public.communities p on p.id = m.community_id
      where p.id = grp.parent_id and p.status = 'approved' and p.parent_id is null
        and m.user_id = new.user_id for share;
    if not found then
      raise exception 'Join the parent community first.' using errcode = '42501';
    end if;
  end if;

  if not requesting then
    -- Only add_community_leader can insert a leader for a regular user.
    -- Keep the existing creator workflow, including pending groups.
    if new.role = 'leader' then return new; end if;
    new.joined_at := now();
  end if;

  select * into strict applicant from public.profiles where id = new.user_id for share;
  if grp.status <> 'approved'
    or (grp.requires_verification and applicant.verification <> 'verified')
    or (applicant.role <> 'member' and not (
      applicant.role = 'guest' and grp.join_policy = 'open' and not requesting
      and new.user_id = auth.uid()
    ))
  then
    raise exception 'Ineligible for membership.' using errcode = '42501';
  end if;

  if requesting then
    if grp.join_policy <> 'approval' or public.is_member(grp.id) then
      raise exception 'Cannot request membership.' using errcode = '42501';
    end if;
    new.created_at := now();
  elsif new.user_id <> auth.uid() then
    perform 1 from public.join_requests
      where community_id = grp.id and user_id = new.user_id for update;
    if not found then
      raise exception 'A pending request is required.' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

create trigger guard_community_entry before insert on public.community_members
  for each row execute function public.guard_community_entry();
create trigger guard_join_request before insert on public.join_requests
  for each row execute function public.guard_community_entry();

create function public.guard_membership_update() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or public.is_admin() then return new; end if;
  if (new.community_id, new.user_id, new.joined_at) is distinct from
     (old.community_id, old.user_id, old.joined_at) then
    raise exception 'Only the role may be changed.' using errcode = '42501';
  end if;
  if new.role = 'officer' then
    perform 1 from public.profiles u
      join public.communities c on c.id = new.community_id
      where u.id = new.user_id and u.role = 'member'
        and (c.parent_id is null or exists (
          select 1 from public.community_members m
          where m.community_id = c.parent_id and m.user_id = u.id
        ))
      for share of u;
    if not found then
      raise exception 'Only members can be officers.' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

create trigger guard_membership_update before update on public.community_members
  for each row execute function public.guard_membership_update();

-- Finish approval after insertion so notify_request_declined sees the member.
-- Parent revocation also covers private tribes invisible to the caller.
create function public.sync_community_membership() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    delete from public.join_requests
      where community_id = new.community_id and user_id = new.user_id;
    return new;
  end if;

  if auth.uid() is not null and not public.is_admin() and exists (
    select 1 from public.communities t
    join public.community_members m on m.community_id = t.id
    where t.parent_id = old.community_id and m.user_id = old.user_id
      and m.role = 'leader'
  ) then
    raise exception 'Reassign tribe leadership before leaving the community.';
  end if;
  -- An older client could have left a request behind on admission.
  delete from public.join_requests
    where community_id = old.community_id and user_id = old.user_id;
  delete from public.join_requests r using public.communities t
    where t.parent_id = old.community_id and t.id = r.community_id
      and r.user_id = old.user_id;
  delete from public.community_members m using public.communities t
    where t.parent_id = old.community_id and t.id = m.community_id
      and m.user_id = old.user_id;
  return old;
end;
$$;

create trigger sync_community_membership after insert or delete on public.community_members
  for each row execute function public.sync_community_membership();

-- A request cancelled by losing parent access isn't a moderator decision.
drop trigger notify_request_declined on public.join_requests;
create trigger notify_request_declined after delete on public.join_requests
  for each row when (pg_trigger_depth() = 0)
  execute function public.notify_request_declined();

revoke execute on function
  public.guard_community_entry(),
  public.guard_membership_update(),
  public.sync_community_membership()
from public, anon, authenticated;
