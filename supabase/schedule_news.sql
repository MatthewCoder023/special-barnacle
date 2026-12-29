-- Runs the fetch-ev-news Edge Function every day at 6:00 AM Philippine time
-- (22:00 UTC). Configure the schedule before deploying the protected function.
--
-- Replace <project-ref> with the project's reference and <anon-key> with the
-- legacy anon key for the gateway. The separate job credential belongs in
-- Supabase Vault as news_cron_secret and Edge secrets as NEWS_CRON_SECRET.
-- Use the same random value of at least 32 characters for both.

begin;

create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;

do $$
begin
  if not exists (
    select 1 from vault.decrypted_secrets
    where name = 'news_cron_secret' and length(trim(decrypted_secret)) >= 32
  ) then
    raise exception 'Set news_cron_secret in Vault before replacing the news schedule';
  end if;
end;
$$;

select cron.unschedule('fetch-ev-news-daily')
where exists (select 1 from cron.job where jobname = 'fetch-ev-news-daily');

select cron.schedule(
  'fetch-ev-news-daily',
  '0 22 * * *',
  $$
  select net.http_post(
    url := 'https://<project-ref>.supabase.co/functions/v1/fetch-ev-news',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer <anon-key>',
      'x-news-cron-secret', (select decrypted_secret from vault.decrypted_secrets
                             where name = 'news_cron_secret')
    ),
    body := '{}'::jsonb
  );
  $$
);

commit;
