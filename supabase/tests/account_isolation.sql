-- Disposable test database only. Exercise the same account in two groups
-- with different roles, then change identity on the same connection.
begin;

do $$
declare
  owner_id uuid := gen_random_uuid();
  deputy uuid := gen_random_uuid();
  reader uuid := gen_random_uuid();
  administrator uuid := gen_random_uuid();
  north uuid := gen_random_uuid();
  south uuid := gen_random_uuid();
  first_report uuid := gen_random_uuid();
  other_report uuid := gen_random_uuid();
  message_id bigint;
begin
  insert into auth.users (id, email, raw_user_meta_data)
    select id, id::text || '@example.invalid', '{}'::jsonb
      from unnest(array[owner_id, deputy, reader, administrator]) as users(id);
  update public.profiles set role = 'admin' where id = administrator;
  insert into public.communities (id, name, type, status, created_by) values
    (north, 'North', 'region', 'approved', owner_id),
    (south, 'South', 'region', 'approved', owner_id);
  insert into public.community_members (community_id, user_id, role) values
    (north, deputy, 'officer'), (south, deputy, 'member'),
    (north, reader, 'member'), (south, reader, 'member');
  insert into public.notifications (user_id, title, body) values
    (deputy, 'Club update', 'Meeting'), (reader, 'Club update', 'Meeting');
  insert into public.content_reports
    (id, reporter_id, community_id, content_type, content_id, content_title, reason)
    values (first_report, reader, north, 'discussion', gen_random_uuid(), 'North post', 'Spam'),
           (other_report, reader, south, 'discussion', gen_random_uuid(), 'South post', 'Spam');

  set local role authenticated;
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  select id into strict message_id from public.send_group_chat_message(north, 'North update');
  perform public.send_group_chat_message(south, 'South update');

  perform set_config('request.jwt.claim.sub', deputy::text, true);
  -- Opening Notifications must leave the two room cursors untouched.
  update public.notifications set read = true where user_id = auth.uid();
  if not exists (select from public.notifications where title = 'Club update' and read)
    or (select count(*) from public.group_chat_alerts() where unread_count = 1) <> 2
    then raise exception 'General notification acknowledgement changed a chat cursor'; end if;
  update public.notifications set read = true where user_id = reader;
  if found then raise exception 'Read receipt applied to another account'; end if;
  perform public.update_group_chat_preferences(north, message_id, true);
  if not exists (select from public.group_chat_inbox() where community_id = north
      and muted and unread_count = 0 and last_read_id = message_id)
    or not exists (select from public.group_chat_alerts() where community_id = south and unread_count = 1)
    then raise exception 'Chat settings crossed group boundaries'; end if;
  update public.content_reports set status = 'escalated' where id = other_report;
  if found then raise exception 'Co-Leader permission carried into another group'; end if;
  begin
    update public.content_reports set status = 'removed', reason = 'Changed' where id = first_report;
    raise exception 'Co-Leader changed a report field';
  exception when insufficient_privilege then null;
  end;
  update public.content_reports set status = 'escalated' where id = first_report;
  if not found then raise exception 'Co-Leader could not escalate'; end if;

  perform set_config('request.jwt.claim.sub', reader::text, true);
  if not exists (select from public.notifications where title = 'Club update' and not read)
    or exists (select from public.notifications where user_id <> reader)
    then raise exception 'Notification read state crossed accounts'; end if;
  if (select count(*) from public.group_chat_alerts() where unread_count = 1) <> 2
    then raise exception 'Second account inherited another reader’s mute or cursor'; end if;
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  update public.content_reports set status = 'removed' where id = first_report;
  if found then raise exception 'Leader overrode an escalated report'; end if;
  delete from public.community_members where community_id = north and user_id = deputy;
  if not found then raise exception 'Leader could not revoke membership'; end if;

  perform set_config('request.jwt.claim.sub', administrator::text, true);
  update public.content_reports set status = 'dismissed'
    where id = first_report and status = 'escalated' and reason = 'Spam';
  if not found then raise exception 'Administrator could not resolve the original escalation'; end if;
  if exists (select from public.group_chat_inbox())
    then raise exception 'Platform role gave access to a private room'; end if;

  perform set_config('request.jwt.claim.sub', deputy::text, true);
  if public.is_admin() or public.can_manage(north)
    or exists (select from public.group_chat_inbox() where community_id = north)
    or not exists (select from public.group_chat_inbox() where community_id = south)
    then raise exception 'Access did not follow current membership'; end if;
end;
$$;

rollback;
