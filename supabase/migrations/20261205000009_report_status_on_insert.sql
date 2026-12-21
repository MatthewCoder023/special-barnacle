-- A new content report starts in the queue it belongs to: "open" for
-- content inside a community (its leaders and officers review it first),
-- "escalated" for content outside communities (reviews), which goes
-- straight to the platform admin. Before this, a reporter could file a
-- report already marked dismissed or removed (system documentation,
-- finding 4). Decisions are still made only through the update policy.

drop policy "anyone signed in reports" on public.content_reports;

create policy "anyone signed in reports" on public.content_reports
  for insert to authenticated
  with check (
    reporter_id = auth.uid()
    and (
      (community_id is not null and status = 'open')
      or (community_id is null and status = 'escalated')
    )
  );
