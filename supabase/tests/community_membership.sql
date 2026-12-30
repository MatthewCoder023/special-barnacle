-- Run after migrations as postgres in a disposable Supabase database.
-- All operations under test use authenticated RLS and synthetic identities.
begin;
insert into auth.users (id, email, raw_user_meta_data)
select ('12000000-0000-4000-8000-00000000000' || n)::uuid,
       'community-12a-' || n || '@example.invalid',
       case when n = 5 then '{"role":"guest"}' else '{}' end::jsonb
from generate_series(1, 6) as n;
update public.profiles set role = 'admin' where id = '12000000-0000-4000-8000-000000000006';

set local role authenticated;
do $$
declare
  leader_id constant uuid := '12000000-0000-4000-8000-000000000001';
  officer_id constant uuid := '12000000-0000-4000-8000-000000000002';
  peer_id constant uuid := '12000000-0000-4000-8000-000000000003';
  driver_id constant uuid := '12000000-0000-4000-8000-000000000004';
  guest_id constant uuid := '12000000-0000-4000-8000-000000000005';
  admin_id constant uuid := '12000000-0000-4000-8000-000000000006';
  root_id uuid := gen_random_uuid();
  tribe_id uuid := gen_random_uuid();
  other_id uuid := gen_random_uuid();
  ballot_id uuid := gen_random_uuid();
