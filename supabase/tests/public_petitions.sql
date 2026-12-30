-- Disposable database only. Exercise real client functions as different
-- accounts. Only fixtures and the passage of time run with elevated privileges.
begin;
insert into auth.users(id,email,raw_user_meta_data)
select ('12000000-0000-4000-9000-00000000000'||n)::uuid,
  'petition-public-'||n||'@example.invalid',
  case when n = 5 then '{"role":"guest"}' else '{}' end::jsonb
from generate_series(1,5) n;

do $$
declare
  leader uuid := '12000000-0000-4000-9000-000000000001';
  deputy uuid := '12000000-0000-4000-9000-000000000002';
  author uuid := '12000000-0000-4000-9000-000000000003';
  ally uuid := '12000000-0000-4000-9000-000000000004';
  guest uuid := '12000000-0000-4000-9000-000000000005';
  origin uuid := gen_random_uuid();
  other_group uuid := gen_random_uuid();
  draft bigint;
  rejected bigint;
  pub bigint;
  doc jsonb := '{"title":"Fair charger access","objective":"Keep bays available","background":"Long queues","arguments":"Reduce waiting"}';
  row_data jsonb;
  choice text;
begin
  assert not has_function_privilege('anon','public.community_petitions(bigint,bigint,text)','execute');
  assert not has_function_privilege('anon','public.change_public_petition(text,bigint,uuid,integer,text)','execute');
  assert not exists (select 1 from pg_publication_tables where schemaname='petition_private');
  assert not exists (select 1 from pg_class where relnamespace='petition_private'::regnamespace
    and relkind='r' and (not relrowsecurity or has_table_privilege('authenticated',oid,'select,insert,update,delete')
      or has_table_privilege('anon',oid,'select,insert,update,delete')));

  insert into public.communities(id,name,type,status,created_by) values
    (origin,'NCR advocates','region','approved',leader),
    (other_group,'Southern drivers','region','approved',ally);
  insert into public.community_members(community_id,user_id,role) values
    (origin,author,'member'),(origin,deputy,'officer'),(other_group,deputy,'officer');

  set local role authenticated;
  perform set_config('request.jwt.claim.sub',author::text,true);
  draft := public.change_petition(origin,'create',details=>doc);
  rejected := public.change_petition(origin,'create',details=>doc);
  perform public.change_petition(origin,'submit',draft,1);
  perform public.change_petition(origin,'submit',rejected,1);
  perform set_config('request.jwt.claim.sub',leader::text,true);
  perform public.change_petition(origin,'comment',draft,1,'{"body":"Private meeting notes"}');
  perform public.change_petition(origin,'comment',rejected,1,'{"body":"Group only"}');
  perform public.change_petition(origin,'start',draft,1,'{"quorum":1}');
  perform public.change_petition(origin,'start',rejected,1,'{"quorum":2}');
  perform public.change_petition(origin,'vote',draft,1,'{"approve":true}');
  perform public.change_petition(origin,'vote',rejected,1,'{"approve":true}');
  begin
    perform public.change_public_petition('publish',draft,origin,1);
    assert false,'Open voting published';
  exception when raise_exception then null; end;
  reset role;
  perform set_config('request.jwt.claim.sub','',true);
  update petition_private.petitions set deadline = statement_timestamp()-interval '1 day'
    where community_id = origin;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',deputy::text,true);
  begin
    perform public.change_public_petition('publish',draft,origin,1);
    assert false,'Co-Leader published without delegation';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',leader::text,true);
  assert public.community_petitions(term=>'NCR advocates')='[]'::jsonb;
  begin
    perform public.change_public_petition('publish',rejected,origin,1);
    assert false,'Insufficient quorum bypassed';
  exception when raise_exception then null; end;
  begin
    perform public.change_public_petition('publish',draft,origin,2);
    assert false,'Wrong revision';
  exception when insufficient_privilege then null; end;
  pub := public.change_public_petition('publish',draft,origin,1);
  assert pub = public.change_public_petition('publish',draft,origin,1);
  assert (public.group_petitions(origin,draft)#>>'{items,0,publication_id}')::bigint = pub;
  assert public.group_petitions(origin,draft)#>>'{items,0,status}' = 'approved';
  begin
    perform public.change_public_petition('endorse',pub,origin);
    assert false,'Origin endorsed itself';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',guest::text,true);
  row_data := public.community_petitions(pub)->0;
  assert row_data->>'title'='Fair charger access' and row_data->>'background'='Long queues'
    and not (row_data ?| array['author_id','comments','total_votes','approvals','my_vote','published_by','petition_id'])
    and row_data::text not like '%Private meeting%';
  assert jsonb_array_length(public.community_petitions(term=>'#'||pub))=1;
  assert jsonb_array_length(public.community_petitions(term=>'ncr advocates',before_id=>pub))=0;
  begin
    perform public.change_public_petition('support',pub);
    assert false,'Read-only guest supported';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',deputy::text,true);
  begin
    perform public.change_public_petition('endorse',pub,other_group);
    assert false,'Officer endorsed';
  exception when insufficient_privilege then null; end;
  perform public.change_public_petition('support',pub);
  perform public.change_public_petition('support',pub);
  assert public.community_petitions(pub)#>>'{0,supporters}'='1';
  perform public.change_public_petition('withdraw',pub);
  assert public.community_petitions(pub)#>>'{0,supporters}'='0';
  perform public.change_public_petition('support',pub);
  perform set_config('request.jwt.claim.sub',ally::text,true);
  begin
    perform public.group_petitions(origin,draft);
    assert false,'Publication disclosed private review';
  exception when insufficient_privilege then null; end;
  perform public.change_public_petition('endorse',pub,other_group);
  perform public.change_public_petition('endorse',pub,other_group);
  row_data := public.community_petitions(pub)->0;
  assert row_data->>'supporters'='1' and row_data->>'supported'='false' and row_data->>'endorsements'='1'
    and row_data->'my_endorsements'=jsonb_build_array(other_group);
  perform public.change_public_petition('revoke',pub,other_group);
  assert public.community_petitions(pub)#>>'{0,endorsements}'='0';
  perform public.change_public_petition('endorse',pub,other_group);
  begin
    perform public.change_public_petition('close',pub,other_group,outcome=>'Wrong group');
    assert false,'Foreign closure';
  exception when insufficient_privilege then null; end;

  perform set_config('request.jwt.claim.sub',leader::text,true);
  assert public.community_petitions(pub)#>'{0,my_endorsements}'='[]'::jsonb;
  begin
    perform public.change_public_petition('close',pub,origin,outcome=>'   ');
    assert false,'Empty outcome';
  exception when raise_exception then null; end;
  perform public.change_public_petition('close',pub,origin,outcome=>' Access restored ');
  assert public.group_petitions(origin,draft)#>>'{items,0,closed_at}' is not null;
  foreach choice in array array['support','withdraw','endorse','revoke','close'] loop
    begin
      perform public.change_public_petition(choice,pub,origin,outcome=>'Overwrite');
      assert false,'Changed after closure';
    exception when raise_exception then null; end;
  end loop;
  reset role;
  perform set_config('request.jwt.claim.sub','',true);
  delete from petition_private.supporters where publication_id=pub;
  delete from petition_private.endorsements where publication_id=pub;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',author::text,true);
  row_data := public.community_petitions(pub)->0;
  assert row_data->>'outcome'='Access restored' and row_data->>'supporters'='1'
    and row_data->>'endorsements'='1';
end;
$$;
rollback;
