-- Run as postgres after migrations in a disposable Supabase database.
-- All client actions run as authenticated users. No external services.
begin;
insert into auth.users (id, email, raw_user_meta_data)
select ('12000000-0000-4000-8100-00000000000' || n)::uuid,
       'chat-12c-' || n || '@example.invalid',
       case n when 5 then '{"role":"guest"}' when 7 then '{"role":"provider"}'
         else '{}' end::jsonb
from generate_series(1, 7) as n;
update public.profiles set role = 'admin' where id = '12000000-0000-4000-8100-000000000006';

do $$
declare
  leader constant uuid := '12000000-0000-4000-8100-000000000001';
  deputy constant uuid := '12000000-0000-4000-8100-000000000002';
  driver constant uuid := '12000000-0000-4000-8100-000000000003';
  applicant constant uuid := '12000000-0000-4000-8100-000000000004';
  guest constant uuid := '12000000-0000-4000-8100-000000000005';
  admin_id constant uuid := '12000000-0000-4000-8100-000000000006';
  provider_id constant uuid := '12000000-0000-4000-8100-000000000007';
  root_id uuid := gen_random_uuid();
  tribe_id uuid := gen_random_uuid();
  pending_id uuid := gen_random_uuid();
  other_id uuid := gen_random_uuid();
  viewer uuid;
  first_id bigint;
  second_id bigint;
  child_id bigint;
  hidden_id bigint;
  changed timestamptz;
  item record;
