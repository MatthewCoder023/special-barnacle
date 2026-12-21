-- Usage log for paid third-party APIs called from Edge Functions, so each
-- user can be held to an hourly limit (see functions/mapbox-directions).
-- Only the service role reads or writes it; clients have no access.
create table public.api_usage (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null,
  created_at timestamptz not null default now()
);

create index api_usage_user_kind_time on public.api_usage (user_id, kind, created_at desc);

alter table public.api_usage enable row level security;
revoke all on public.api_usage from anon, authenticated;

-- The cleanup job needs pg_cron. It is normally already on (the news
-- schedule enables it), but this makes the migration work on its own.
create extension if not exists pg_cron with schema pg_catalog;

-- Rows older than a day are no longer needed for the hourly limit.
create or replace function public.prune_api_usage() returns void
language sql security definer set search_path = '' as $$
  delete from public.api_usage where created_at < now() - interval '1 day';
$$;
revoke execute on function public.prune_api_usage() from public, anon, authenticated;

select cron.schedule('prune-api-usage', '15 3 * * *', 'select public.prune_api_usage()');