begin
  perform set_config('request.jwt.claim.sub', leader_id::text, true);
  insert into public.communities (id, name, type, status)
    values (root_id, 'Metro drivers', 'region', 'approved');
  if public.can_manage(root_id) or public.is_member(root_id) or not exists (
    select 1 from public.community_members where community_id = root_id and role = 'leader'
  ) then raise exception 'Pending creator access is incorrect'; end if;
  begin
    insert into public.communities (name, type, parent_id) values ('Too soon', 'model', root_id);
    raise exception 'Pending group created a tribe';
  exception when insufficient_privilege then null;
  end;

  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  update public.communities set status = 'approved' where id = root_id;
  if not found then raise exception 'Admin approval failed'; end if;

  perform set_config('request.jwt.claim.sub', guest_id::text, true);
  insert into public.community_members (community_id, user_id) values (root_id, guest_id);
  perform set_config('request.jwt.claim.sub', officer_id::text, true);
  insert into public.community_members (community_id, user_id) values (root_id, officer_id);
  perform set_config('request.jwt.claim.sub', peer_id::text, true);
  insert into public.community_members (community_id, user_id) values (root_id, peer_id);
  begin
    insert into public.community_members (community_id, user_id) values (root_id, driver_id);
    raise exception 'Member admitted another user';
  exception when insufficient_privilege then null;
  end;
  update public.community_members set role = 'officer'
    where community_id = root_id and user_id = peer_id;
  if found then raise exception 'Member promoted self'; end if;

  perform set_config('request.jwt.claim.sub', leader_id::text, true);
  if not public.is_leader(root_id) then raise exception 'Leader not activated'; end if;
  begin
    insert into public.community_members (community_id, user_id) values (root_id, driver_id);
    raise exception 'Leader admitted a non-applicant';
  exception when insufficient_privilege then null;
  end;
  begin
    update public.community_members set user_id = driver_id
      where community_id = root_id and user_id = peer_id;
    raise exception 'Leader moved a membership';
  exception when insufficient_privilege then null;
  end;
  begin
    update public.community_members set role = 'officer'
      where community_id = root_id and user_id = guest_id;
    raise exception 'Guest made officer';
  exception when insufficient_privilege then null;
  end;
  update public.community_members set role = 'officer'
    where community_id = root_id and user_id in (officer_id, peer_id);
  update public.community_members set role = 'member'
    where community_id = root_id and user_id = peer_id;
  if not found then raise exception 'Leader could not revoke officer role'; end if;
  update public.community_members set role = 'officer'
    where community_id = root_id and user_id = peer_id;
  if not found then raise exception 'Leader could not restore officer role'; end if;
  perform set_config('request.jwt.claim.sub', peer_id::text, true);
  if (select count(*) from public.notifications where title = 'Role updated'
      and body = 'You are now a Co-Leader of Metro drivers.') <> 2
    or (select count(*) from public.notifications where title = 'Role updated'
      and body = 'You are now a member of Metro drivers.') <> 1 then
    raise exception 'Role notifications did not match the changes';
  end if;
  if not public.can_manage(root_id) or public.is_leader(root_id) or public.is_admin() then
    raise exception 'Co-Leader permissions are incorrect';
  end if;
  perform set_config('request.jwt.claim.sub', leader_id::text, true);
  delete from public.community_members where community_id = root_id and user_id = leader_id;
  if found then raise exception 'Leader left without reassignment'; end if;
  update public.communities set join_policy = 'approval', requires_verification = true
    where id = root_id;
  if not found then raise exception 'Leader could not change rules'; end if;

  perform set_config('request.jwt.claim.sub', officer_id::text, true);
  if not public.can_manage(root_id) or public.is_leader(root_id) then
    raise exception 'Officer access is incorrect';
  end if;
  update public.communities set requires_verification = false where id = root_id;
  if found then raise exception 'Officer changed rules'; end if;
  update public.community_members set role = 'member'
    where community_id = root_id and user_id = peer_id;
  if found then raise exception 'Officer reassigned peer'; end if;
  delete from public.community_members
    where community_id = root_id and user_id in (leader_id, peer_id);
  if found then raise exception 'Officer removed another manager'; end if;
  delete from public.community_members where community_id = root_id and user_id = guest_id;
  if not found then raise exception 'Officer could not remove ordinary member'; end if;
  insert into public.communities (id, parent_id, name, type, join_policy)
    values (tribe_id, root_id, 'Convoys', 'interest', 'open'),
           (other_id, root_id, 'Road trips', 'interest', 'approval');
  begin
    insert into public.communities (parent_id, name, type) values (tribe_id, 'Nested', 'model');
    raise exception 'A tribe created a nested tribe';
  exception when insufficient_privilege then null;
  end;

  perform set_config('request.jwt.claim.sub', driver_id::text, true);
  begin
    insert into public.community_members (community_id, user_id) values (tribe_id, driver_id);
    raise exception 'Tribe bypassed parent membership';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.join_requests (community_id, user_id) values (root_id, driver_id);
    raise exception 'Unverified application accepted';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  update public.profiles set verification = 'verified' where id = driver_id;
  perform set_config('request.jwt.claim.sub', driver_id::text, true);
  insert into public.join_requests (community_id, user_id) values (root_id, driver_id);
  delete from public.join_requests where community_id = root_id and user_id = driver_id;
  perform set_config('request.jwt.claim.sub', officer_id::text, true);
  begin
    insert into public.community_members (community_id, user_id) values (root_id, driver_id);
    raise exception 'Cancelled request was accepted';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub', driver_id::text, true);
  insert into public.join_requests (community_id, user_id) values (root_id, driver_id);
  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  update public.profiles set verification = 'none' where id = driver_id;
  perform set_config('request.jwt.claim.sub', officer_id::text, true);
  begin
    insert into public.community_members (community_id, user_id) values (root_id, driver_id);
    raise exception 'Approval ignored lost verification';
  exception when insufficient_privilege then null;
  end;
  if not exists (select 1 from public.join_requests where community_id = root_id and user_id = driver_id)
    then raise exception 'Failed approval lost the request'; end if;

  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  update public.profiles set verification = 'verified' where id = driver_id;
  perform set_config('request.jwt.claim.sub', officer_id::text, true);
  insert into public.community_members (community_id, user_id) values (root_id, driver_id);
  if exists (select 1 from public.join_requests where community_id = root_id and user_id = driver_id)
    then raise exception 'Approval left a request behind'; end if;
  insert into public.proposals (id, community_id, author_id, title, options, quorum, deadline)
    values (ballot_id, root_id, officer_id, 'Which day?', array['Sat','Sun'], 1, now() + interval '1 day');

  perform set_config('request.jwt.claim.sub', driver_id::text, true);
  if (select count(*) from public.notifications where title = 'Request approved') <> 1
    then raise exception 'Missing or duplicate approval notification'; end if;
  begin
    insert into public.join_requests (community_id, user_id) values (root_id, driver_id);
    raise exception 'Existing member filed another request';
  exception when insufficient_privilege then null;
  end;
  insert into public.votes (proposal_id, user_id, choice) values (ballot_id, driver_id, array[0]);
  insert into public.community_members (community_id, user_id) values (tribe_id, driver_id);
  insert into public.join_requests (community_id, user_id) values (other_id, driver_id);

  perform set_config('request.jwt.claim.sub', leader_id::text, true);
  if exists (select 1 from public.community_members where community_id = tribe_id) then
    raise exception 'Parent leader can see a private roster';
  end if;
  begin
    delete from public.community_members where community_id = root_id and user_id = officer_id;
    raise exception 'Parent removal left a tribe leaderless';
  exception when raise_exception then
    if sqlerrm <> 'Reassign tribe leadership before leaving the community.' then raise; end if;
  end;
  delete from public.community_members where community_id = root_id and user_id = driver_id;
  if not found then raise exception 'Parent removal failed'; end if;

  perform set_config('request.jwt.claim.sub', driver_id::text, true);
  if public.is_member(root_id) or public.is_member(tribe_id)
    or exists (select 1 from public.join_requests where user_id = driver_id)
    or exists (select 1 from public.notifications where title = 'Request declined')
    then raise exception 'Parent removal left stale access, a request or a false notice'; end if;
  update public.votes set choice = array[1] where proposal_id = ballot_id;
  if found then raise exception 'Former member changed a vote'; end if;
  insert into public.join_requests (community_id, user_id) values (root_id, driver_id);
  perform set_config('request.jwt.claim.sub', officer_id::text, true);
  delete from public.join_requests where community_id = root_id and user_id = driver_id;
  perform set_config('request.jwt.claim.sub', driver_id::text, true);
  if (select count(*) from public.notifications where title = 'Request declined') <> 1
    then raise exception 'Missing or duplicate decline notification'; end if;

  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  if exists (select 1 from public.community_members where user_id = driver_id) then
    raise exception 'Hidden tribe membership survived removal';
  end if;
  if not exists (select 1 from public.community_members
    where community_id = root_id and user_id = officer_id and role = 'officer') then
    raise exception 'Failed removal changed the parent membership';
  end if;
  update public.community_members set role = 'member' where community_id = root_id and user_id = peer_id;
  if not found then raise exception 'Admin lost role management'; end if;
  perform set_config('request.jwt.claim.sub', peer_id::text, true);
  if public.can_manage(root_id) or not public.is_member(root_id) then
    raise exception 'Revoking the Co-Leader role must preserve membership only';
  end if;
end;
$$;
rollback;
