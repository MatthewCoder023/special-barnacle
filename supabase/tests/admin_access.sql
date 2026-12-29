-- Run as postgres in a disposable Supabase test database after migrations.
-- Use real RLS roles, synthetic users and no network requests.
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('11000000-0000-4000-8000-000000000001', 'member-11a@example.invalid', '{"role":"admin"}'),
  ('11000000-0000-4000-8000-000000000002', 'leader-11a@example.invalid', '{}'),
  ('11000000-0000-4000-8000-000000000003', 'admin-11a@example.invalid', '{}');
update public.profiles set role = 'admin' where id = '11000000-0000-4000-8000-000000000003';
insert into public.communities (id, name, type, created_by, status) values
  ('11000000-0000-4000-8000-000000000004', 'Test community', 'region',
   '11000000-0000-4000-8000-000000000002', 'approved');
insert into public.content_reports
  (id, reporter_id, community_id, content_type, content_id, content_title, reason)
values ('11000000-0000-4000-8000-000000000005', '11000000-0000-4000-8000-000000000001',
        '11000000-0000-4000-8000-000000000004', 'discussion', gen_random_uuid(), 'Test post', 'Test');
insert into public.audit_log (actor_id, action)
  values ('11000000-0000-4000-8000-000000000003', '11A test');

set local role authenticated;
set local request.jwt.claim.sub = '11000000-0000-4000-8000-000000000001';
do $$
begin
  if auth.uid() is null or public.is_admin() then raise exception 'Invalid signup role'; end if;
  update public.profiles set role = 'admin', verification = 'verified' where id = auth.uid();
  if public.is_admin() or not exists (
    select 1 from public.profiles where id = auth.uid() and role = 'member' and verification = 'none'
  ) then raise exception 'Self-approval permitted'; end if;
  if exists (select 1 from public.audit_log) then raise exception 'Member saw audit log'; end if;
  begin
    insert into public.audit_log (actor_id, action) values (auth.uid(), 'unauthorized');
    raise exception 'Member wrote audit log';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.reference_data (name, value, source) values ('11A test', 'test', 'test');
    raise exception 'Member created reference data';
  exception when insufficient_privilege then null;
  end;
  update public.content_reports set status = 'removed'
    where id = '11000000-0000-4000-8000-000000000005';
  if found then raise exception 'Reporter acted as reviewer'; end if;
end;
$$;

set local request.jwt.claim.sub = '11000000-0000-4000-8000-000000000002';
do $$
begin
  if public.is_admin() then raise exception 'Group leader has platform access'; end if;
  begin
    update public.content_reports set status = 'dismissed', content_id = gen_random_uuid()
      where id = '11000000-0000-4000-8000-000000000005';
    raise exception 'Reviewer changed report target';
  exception when insufficient_privilege then null;
  end;
  update public.content_reports set status = 'escalated'
    where id = '11000000-0000-4000-8000-000000000005';
  if not found then raise exception 'Leader could not escalate open report'; end if;
  update public.content_reports set status = 'dismissed'
    where id = '11000000-0000-4000-8000-000000000005';
  if found then raise exception 'Leader decided an escalated report'; end if;
end;
$$;

set local request.jwt.claim.sub = '11000000-0000-4000-8000-000000000003';
do $$
begin
  if not public.is_admin() or not exists (
    select 1 from public.audit_log where actor_id = auth.uid() and action = '11A test'
  ) then raise exception 'Admin cannot read audit log'; end if;
  update public.content_reports set status = 'dismissed'
    where id = '11000000-0000-4000-8000-000000000005' and status = 'escalated';
  if not found then raise exception 'Admin could not resolve escalation'; end if;
  update public.profiles set verification = 'verified'
    where id = '11000000-0000-4000-8000-000000000001';
  if not exists (select 1 from public.profiles where id = '11000000-0000-4000-8000-000000000001'
    and verification = 'verified') then raise exception 'Admin cannot verify owner'; end if;
  insert into public.audit_log (actor_id, action) values (auth.uid(), '11A review');
  insert into public.reference_data (name, value, source) values ('11A test', 'test', 'test');
  update public.reference_data set value = 'updated' where name = '11A test';
  delete from public.reference_data where name = '11A test' and value = 'updated';
  if not found then raise exception 'Admin reference data CRUD failed'; end if;
end;
$$;

rollback;
