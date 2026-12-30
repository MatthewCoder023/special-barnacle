-- Realtime tells a client when to re-read, never what to display. Keep
-- private messages, preferences and membership records out of the publication.
-- Opaque primary keys also keep replication deletes free of group/user IDs.
create table public.group_chat_activity (
  id uuid primary key default gen_random_uuid(),
  community_id uuid not null unique references public.communities(id) on delete cascade,
  changed_at timestamptz not null default clock_timestamp(),
  reload_history boolean not null
);

-- An evicted member can no longer see activity in the old room. A separate
-- personal signal tells that device to discard stale access, even on removal.
create table public.group_chat_access_changes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  changed_at timestamptz not null default clock_timestamp()
);

alter table public.group_chat_activity enable row level security;
alter table public.group_chat_access_changes enable row level security;
revoke all on public.group_chat_activity, public.group_chat_access_changes
  from public, anon, authenticated;
grant select on public.group_chat_activity, public.group_chat_access_changes to authenticated;
create policy "current members see activity" on public.group_chat_activity
  for select to authenticated using (changed_at >= public.group_chat_joined_at(community_id));
create policy "own access changes" on public.group_chat_access_changes
  for select to authenticated using (user_id = (select auth.uid()));

create function public.signal_group_chat_activity() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.group_chat_activity (community_id, reload_history)
    select id, tg_op <> 'INSERT' from public.communities
      where id = coalesce(new.community_id, old.community_id)
    on conflict (community_id) do update set
      changed_at = excluded.changed_at, reload_history = excluded.reload_history;
  return null;
end;
$$;
create trigger signal_group_chat_activity after insert or update or delete
  on public.group_chat_messages for each row execute function public.signal_group_chat_activity();

create function public.signal_group_chat_access() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  viewer uuid;
begin
  if tg_table_name = 'communities' then
    insert into public.group_chat_access_changes (user_id)
      select user_id from public.community_members where community_id = new.id
      order by user_id
      on conflict (user_id) do update set changed_at = excluded.changed_at;
  else
    if tg_table_name = 'profiles' then
      viewer := new.id;
    else
      viewer := coalesce(new.user_id, old.user_id);
    end if;
    insert into public.group_chat_access_changes (user_id)
      select id from public.profiles where id = viewer
      on conflict (user_id) do update set changed_at = excluded.changed_at;
  end if;
  return null;
end;
$$;
create trigger signal_group_chat_membership after insert or update or delete
  on public.community_members for each row execute function public.signal_group_chat_access();
create trigger signal_group_chat_setting after update of chat_enabled, status, parent_id
  on public.communities for each row
  when ((new.chat_enabled, new.status, new.parent_id) is distinct from
        (old.chat_enabled, old.status, old.parent_id))
  execute function public.signal_group_chat_access();
create trigger signal_group_chat_role after update of role on public.profiles
  for each row when (new.role is distinct from old.role)
  execute function public.signal_group_chat_access();

revoke execute on function public.signal_group_chat_activity(),
  public.signal_group_chat_access() from public, anon, authenticated;

-- Supabase provides this publication. Fail the migration if it is missing
-- instead of silently shipping rooms with no live updates.
alter publication supabase_realtime add table
  public.group_chat_activity, public.group_chat_access_changes;
