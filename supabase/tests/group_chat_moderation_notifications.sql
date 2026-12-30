-- Disposable database only. The image fixtures are message references, not uploads.
begin;
insert into auth.users (id, email, raw_user_meta_data)
select ('12f00000-0000-4000-8100-00000000000' || n)::uuid,
  'review-' || n || '@example.invalid', '{}'::jsonb from generate_series(1,5) as n;

do $$
declare
  leader constant uuid := '12f00000-0000-4000-8100-000000000001';
  deputy constant uuid := '12f00000-0000-4000-8100-000000000002';
  sender constant uuid := '12f00000-0000-4000-8100-000000000003';
  reader constant uuid := '12f00000-0000-4000-8100-000000000004';
  outsider constant uuid := '12f00000-0000-4000-8100-000000000005';
  room uuid := gen_random_uuid();
  other_room uuid := gen_random_uuid();
  photo uuid := gen_random_uuid();
  old_id bigint;
  msg bigint;
  pic bigint;
  own bigint;
  rid bigint;
  item record;
begin
  if has_table_privilege('authenticated','chat_private.message_reports','select,insert,update,delete')
    or has_function_privilege('anon','public.group_chat_reports(uuid,bigint)','execute')
    or has_function_privilege('anon','public.group_chat_alerts()','execute')
    or has_function_privilege('anon','chat_private.report_message(uuid,bigint,text)','execute')
    or exists (select from pg_publication_tables where tablename='message_reports')
    then raise exception 'Unsafe report grants or publication'; end if;

  insert into public.communities (id,name,type,status,created_by)
    values (room,'Road club','interest','approved',leader),
           (other_room,'Other club','interest','approved',outsider);
  insert into public.community_members (community_id,user_id,role) values
    (room,deputy,'officer'), (room,reader,'member'), (room,sender,'member');
  insert into public.group_chat_messages (community_id,sender_id,body,created_at)
    values (room,sender,'Before joining',now()-interval '1 day') returning id into old_id;
  insert into public.group_chat_messages (community_id,sender_id,body)
    values (room,sender,'Text') returning id into msg;
  insert into public.group_chat_messages (community_id,sender_id,body,image_id)
    values (room,sender,'Photo',photo) returning id into pic;
  insert into public.group_chat_messages (community_id,sender_id,body)
    values (room,deputy,'Moderator') returning id into own;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  if exists(select from public.group_chat_alerts()) then raise exception 'Outsider alert'; end if;
  begin
    perform public.report_group_chat_message(room,msg,'Off-topic');
    raise exception 'Nonmember reported';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',sender::text,true);
  begin
    perform public.report_group_chat_message(room,msg,'Off-topic');
    raise exception 'Self report';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  begin
    perform public.report_group_chat_message(room,old_id,'Off-topic');
    raise exception 'Earlier history reported';
  exception when insufficient_privilege then null; end;
  begin
    perform public.report_group_chat_message(room,msg,'Made up');
    raise exception 'Invalid reason';
  exception when check_violation then null; end;
  if not public.report_group_chat_message(room,msg,'Off-topic')
    or public.report_group_chat_message(room,msg,'Spam or selling')
    or not public.report_group_chat_message(room,pic,'Inappropriate image')
    or not public.report_group_chat_message(room,own,'Harassment or abuse')
    then raise exception 'Invalid report acknowledgements'; end if;
  if exists(select from public.group_chat_reports(room)) then raise exception 'Member saw reports'; end if;
  select * into strict item from public.group_chat_alerts();
  if item.unread_count <> 3 or item.community_id <> room or item.joined_at is null
    or to_jsonb(item) ? 'latest_message' then raise exception 'Bad alert'; end if;
  perform public.update_group_chat_preferences(room,null,true);
  if exists(select from public.group_chat_alerts())
    or (select unread_count from public.group_chat_inbox()) <> 3 then raise exception 'Mute changed read state'; end if;
  perform public.update_group_chat_preferences(room,null,false);
  update public.profiles set notify_community=false where id=reader;
  if exists(select from public.group_chat_alerts()) then raise exception 'Opt-out ignored'; end if;
  update public.profiles set notify_community=true where id=reader;
  perform public.update_group_chat_preferences(room,own);
  if exists(select from public.group_chat_alerts()) then raise exception 'Read alert retained'; end if;

  perform set_config('request.jwt.claim.sub',deputy::text,true);
  if (select count(*) from public.group_chat_reports(room)) <> 2
    or (select unread_count from public.group_chat_alerts()) <> 2
    then raise exception 'Co-Leader saw own message or missed reports'; end if;
  select * into strict item from public.group_chat_reports(room) order by report_id desc limit 1;
  if item.message->>'image_id' <> photo::text or to_jsonb(item) ? 'reporter_id'
    then raise exception 'Wrong review payload'; end if;
  select report_id into strict rid from public.group_chat_reports(room,item.report_id);
  perform set_config('request.jwt.claim.sub',reader::text,true);
  begin
    perform public.dismiss_group_chat_report(room,rid);
    raise exception 'Member dismissed';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  if exists(select from public.group_chat_reports(room)) then raise exception 'Unrelated moderator access'; end if;
  begin
    perform public.dismiss_group_chat_report(other_room,rid);
    raise exception 'Cross-group dismissal';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',deputy::text,true);
  perform public.dismiss_group_chat_report(room,rid);
  if not exists(select from public.group_chat_messages where id=msg and body='Text')
    then raise exception 'Dismissal removed message'; end if;
  perform public.report_group_chat_message(room,pic,'Off-topic');
  perform set_config('request.jwt.claim.sub',leader::text,true);
  perform public.remove_group_chat_message(room,pic);
  if (select count(*) from public.group_chat_reports(room)) <> 1
    or (select unread_count from public.group_chat_alerts()) <> 2
    then raise exception 'Redacted message still in queue or alerts'; end if;
  begin
    perform public.report_group_chat_message(room,pic,'Off-topic');
    raise exception 'Removed message reported';
  exception when insufficient_privilege then null; end;
  update public.communities set chat_enabled=false where id=room;
  if exists(select from public.group_chat_reports(room)) or exists(select from public.group_chat_alerts())
    then raise exception 'Disabled conversation leaked'; end if;
end;
$$;
rollback;
