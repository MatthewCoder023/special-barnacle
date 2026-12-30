-- A group or Tribe *is* its conversation. Its existing membership is the
-- only access list. Disabling chat suspends access without deleting history.
alter table public.communities add column chat_enabled boolean not null default true;

-- now() is the transaction start. A request may wait for approval locks
-- while messages arrive. Stamp a new membership after guard_community_entry
-- has checked the application, using the same clock as message insertion.
create function public.stamp_membership_start() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.joined_at := clock_timestamp();
  return new;
end;
$$;
create trigger stamp_membership_start before insert on public.community_members
  for each row when (auth.uid() is not null)
  execute function public.stamp_membership_start();
revoke execute on function public.stamp_membership_start() from public, anon, authenticated;

create table public.group_chat_messages (
  id bigint generated always as identity primary key,
  community_id uuid not null references public.communities(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text,
  created_at timestamptz not null default clock_timestamp(),
  removed_at timestamptz,
  constraint valid_chat_body check (
    (removed_at is null and body is not null and char_length(body) between 1 and 2000
      and body ~ '[^[:space:]]')
    or (removed_at is not null and body is null)
  )
);
create index group_chat_history_idx on public.group_chat_messages(community_id, id desc);

-- Only the reader's own cursor and preference are stored. Revoking a parent
-- also removes these rows from its Tribes through the membership cascade.
create table public.group_chat_preferences (
  community_id uuid not null,
  user_id uuid not null,
  last_read_id bigint not null default 0 check (last_read_id >= 0),
  muted boolean not null default false,
  primary key (community_id, user_id),
  foreign key (community_id, user_id)
    references public.community_members(community_id, user_id) on delete cascade
);

-- Returns null for closed/disabled groups, guests, nonmembers and users who
-- lost a required parent membership. Open feed visibility never grants chat.
create function public.group_chat_joined_at(cid uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select m.joined_at
  from public.community_members m join public.communities c on c.id = m.community_id
  where m.community_id = cid and m.user_id = auth.uid() and c.chat_enabled
    and public.is_participant() and public.is_member(cid);
$$;

alter table public.group_chat_messages enable row level security;
alter table public.group_chat_preferences enable row level security;
create policy "read messages during current membership" on public.group_chat_messages
  for select to authenticated using (created_at >= public.group_chat_joined_at(community_id));
create policy "read own chat preferences" on public.group_chat_preferences
  for select to authenticated using (
    user_id = auth.uid() and public.group_chat_joined_at(community_id) is not null
  );
-- Only the functions below may write. Clients cannot supply a sender, a
-- backdated message, another reader's identity or a replacement message body.
revoke all on public.group_chat_messages, public.group_chat_preferences
  from public, anon, authenticated;
grant select on public.group_chat_messages, public.group_chat_preferences to authenticated;

-- One bounded summary per eligible group, including groups with no messages.
-- All membership and time checks apply to both previews and unread counts.
create function public.group_chat_inbox()
returns table (
  community_id uuid, muted boolean, last_read_id bigint,
  unread_count bigint, latest_message jsonb
)
language sql stable security definer set search_path = '' as $$
  with eligible as materialized (
    select m.community_id, public.group_chat_joined_at(m.community_id) as joined_at,
      coalesce(p.muted, false) as muted, coalesce(p.last_read_id, 0) as last_read_id
    from public.community_members m
    left join public.group_chat_preferences p
      on p.community_id = m.community_id and p.user_id = m.user_id
    where m.user_id = auth.uid()
  )
  select g.community_id, g.muted, g.last_read_id,
    (select count(*) from public.group_chat_messages u
      where u.community_id = g.community_id and u.id > g.last_read_id
        and u.created_at >= g.joined_at and u.sender_id <> auth.uid()
        and u.removed_at is null),
    to_jsonb(latest)
  from eligible g
  left join lateral (
    select msg.* from public.group_chat_messages msg
    where msg.community_id = g.community_id and msg.created_at >= g.joined_at
      and msg.removed_at is null
    order by msg.id desc limit 1
  ) latest on true
  where g.joined_at is not null;
$$;

create function public.send_group_chat_message(cid uuid, message_body text)
returns setof public.group_chat_messages
language plpgsql security definer set search_path = '' as $$
begin
  -- Serialize sends within a conversation so a committed cursor cannot
  -- overtake a still-uncommitted earlier message in that group.
  perform 1 from public.communities where id = cid and chat_enabled
    and public.group_chat_joined_at(cid) is not null for no key update;
  if not found then
    raise exception 'Chat unavailable.' using errcode = '42501';
  end if;
  perform 1 from public.community_members
    where community_id = cid and user_id = auth.uid() for key share;
  if not found then
    raise exception 'Chat unavailable.' using errcode = '42501';
  end if;
  return query insert into public.group_chat_messages (community_id, sender_id, body)
    values (cid, auth.uid(), regexp_replace(message_body, '^[[:space:]]+|[[:space:]]+$', '', 'g'))
    returning *;
end;
$$;

create function public.update_group_chat_preferences(
  cid uuid, read_through bigint default null, mute boolean default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  joined timestamptz := public.group_chat_joined_at(cid);
begin
  if joined is null then
    raise exception 'Chat unavailable.' using errcode = '42501';
  end if;
  if read_through is not null and not exists (
    select 1 from public.group_chat_messages msg
    where msg.id = read_through and msg.community_id = cid and msg.created_at >= joined
  ) then
    raise exception 'Invalid chat cursor.' using errcode = '22023';
  end if;
  insert into public.group_chat_preferences as p (community_id, user_id, last_read_id, muted)
    values (cid, auth.uid(), coalesce(read_through, 0), coalesce(mute, false))
    on conflict (community_id, user_id) do update
      set last_read_id = greatest(p.last_read_id, excluded.last_read_id),
          muted = coalesce(mute, p.muted);
end;
$$;

-- Redact in place so pagination and read positions remain valid. Only a
-- current Leader or Co-Leader of this exact group can moderate its messages.
create function public.remove_group_chat_message(cid uuid, message_id bigint)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can_manage(cid) then
    raise exception 'Chat moderation unavailable.' using errcode = '42501';
  end if;
  update public.group_chat_messages
    set body = null, removed_at = clock_timestamp()
    where community_id = cid and id = message_id and removed_at is null
      and created_at >= public.group_chat_joined_at(cid);
  if not found then
    raise exception 'Message unavailable.' using errcode = '42501';
  end if;
end;
$$;

revoke execute on function
  public.group_chat_joined_at(uuid),
  public.group_chat_inbox(),
  public.send_group_chat_message(uuid, text),
  public.update_group_chat_preferences(uuid, bigint, boolean),
  public.remove_group_chat_message(uuid, bigint)
from public, anon;
grant execute on function
  public.group_chat_joined_at(uuid),
  public.group_chat_inbox(),
  public.send_group_chat_message(uuid, text),
  public.update_group_chat_preferences(uuid, bigint, boolean),
  public.remove_group_chat_message(uuid, bigint)
to authenticated;
