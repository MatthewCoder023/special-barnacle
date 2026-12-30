-- Run in a disposable database. Only the fixture setup and passage of
-- seven days use elevated permissions. All petition calls run as clients.
begin;
insert into auth.users (id, email, raw_user_meta_data)
select ('12000000-0000-4000-8900-00000000000'||n)::uuid,
  'petition-'||n||'@example.invalid', case when n = 6 then '{"role":"guest"}' else '{}' end::jsonb
from generate_series(1,6) n;

do $$
declare
  leader uuid := '12000000-0000-4000-8900-000000000001';
  deputy uuid := '12000000-0000-4000-8900-000000000002';
  author uuid := '12000000-0000-4000-8900-000000000003';
  reader uuid := '12000000-0000-4000-8900-000000000004';
  outsider uuid := '12000000-0000-4000-8900-000000000005';
  guest uuid := '12000000-0000-4000-8900-000000000006';
  room uuid := gen_random_uuid();
  tribe uuid := gen_random_uuid();
  viewer uuid;
  proposal bigint;
  tied bigint;
  short bigint;
  item jsonb;
  content jsonb := '{"title":" Access ","objective":"Open stalls","background":"Blocked bays","arguments":"Reliable charging","phase":"approved"}';
begin
  insert into public.communities (id, name, type, status, created_by)
    values (room,'EV club','interest','approved',leader);
  insert into public.communities (id, name, type, status, created_by, parent_id, members_can_propose)
    values (tribe,'EV trips','interest','approved',leader,room,false);
  insert into public.community_members(community_id,user_id,role) values
    (room,deputy,'officer'), (room,author,'member'), (room,reader,'member'),
    (room,guest,'member'), (tribe,author,'member');
  if has_function_privilege('anon','public.group_petitions(uuid,bigint,bigint)','execute')
    or has_function_privilege('anon','public.change_petition(uuid,text,bigint,integer,jsonb)','execute')
    or exists (select 1 from pg_publication_tables where schemaname = 'petition_private')
    or exists (select 1 from pg_class where relnamespace = 'petition_private'::regnamespace
      and relkind = 'r' and (not relrowsecurity or
        has_table_privilege('authenticated',oid,'select,insert,update,delete'))) then
    raise exception 'Petition data exposed';
  end if;
  set local role authenticated;
  foreach viewer in array array[outsider,guest] loop
    perform set_config('request.jwt.claim.sub',viewer::text,true);
    begin
      perform public.group_petitions(room);
      raise exception 'Ineligible read';
    exception when insufficient_privilege then null; end;
    begin
      perform public.change_petition(room,'create',details=>content);
      raise exception 'Ineligible write';
    exception when insufficient_privilege then null; end;
  end loop;
  perform set_config('request.jwt.claim.sub',author::text,true);
  begin
    perform public.change_petition(tribe,'create',details=>content);
    raise exception 'Group rules ignored';
  exception when insufficient_privilege then null; end;
  begin
    perform public.change_petition(room,'create',details=>content || '{"objective":"  "}'::jsonb);
    raise exception 'Blank objective accepted';
  exception when check_violation then null; end;
  proposal := public.change_petition(room,'create',details=>content);
  item := public.group_petitions(room,proposal);
  assert item->>'eligible' = '4' and item#>>'{items,0,title}' = 'Access'
    and item#>>'{items,0,status}' = 'draft';
  perform set_config('request.jwt.claim.sub',reader::text,true);
  assert public.group_petitions(room)->'items' = '[]'::jsonb;
  assert public.group_petitions(room,proposal)->'items' = '[]'::jsonb;
  begin
    perform public.change_petition(room,'submit',proposal,1);
    raise exception 'Non-author submitted draft';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',deputy::text,true);
  assert jsonb_array_length(public.group_petitions(room)->'items') = 1;
  perform public.change_petition(room,'edit',proposal,1,content);
  begin
    perform public.change_petition(room,'submit',proposal,1);
    assert false, 'Stale edit applied';
  exception when raise_exception then null; end;
  perform public.change_petition(room,'submit',proposal,2);
  perform public.change_petition(room,'comment',proposal,2,'{"body":"First discussion"}');
  perform public.change_petition(room,'redraft',proposal,2);
  perform public.change_petition(room,'submit',proposal,3);
  assert public.group_petitions(room,proposal)->'comments' = '[]'::jsonb;
  begin
    perform public.change_petition(room,'start',proposal,3,'{"quorum":2}');
    assert false, 'Old discussion authorized a new revision';
  exception when raise_exception then null; end;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  begin
    perform public.change_petition(room,'comment',proposal,3,'{"body":false}');
    assert false, 'Invalid comment used to unlock voting';
  exception when raise_exception then null; end;
  perform public.change_petition(room,'comment',proposal,3,'{"body":"Consider access hours"}');
  begin
    perform public.change_petition(room,'start',proposal,3,'{"quorum":2}');
    assert false, 'Member opened vote';
  exception when raise_exception then null; end;
  perform set_config('request.jwt.claim.sub',deputy::text,true);
  begin
    perform public.change_petition(room,'start',proposal,3,'{"quorum":5}');
    assert false, 'Impossible quorum';
  exception when raise_exception then null; end;
  perform public.change_petition(room,'start',proposal,3,'{"quorum":2,"deadline":"2000-01-01"}');
  begin
    perform public.change_petition(room,'vote',proposal,3,'{"approve":"yes"}');
    assert false, 'Accepted malformed vote';
  exception when raise_exception then null; end;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  begin
    perform public.change_petition(room,'vote',proposal,3,'{"approve":true}');
    raise exception 'Non-member voted';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',deputy::text,true);
  perform public.change_petition(room,'vote',proposal,3,'{"approve":false}');
  assert public.group_petitions(room,proposal)#>>'{items,0,my_vote}' = 'false';
  perform public.change_petition(room,'vote',proposal,3,'{"approve":true}');
  perform set_config('request.jwt.claim.sub',leader::text,true);
  item := public.group_petitions(room,proposal)->'items'->0;
  assert item->>'total_votes' = '1' and item->>'status' = 'voting'
    and item->>'my_vote' is null and item->>'approvals' is null
    and (item->>'deadline')::timestamptz between now() + interval '7 days' and now() + interval '8 days';
  begin
    perform public.change_petition(room,'edit',proposal,3,content);
    assert false, 'Manager edited a live vote';
  exception when raise_exception then null; end;
  begin
    perform public.change_petition(room,'approve',proposal,3);
    assert false, 'Manager overrode result';
  exception when raise_exception then null; end;
  begin
    perform public.change_petition(tribe,'vote',proposal,3,'{"approve":false}');
    assert false, 'Cross-group vote';
  exception when insufficient_privilege then null; end;
  perform public.change_petition(room,'vote',proposal,3,'{"approve":true}');
  tied := public.change_petition(room,'create',details=>content);
  short := public.change_petition(room,'create',details=>content);
  for i in 1..2 loop
    perform public.change_petition(room,'submit',case i when 1 then tied else short end,1);
    perform public.change_petition(room,'comment',case i when 1 then tied else short end,1,'{"body":"Please review"}');
    perform public.change_petition(room,'start',case i when 1 then tied else short end,1,'{"quorum":2}');
    perform public.change_petition(room,'vote',case i when 1 then tied else short end,1,'{"approve":true}');
  end loop;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  perform public.change_petition(room,'vote',tied,1,'{"approve":false}');
  assert jsonb_array_length(public.group_petitions(room,null,tied)->'items') = 1;
  reset role;
  perform set_config('request.jwt.claim.sub','',true);
  delete from public.community_members where community_id = room and user_id = reader;
  update petition_private.petitions set deadline = statement_timestamp() - interval '1 second'
    where community_id = room;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',reader::text,true);
  begin
    perform public.group_petitions(room,tied);
    raise exception 'Former member can read';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',leader::text,true);
  assert public.group_petitions(room,tied)#>>'{items,0,status}' = 'rejected';
  assert public.group_petitions(room,short)#>>'{items,0,status}' = 'rejected';
  item := public.group_petitions(room,proposal)->'items'->0;
  assert item->>'status' = 'approved' and item->>'approvals' = '2';
  begin
    perform public.change_petition(room,'vote',proposal,3,'{"approve":false}');
    assert false, 'Late vote';
  exception when raise_exception then null; end;
end;
$$;
rollback;
