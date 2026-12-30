-- Reports contain only references and a fixed reason. Message visibility,
-- including redaction and image access, still comes from the original chat.
create table chat_private.message_reports (
  id bigint generated always as identity primary key,
  community_id uuid not null references public.communities(id) on delete cascade,
  message_id bigint not null references public.group_chat_messages(id) on delete cascade,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reason text not null check (reason in (
    'Spam or selling', 'Inaccurate information', 'Harassment or abuse',
    'Inappropriate image', 'Off-topic'
  )),
  created_at timestamptz not null default clock_timestamp(),
  dismissed_at timestamptz,
  dismissed_by uuid references public.profiles(id) on delete set null,
  unique (message_id, reporter_id)
);
create index message_reports_queue on chat_private.message_reports(community_id, id desc);
create index message_reports_reporter on chat_private.message_reports(reporter_id);
create index message_reports_reviewer on chat_private.message_reports(dismissed_by);
alter table chat_private.message_reports enable row level security;
revoke all on chat_private.message_reports from public, anon, authenticated;

create function chat_private.report_message(cid uuid, mid bigint, complaint text)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  -- Lock the message until the report commits. Removed messages close all
  -- associated reports automatically via the queue's join below.
  perform 1 from public.group_chat_messages m
    where m.community_id = cid and m.id = mid and m.sender_id <> auth.uid()
      and m.created_at >= public.group_chat_joined_at(cid) and m.removed_at is null
      and (complaint <> 'Inappropriate image' or m.image_id is not null)
    for share;
  if not found then
    raise exception 'Message unavailable.' using errcode = '42501';
  end if;
  insert into chat_private.message_reports (community_id, message_id, reporter_id, reason)
    values (cid, mid, auth.uid(), complaint)
    on conflict (message_id, reporter_id) do nothing;
  return found;
end;
$$;

-- Only another current group moderator can review a report. The reporter's
-- identity is never returned. A new admission cannot unlock earlier content.
create function chat_private.open_reports(cid uuid, before_id bigint)
returns table(report_id bigint, reason text, message jsonb)
language sql stable security definer set search_path = '' as $$
  select r.id, r.reason, to_jsonb(m)
    from chat_private.message_reports r
    join public.group_chat_messages m on m.id = r.message_id and m.community_id = r.community_id
    where r.community_id = cid and r.dismissed_at is null and m.removed_at is null
      and (before_id is null or r.id < before_id)
      and public.can_manage(cid) and m.sender_id <> auth.uid()
      and m.created_at >= public.group_chat_joined_at(cid)
    order by r.id desc limit 30;
$$;

create function chat_private.dismiss_report(cid uuid, rid bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update chat_private.message_reports r
    set dismissed_at = clock_timestamp(), dismissed_by = auth.uid()
    from public.group_chat_messages m
    where r.id = rid and r.community_id = cid and r.dismissed_at is null
      and m.community_id = cid and m.id = r.message_id and m.removed_at is null
      and public.can_manage(cid) and m.sender_id <> auth.uid()
      and m.created_at >= public.group_chat_joined_at(cid);
  if not found then
    raise exception 'Report unavailable.' using errcode = '42501';
  end if;
end;
$$;

create function public.report_group_chat_message(cid uuid, mid bigint, complaint text)
returns boolean language sql security invoker set search_path = '' as $$
  select chat_private.report_message(cid, mid, complaint);
$$;

create function public.group_chat_reports(cid uuid, before_id bigint default null)
returns table(report_id bigint, reason text, message jsonb)
language sql stable security invoker set search_path = '' as $$
  select * from chat_private.open_reports(cid, before_id);
$$;

create function public.dismiss_group_chat_report(cid uuid, rid bigint)
returns void language sql security invoker set search_path = '' as $$
  select chat_private.dismiss_report(cid, rid);
$$;

-- One current alert per unread conversation. No copied text, persistent
-- notification rows, or fan-out writes. Reading notifications never advances
-- the chat cursor. Reuse the inbox's admission, redaction and unread rules.
create function public.group_chat_alerts()
returns table(community_id uuid, unread_count bigint, joined_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select i.community_id, i.unread_count, public.group_chat_joined_at(i.community_id)
    from public.group_chat_inbox() i
    where not i.muted and i.unread_count > 0 and exists (
      select 1 from public.profiles p where p.id = (select auth.uid()) and p.notify_community
    )
    order by (i.latest_message->>'id')::bigint desc limit 50;
$$;

revoke all on function
  chat_private.report_message(uuid,bigint,text), chat_private.open_reports(uuid,bigint),
  chat_private.dismiss_report(uuid,bigint), public.report_group_chat_message(uuid,bigint,text),
  public.group_chat_reports(uuid,bigint), public.dismiss_group_chat_report(uuid,bigint),
  public.group_chat_alerts() from public, anon;
grant execute on function
  chat_private.report_message(uuid,bigint,text), chat_private.open_reports(uuid,bigint),
  chat_private.dismiss_report(uuid,bigint), public.report_group_chat_message(uuid,bigint,text),
  public.group_chat_reports(uuid,bigint), public.dismiss_group_chat_report(uuid,bigint),
  public.group_chat_alerts() to authenticated;
