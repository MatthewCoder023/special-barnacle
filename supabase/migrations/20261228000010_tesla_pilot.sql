-- Optional read-only Tesla pilot. Never join this table into the app snapshot.
create table public.tesla_pilot_links (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  vehicle_id uuid not null references public.vehicles (id) on delete cascade,
  revision uuid not null unique,
  pending_until timestamptz,
  sealed_tokens text,
  next_read_at timestamptz not null default now(),
  check (pending_until is null or sealed_tokens is null)
);

alter table public.tesla_pilot_links enable row level security;
revoke all on public.tesla_pilot_links from public, anon, authenticated;
grant select, insert, update, delete on public.tesla_pilot_links to service_role;

-- A different profile vehicle requires fresh consent, even for a later switch
-- back to the same catalog row. Also cancels pending authorization callbacks.
create function public.clear_tesla_pilot_link() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.tesla_pilot_links where user_id = old.id;
  return new;
end;
$$;
revoke execute on function public.clear_tesla_pilot_link() from public, anon, authenticated;
create trigger clear_tesla_pilot_after_vehicle_change
after update of vehicle_id on public.profiles
for each row when (old.vehicle_id is distinct from new.vehicle_id)
execute function public.clear_tesla_pilot_link();