begin
  if (select count(*) from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public'
        and tablename in ('group_chat_activity', 'group_chat_access_changes')) <> 2
    or exists (select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public'
        and tablename in ('group_chat_messages', 'group_chat_preferences')) then
    raise exception 'Expected only the chat signals to be published';
  end if;
  insert into public.communities (id, name, type, status, join_policy, created_by)
    values (root_id, 'Metro EV owners', 'region', 'approved', 'approval', leader),
           (other_id, 'Open EV owners', 'model', 'approved', 'open', leader),
           (pending_id, 'Awaiting review', 'brand', 'pending', 'open', leader);
  insert into public.communities (id, name, type, status, parent_id, created_by)
    values (tribe_id, 'Local trips', 'interest', 'approved', root_id, leader);
  insert into public.community_members (community_id, user_id, role) values
    (root_id, deputy, 'officer'), (root_id, driver, 'member'),
    (tribe_id, driver, 'member'), (other_id, guest, 'member');
  insert into public.join_requests (community_id, user_id) values (root_id, applicant);
  insert into public.group_chat_messages (community_id, sender_id, body, created_at)
    values (root_id, leader, 'Before they joined', now() - interval '1 day')
    returning id into hidden_id;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub', driver::text, true);
  if (select count(*) from public.group_chat_inbox()) <> 2 or exists (
    select 1 from public.group_chat_inbox()
    where latest_message is not null or unread_count <> 0 or muted or last_read_id <> 0
  ) then raise exception 'Empty chats are missing or reveal earlier history'; end if;
  if exists (select 1 from public.group_chat_messages where id = hidden_id) then
    raise exception 'Pre-membership message visible';
  end if;
  begin
    insert into public.group_chat_messages (community_id, sender_id, body)
      values (root_id, leader, 'Unauthorised sender');
    raise exception 'Direct message insertion succeeded';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.send_group_chat_message(root_id, E'  \t\n');
    raise exception 'Blank message accepted';
  exception when check_violation then null;
  end;
  begin
    perform public.send_group_chat_message(root_id, repeat('x', 2001));
    raise exception 'Long message accepted';
  exception when check_violation then null;
  end;
  select * into strict item from public.send_group_chat_message(root_id, '  Hello!  ');
  first_id := item.id;
  if item.body <> 'Hello!' or item.sender_id <> driver or item.community_id <> root_id
    or item.created_at is null or item.removed_at is not null then
    raise exception 'Incorrect message acknowledgement';
  end if;
  select id into child_id from public.send_group_chat_message(tribe_id, 'Tribe only');
  if (select count(*) from public.group_chat_activity
      where community_id in (root_id, tribe_id) and not reload_history) <> 2
    or (select count(*) from public.group_chat_access_changes) <> 1
    or not exists (select 1 from public.group_chat_access_changes where user_id = driver)
    then raise exception 'Wrong scope for room and personal activity'; end if;
  begin
    update public.group_chat_activity set reload_history = true where community_id = root_id;
    raise exception 'Member forged activity';
  exception when insufficient_privilege then null;
  end;
  begin
    delete from public.group_chat_access_changes where user_id = driver;
    raise exception 'Member removed an access event';
  exception when insufficient_privilege then null;
  end;
  if exists (select 1 from public.group_chat_inbox() where unread_count <> 0) then
    raise exception 'Own messages counted as unread';
  end if;
  begin
    perform public.remove_group_chat_message(root_id, first_id);
    raise exception 'Regular member gained moderation access';
  exception when insufficient_privilege then null;
  end;

  foreach viewer in array array[applicant, guest, admin_id, provider_id] loop
    perform set_config('request.jwt.claim.sub', viewer::text, true);
    -- Every signed-in role can discover approved groups. The navigation
    -- change must not extend that read permission to conversations.
    if (select count(*) from public.communities where id in (root_id, other_id)) <> 2
      then raise exception 'Approved groups missing for signed-in viewer'; end if;
    if public.is_admin() is distinct from (viewer = admin_id)
      then raise exception 'Community access changed administrator privileges'; end if;
    if exists (select 1 from public.group_chat_activity)
      or exists (select 1 from public.group_chat_access_changes where user_id <> viewer)
      or exists (select 1 from public.group_chat_inbox())
      or exists (select 1 from public.group_chat_messages)
      or exists (select 1 from public.group_chat_preferences)
      then raise exception 'Unauthorized chat data visible'; end if;
    begin
      perform public.send_group_chat_message(other_id, 'Open feed is not a chat invitation');
      raise exception 'Nonparticipant sent a message';
    exception when insufficient_privilege then null;
    end;
    begin
      perform public.update_group_chat_preferences(root_id, first_id, true);
      raise exception 'Outsider edited preferences';
    exception when insufficient_privilege then null;
    end;
  end loop;

  perform set_config('request.jwt.claim.sub', deputy::text, true);
  if exists (select 1 from public.group_chat_messages where community_id = tribe_id)
    or (select count(*) from public.group_chat_inbox()) <> 1 then
    raise exception 'Parent role granted Tribe access';
  end if;
  begin
    perform public.remove_group_chat_message(root_id, child_id);
    raise exception 'Moderator removed message from another group';
  exception when insufficient_privilege then null;
  end;
  update public.communities set chat_enabled = false where id = root_id;
  if found then raise exception 'Co-Leader changed the chat setting'; end if;
  select id into second_id from public.send_group_chat_message(root_id, 'Next trip?');
  if second_id <= first_id then raise exception 'Unstable message order'; end if;
  select * into strict item from public.group_chat_inbox() where community_id = root_id;
  if item.unread_count <> 1 or (item.latest_message->>'id')::bigint is distinct from second_id
    then raise exception 'Incorrect latest message or unread count'; end if;

  perform set_config('request.jwt.claim.sub', driver::text, true);
  perform public.update_group_chat_preferences(root_id, second_id, true);
  perform public.update_group_chat_preferences(root_id, first_id);
  perform public.update_group_chat_preferences(tribe_id, child_id);
  select * into strict item from public.group_chat_inbox() where community_id = root_id;
  if not item.muted or item.last_read_id <> second_id or item.unread_count <> 0
    then raise exception 'Late read marker regressed or lost mute setting'; end if;
  begin
    perform public.update_group_chat_preferences(root_id, child_id);
    raise exception 'Cursor from different group accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    update public.group_chat_messages set body = 'rewritten' where id = first_id;
    raise exception 'Message edited outside moderation';
  exception when insufficient_privilege then null;
  end;

  perform set_config('request.jwt.claim.sub', deputy::text, true);
  if exists (select 1 from public.group_chat_preferences) then
    raise exception 'Another user could see read positions';
  end if;
  perform public.remove_group_chat_message(root_id, first_id);
  if not exists (select 1 from public.group_chat_activity
      where community_id = root_id and reload_history) then
    raise exception 'Redaction did not signal a history refresh';
  end if;
  if not exists (select 1 from public.group_chat_messages
      where id = first_id and body is null and removed_at is not null)
    then raise exception 'Message text survived moderation'; end if;
  perform set_config('request.jwt.claim.sub', leader::text, true);
  if exists (select 1 from public.group_chat_inbox() where community_id = pending_id)
    then raise exception 'Pending group exposed chat'; end if;
  perform public.remove_group_chat_message(root_id, second_id);
  if exists (select 1 from public.group_chat_inbox() where community_id = root_id
      and (latest_message is not null or unread_count <> 0))
    then raise exception 'Removed message leaked through inbox'; end if;
  select changed_at into strict changed from public.group_chat_access_changes;
  update public.communities set chat_enabled = false where id = root_id;
  if not found then raise exception 'Leader could not disable chat'; end if;
  if not exists (select 1 from public.group_chat_access_changes where changed_at > changed)
    or exists (select 1 from public.group_chat_activity where community_id = root_id)
    then raise exception 'Disabled chat retained activity or failed to notify the leader'; end if;
  if public.group_chat_joined_at(root_id) is not null
    or exists (select 1 from public.group_chat_messages where community_id = root_id)
    then raise exception 'Disabled room visible to leader'; end if;
  begin
    perform public.send_group_chat_message(root_id, 'Disabled');
    raise exception 'Disabled chat accepted a message';
  exception when insufficient_privilege then null;
  end;
  update public.communities set chat_enabled = true where id = root_id;
  insert into public.community_members (community_id, user_id) values (root_id, applicant);
  perform set_config('request.jwt.claim.sub', applicant::text, true);
  if (select count(*) from public.group_chat_inbox() where community_id = root_id) <> 1
    then raise exception 'Approval failed to activate chat'; end if;
  if exists (select 1 from public.group_chat_messages where community_id = root_id)
    then raise exception 'A late admission exposed earlier messages'; end if;
  perform public.send_group_chat_message(root_id, 'New member');
  select changed_at into strict changed from public.group_chat_access_changes;
  delete from public.community_members where community_id = root_id and user_id = applicant;
  if exists (select 1 from public.group_chat_activity)
    or not exists (select 1 from public.group_chat_access_changes
      where user_id = applicant and changed_at > changed) then
    raise exception 'Revoked member lost the personal change signal or retained activity';
  end if;
  if exists (select 1 from public.group_chat_messages) or exists (select 1 from public.group_chat_inbox())
    then raise exception 'Leaving did not revoke access'; end if;

  perform set_config('request.jwt.claim.sub', leader::text, true);
  perform public.send_group_chat_message(root_id, 'During absence');
  -- Separate the two simulated admissions on millisecond-resolution clocks.
  perform pg_sleep(0.003);
  perform set_config('request.jwt.claim.sub', applicant::text, true);
  insert into public.join_requests (community_id, user_id) values (root_id, applicant);
  perform set_config('request.jwt.claim.sub', leader::text, true);
  insert into public.community_members (community_id, user_id) values (root_id, applicant);
  perform set_config('request.jwt.claim.sub', applicant::text, true);
  if exists (select 1 from public.group_chat_messages)
    or exists (select 1 from public.group_chat_inbox() where unread_count > 0 or latest_message is not null)
    then raise exception 'Rejoining exposed earlier messages'; end if;
  perform set_config('request.jwt.claim.sub', leader::text, true);
  delete from public.community_members where community_id = root_id and user_id = driver;
  if not exists (select 1 from public.group_chat_messages where id = child_id and body = 'Tribe only')
    then raise exception 'Removal destroyed shared history'; end if;
  perform set_config('request.jwt.claim.sub', driver::text, true);
  if exists (select 1 from public.group_chat_messages) or exists (select 1 from public.group_chat_inbox())
    then raise exception 'Removal left private history visible'; end if;
  reset role;
  if exists (select 1 from public.group_chat_preferences where user_id = driver)
    then raise exception 'Removal left reader preferences behind'; end if;
  if has_function_privilege('anon', 'public.group_chat_inbox()', 'EXECUTE') then
    raise exception 'Anonymous chat function access';
  end if;
  delete from public.communities where id = root_id;
  if exists (select 1 from public.group_chat_activity where community_id in (root_id, tribe_id))
    then raise exception 'Removed group left activity behind'; end if;
end;
$$;
rollback;
