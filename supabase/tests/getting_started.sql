-- Disposable database only. Use the normal profile trigger and policies.
begin;

do $$
declare
  driver uuid := gen_random_uuid();
  shop uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, raw_user_meta_data) values
    (driver, driver::text || '@example.invalid', '{"name":"Driver"}'::jsonb),
    (shop, shop::text || '@example.invalid', '{"name":"Shop","role":"provider"}'::jsonb);
  if (select count(*) from public.profiles
       where id in (driver, shop) and show_getting_started) <> 2 then
    raise exception 'New profiles did not receive the setup guide';
  end if;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub', driver::text, true);
  update public.profiles set show_getting_started = false where id = shop;
  if found then raise exception 'Changed another account’s preference'; end if;
  update public.profiles set show_getting_started = false where id = driver;
  if not found or not exists (
    select 1 from public.profiles
    where id = driver and not show_getting_started and role = 'member'
      and verification = 'none' and vehicle_id is null
  ) then raise exception 'Dismissal changed account details or failed'; end if;
  update public.profiles set region = 'Pasig' where id = driver;
  if exists (select from public.profiles where id = driver and show_getting_started)
    then raise exception 'Profile edits reopened the guide'; end if;

  perform set_config('request.jwt.claim.sub', shop::text, true);
  if not exists (select from public.profiles
      where id = shop and role = 'provider' and show_getting_started)
    then raise exception 'Other profile or role changed'; end if;
end;
$$;
rollback;
