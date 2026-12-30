-- Disposable database only. Do not grant or simulate ownership on live users.
begin;
insert into auth.users(id,email,raw_user_meta_data)
select ('12000000-0000-4000-8700-00000000000' || n)::uuid,
  'forums-' || n || '@example.invalid', '{}'::jsonb from generate_series(1,5) n;

do $$
declare
  owner_id constant uuid := '12000000-0000-4000-8700-000000000001';
  reader constant uuid := '12000000-0000-4000-8700-000000000002';
  guest constant uuid := '12000000-0000-4000-8700-000000000003';
  provider constant uuid := '12000000-0000-4000-8700-000000000004';
  other constant uuid := '12000000-0000-4000-8700-000000000005';
  actor uuid;
  question record;
  response record;
  cursor_row record;
  content jsonb;
begin
  if has_table_privilege('anon','public.forum_posts','select,insert')
    or has_table_privilege('anon','public.forum_replies','select,insert')
    or has_function_privilege('anon','public.forum_feed(text,text,boolean,timestamptz,uuid)','execute')
    or has_function_privilege('anon','public.forum_thread(uuid,timestamptz,uuid)','execute')
    or has_table_privilege('authenticated','public.forum_posts','update,delete')
    or has_table_privilege('authenticated','public.forum_replies','update,delete')
    or has_column_privilege('authenticated','public.forum_replies','created_at','insert')
    then raise exception 'Unexpected forum grants'; end if;
  update public.profiles set role='guest' where id=guest;
  update public.profiles set role='provider' where id=provider;
  update public.profiles set verification='verified' where id in (owner_id,guest,provider,other);
  update public.profiles set verification='pending' where id=reader;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  insert into public.forum_posts(category,title,body,is_question)
    values('charging','Where to charge?','SLEX 50% limit',true) returning * into strict question;
  if question.author_id <> owner_id or question.created_at is null then
    raise exception 'Unexpected post attribution'; end if;
  begin
    insert into public.forum_posts(author_id,category,title,body) values(other,'general','x','y');
    raise exception 'Author spoofing';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.forum_posts(category,title,body) values('invalid','title','body');
    raise exception 'Invalid category';
  exception when check_violation then null; end;
  begin
    insert into public.forum_posts(category,title,body) values('general','title',E' \n ');
    raise exception 'Blank post';
  exception when check_violation then null; end;

  foreach actor in array array[reader,guest,provider] loop
    perform set_config('request.jwt.claim.sub',actor::text,true);
    if not exists (select from public.forum_feed('sLeX','charging',true) where id=question.id)
      or public.forum_thread(question.id) is null then raise exception 'Missing read access'; end if;
    begin
      insert into public.forum_posts(category,title,body) values('battery','title','body');
      raise exception 'Unverified or nonmember published';
    exception when insufficient_privilege then null; end;
    begin
      insert into public.forum_replies(post_id,body) values(question.id,'answer');
      raise exception 'Unverified or nonmember replied';
    exception when insufficient_privilege then null; end;
  end loop;

  perform set_config('request.jwt.claim.sub',other::text,true);
  insert into public.forum_replies(post_id,body) values(question.id,'Answer') returning * into strict response;
  content := public.forum_thread(question.id);
  if content#>>'{replies,0,author_id}' <> other::text or content#>>'{post,reply_count}' <> '1'
    or exists(select from public.forum_feed('','charging',true) where id=question.id)
    or public.forum_thread(gen_random_uuid()) is not null then raise exception 'Bad thread'; end if;
  begin
    insert into public.forum_replies(post_id,body) values(question.id,repeat('a',2001));
    raise exception 'Oversize reply';
  exception when check_violation then null; end;
  begin
    insert into public.forum_replies(post_id,body) values(gen_random_uuid(),'orphan');
    raise exception 'Orphan reply';
  exception when foreign_key_violation then null; end;
  insert into public.forum_posts(category,title,body)
    select 'trips','12g example '||n,'On the road' from generate_series(1,24) n;
  if (select count(*) from public.forum_feed('12g example','trips')) <> 21
    or exists(select from public.forum_feed('%','trips') where author_id=other)
    then raise exception 'Unbounded or wildcard search'; end if;
  select * into strict cursor_row from public.forum_feed('12g example','trips') offset 19 limit 1;
  if (select count(*) from public.forum_feed('12g example','trips',false,
    cursor_row.created_at,cursor_row.id)) <> 4 then raise exception 'Bad feed cursor'; end if;
  insert into public.forum_replies(post_id,body)
    select question.id,'Reply '||n from generate_series(1,22) n;
  content := public.forum_thread(question.id);
  if jsonb_array_length(content->'replies') <> 21 or jsonb_array_length(
    public.forum_thread(question.id,(content#>>'{replies,19,created_at}')::timestamptz,
      (content#>>'{replies,19,id}')::uuid)->'replies') <> 3 then raise exception 'Bad thread cursor'; end if;

  reset role;
  perform set_config('request.jwt.claim.sub','',true);
  update public.profiles set verification='rejected' where id=other;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',other::text,true);
  update public.profiles set verification='verified' where id=other;
  begin
    insert into public.forum_replies(post_id,body) values(question.id,'after revocation');
    raise exception 'Revoked verification bypassed';
  exception when insufficient_privilege then null; end;
end;
$$;
rollback;
