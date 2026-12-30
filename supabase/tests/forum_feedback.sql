-- Run in a disposable database. All users and forum activity roll back.
begin;
insert into auth.users(id,email,raw_user_meta_data)
select ('12000000-0000-4000-8800-00000000000' || n)::uuid,
  'feedback-' || n || '@example.invalid', '{}'::jsonb from generate_series(1,6) n;

do $$
declare
  author constant uuid := '12000000-0000-4000-8800-000000000001';
  reader constant uuid := '12000000-0000-4000-8800-000000000002';
  guest constant uuid := '12000000-0000-4000-8800-000000000003';
  unverified constant uuid := '12000000-0000-4000-8800-000000000004';
  administrator constant uuid := '12000000-0000-4000-8800-000000000005';
  provider constant uuid := '12000000-0000-4000-8800-000000000006';
  actor uuid;
  post uuid;
  reply uuid;
  rid uuid;
  other uuid;
  result jsonb;
begin
  if has_table_privilege('authenticated','forum_private.ratings','select,insert,update,delete')
    or has_table_privilege('anon','forum_private.ratings','select,insert,update,delete')
    or has_function_privilege('anon','public.set_forum_rating(text,uuid,text,boolean)','execute')
    or has_function_privilege('anon','public.report_forum_content(text,uuid,text)','execute')
    or has_function_privilege('authenticated','forum_private.check_target(text,uuid)','execute')
    then raise exception 'Unsafe rating grants'; end if;
  update public.profiles set role='guest' where id=guest;
  update public.profiles set role='provider' where id=provider;
  update public.profiles set role='admin' where id=administrator;
  update public.profiles set verification='verified'
    where id in (author,reader,guest,provider,administrator);
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',author::text,true);
  insert into public.forum_posts(title,category,body,is_question)
    values('12H test','charging','Question',true) returning id into post;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  insert into public.forum_replies(post_id,body) values(post,'Response') returning id into reply;

  foreach actor in array array[author,guest,unverified,administrator,provider] loop
    perform set_config('request.jwt.claim.sub',actor::text,true);
    begin
      perform public.set_forum_rating('forum_post',post,'helpful',true);
      raise exception 'Unauthorized post rating by %',actor;
    exception when insufficient_privilege then null; end;
  end loop;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  begin
    perform public.set_forum_rating('forum_reply',reply,'credible',true);
    raise exception 'Self rating';
  exception when insufficient_privilege then null; end;
  begin
    perform public.set_forum_rating('forum_reply',post,'credible',true);
    raise exception 'Wrong target type';
  exception when insufficient_privilege then null; end;
  begin
    perform public.set_forum_rating('forum_post',post,'other',true);
    raise exception 'Invalid rating type';
  exception when insufficient_privilege then null; end;

  perform public.set_forum_rating('forum_post',post,'helpful',true);
  perform public.set_forum_rating('forum_post',post,'helpful',true);
  result := public.set_forum_rating('forum_post',post,'credible',true);
  if result <> '{"helpful":1,"credible":1,"my_helpful":true,"my_credible":true,"reported":false}'::jsonb
    then raise exception 'Wrong totals or leaked voter identity %',result; end if;
  result := public.set_forum_rating('forum_post',post,'helpful',false);
  if result->>'helpful'<>'0' or result->>'credible'<>'1' then raise exception 'Vote withdrawal'; end if;
  perform set_config('request.jwt.claim.sub',author::text,true);
  perform public.set_forum_rating('forum_reply',reply,'helpful',true);
  select row->'feedback' into strict result from public.forum_feed_with_feedback('12H test') row
    where row->>'id'=post::text;
  if result->>'my_credible'<>'false' or result->>'credible'<>'1' then raise exception 'Viewer isolation'; end if;
  result:=public.forum_thread_with_feedback(post);
  if result#>>'{replies,0,feedback,my_helpful}' is distinct from 'true'
    or public.forum_thread_with_feedback(gen_random_uuid()) is not null
    then raise exception 'Reply feedback or missing thread'; end if;
  begin
    perform public.report_forum_content('forum_post',post,'Spam or selling');
    raise exception 'Self report';
  exception when insufficient_privilege then null; end;

  perform set_config('request.jwt.claim.sub',guest::text,true);
  begin
    insert into public.content_reports(reporter_id,content_type,content_id,content_title,reason,status)
      values(guest,'forum_post',post,'Forged','Forged','escalated');
    raise exception 'Direct report';
  exception when insufficient_privilege then null; end;
  begin
    perform public.report_forum_content('forum_reply',reply,'Not allowed');
    raise exception 'Invalid reason';
  exception when invalid_parameter_value then null; end;
  if not public.report_forum_content('forum_post',post,'Misleading information')
    or public.report_forum_content('forum_post',post,'Off-topic')
    or not public.report_forum_content('forum_reply',reply,'Harassment or abuse')
    then raise exception 'Duplicate or missing report'; end if;
  select id into strict rid from public.content_reports
    where content_id=post and content_title='12H test' and community_id is null and status='escalated';
  if public.forum_thread_with_feedback(post)#>>'{post,feedback,reported}' is distinct from 'true'
    then raise exception 'Missing reporter feedback'; end if;
  begin
    perform public.review_forum_report(rid,true);
    raise exception 'Guest moderated';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',unverified::text,true);
  if exists(select from public.content_reports where id=rid) then raise exception 'Report leaked'; end if;
  perform public.report_forum_content('forum_post',post,'Inappropriate content');
  perform public.report_forum_content('forum_reply',reply,'Off-topic');
  select id into strict other from public.content_reports where content_id=post;
  perform set_config('request.jwt.claim.sub',administrator::text,true);
  update public.content_reports set status='dismissed' where id=rid;
  if found then raise exception 'Direct update bypass'; end if;
  perform public.review_forum_report(rid,false);
  begin
    perform public.review_forum_report(rid,true);
    raise exception 'Replayed decision';
  exception when no_data_found then null; end;
  if not exists(select from public.forum_posts where id=post)
    or not exists(select from public.content_reports where id=rid and status='dismissed')
    then raise exception 'Dismissal affected post'; end if;
  update public.profiles set verification='rejected' where id=reader;
  if public.forum_thread_with_feedback(post)#>>'{post,feedback,credible}' is distinct from '0'
    then raise exception 'Revoked rating retained'; end if;
  perform public.review_forum_report(other,true);
  if exists(select from public.forum_posts where id=post)
    or exists(select from public.forum_replies where id=reply)
    or (select count(*) from public.content_reports where content_id in (post,reply) and status='removed')<>3
    or not exists(select from public.audit_log where actor_id=administrator and action like '%'||other||'%')
    then raise exception 'Removal, cascaded reports or decision log'; end if;

  -- A reply-only decision must leave its parent intact and unanswered.
  perform set_config('request.jwt.claim.sub',author::text,true);
  insert into public.forum_posts(title,category,body,is_question)
    values('12H remaining question','trips','Where?',true) returning id into post;
  insert into public.forum_replies(post_id,body) values(post,'Follow-up') returning id into reply;
  perform set_config('request.jwt.claim.sub',guest::text,true);
  perform public.report_forum_content('forum_reply',reply,'Off-topic');
  select id into strict rid from public.content_reports where content_id=reply;
  perform set_config('request.jwt.claim.sub',administrator::text,true);
  perform public.review_forum_report(rid,true);
  if not exists(select from public.forum_feed('12H remaining question','trips',true)
    where id=post and reply_count=0) or exists(select from public.forum_replies where id=reply)
    then raise exception 'Reply-only removal affected parent'; end if;
  reset role;
  if exists(select from forum_private.ratings where voter_id in (author,reader))
    then raise exception 'Orphan ratings'; end if;
end;
$$;
rollback;
