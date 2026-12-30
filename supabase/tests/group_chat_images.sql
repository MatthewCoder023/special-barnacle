-- Disposable test database only. These rows simulate Storage API operations.
begin;
insert into auth.users (id, email, raw_user_meta_data)
select ('12e00000-0000-4000-8100-00000000000' || n)::uuid,
  'photo-' || n || '@example.invalid', '{}'::jsonb from generate_series(1,3) as n;

do $$
declare
  leader constant uuid := '12e00000-0000-4000-8100-000000000001';
  sender constant uuid := '12e00000-0000-4000-8100-000000000002';
  reader constant uuid := '12e00000-0000-4000-8100-000000000003';
  room uuid := gen_random_uuid();
  photo uuid := gen_random_uuid();
  file_name text := room || '/' || sender || '/' || photo || '.png';
  bucket constant text := 'group-chat-images';
  info constant jsonb := '{"size":1400,"mimetype":"image/png"}';
  msg record;
begin
  if not exists (select from storage.buckets where id = bucket and not public
    and file_size_limit = 2097152 and allowed_mime_types = array['image/png'])
    or has_function_privilege('anon','public.send_group_chat_image(uuid,uuid,text)','execute')
    then raise exception 'Bucket or RPC settings incorrect'; end if;
  insert into public.communities (id,name,type,status,created_by)
    values (room,'Photo club','interest','approved',leader);
  insert into public.community_members (community_id,user_id) values (room,sender);

  set local role authenticated;
  if not row_security_active('storage.objects'::regclass)
    then raise exception 'Storage fixture requires active row policies'; end if;
  perform set_config('storage.operation','object.upload',true);
  perform set_config('request.jwt.claim.sub', reader::text,true);
  begin
    insert into storage.objects(bucket_id, name, owner_id, metadata)
      values(bucket,room || '/' || reader || '/' || photo || '.png',reader::text,info);
    raise exception 'Non-member uploaded';
  exception when insufficient_privilege then null; end;

  perform set_config('request.jwt.claim.sub',sender::text,true);
  begin
    insert into storage.objects(bucket_id, name, owner_id, metadata)
      values(bucket,room || '/' || leader || '/' || photo || '.png',sender::text,info);
    raise exception 'Member uploaded to another folder';
  exception when insufficient_privilege then null; end;
  insert into storage.objects(bucket_id, name, owner_id, metadata)
    values(bucket,file_name,sender::text,info);
  perform set_config('storage.operation','object.get_authenticated',true);
  if exists(select from storage.objects where name=file_name)
    then raise exception 'Unsent draft visible'; end if;
  perform set_config('request.jwt.claim.sub',leader::text,true);
  begin
    perform public.send_group_chat_image(room,photo,'Impersonation');
    raise exception 'Leader used someone else’s photo';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',sender::text,true);
  select * into strict msg from public.send_group_chat_image(room,photo,'  At the station  ');
  if msg.body <> 'At the station' or msg.image_id <> photo or msg.sender_id <> sender
    then raise exception 'Invalid image acknowledgement'; end if;
  begin
    perform public.send_group_chat_image(room,photo,'Duplicate');
    raise exception 'Reused photo';
  exception when unique_violation then null; end;
  -- Match the Storage API's transaction scope only for simulated deletes.
  -- Keep the authenticated role and both object policies in effect.
  perform set_config('storage.operation','storage.object.delete_many',true);
  perform set_config('storage.allow_delete_query','true',true);
  delete from storage.objects where bucket_id=bucket and name=file_name;
  if found then raise exception 'Client deleted an active image'; end if;
  perform set_config('storage.allow_delete_query','false',true);
  perform set_config('request.jwt.claim.sub',leader::text,true);
  perform set_config('storage.operation','object.get_authenticated',true);
  if not exists(select from storage.objects where name=file_name)
    or not exists(select from public.group_chat_inbox() where community_id=room
        and latest_message->>'image_id'=photo::text and unread_count=1)
    then raise exception 'Authorized preview missing'; end if;
  perform set_config('storage.operation','object.sign',true);
  if exists(select from storage.objects where name=file_name)
    then raise exception 'Signing allowed'; end if;
  perform set_config('storage.operation','object.get_authenticated',true);
  update public.communities set chat_enabled=false where id=room;
  if exists(select from storage.objects where name=file_name)
    then raise exception 'Disabled chat retained photo access'; end if;
  update public.communities set chat_enabled=true where id=room;

  reset role;
  perform set_config('request.jwt.claim.sub','',true);
  -- A server-side fixture bypasses the signed-in admission timestamp trigger.
  insert into public.community_members(community_id,user_id,joined_at)
    values(room,reader,clock_timestamp());
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  if exists(select from storage.objects where name=file_name)
    then raise exception 'New member saw an earlier image'; end if;
  perform set_config('request.jwt.claim.sub',leader::text,true);
  delete from public.community_members where community_id=room and user_id=sender;
  perform set_config('request.jwt.claim.sub',sender::text,true);
  if exists(select from storage.objects where name=file_name)
    then raise exception 'Removed member retained access'; end if;
  perform set_config('request.jwt.claim.sub',leader::text,true);
  perform public.remove_group_chat_message(room,msg.id);
  if exists(select from storage.objects where name=file_name)
    then raise exception 'Redacted photo still readable'; end if;
  perform set_config('storage.operation','storage.object.delete_many',true);
  perform set_config('storage.allow_delete_query','true',true);
  delete from storage.objects where bucket_id=bucket and name=file_name;
  if not found then raise exception 'Moderator unable to clean up'; end if;
  perform set_config('storage.allow_delete_query','false',true);
  reset role;
end $$;
rollback;
