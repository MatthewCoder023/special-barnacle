-- Platform roles still come exclusively from profiles via public.is_admin().
-- An officer can review an open report in their own community. Once the
-- report is escalated or closed, only a platform admin can update it.
alter policy "review reports" on public.content_reports
  using (
    public.is_admin()
    or (status = 'open' and community_id is not null and public.can_manage(community_id))
  )
  with check (
    public.is_admin()
    or (status in ('escalated', 'removed', 'dismissed')
        and community_id is not null and public.can_manage(community_id))
  );

-- RLS checks each row before and after an update independently. Also prevent
-- a reviewer from changing the reporter, target or group during a decision.
create function public.guard_report_review() returns trigger
language plpgsql set search_path = '' as $$
begin
  if auth.uid() is not null and not public.is_admin()
      and (to_jsonb(new) - 'status') is distinct from (to_jsonb(old) - 'status') then
    raise exception 'Only the report status can be changed' using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger guard_report_review
  before update on public.content_reports
  for each row execute function public.guard_report_review();

revoke execute on function public.guard_report_review() from public, anon, authenticated;
