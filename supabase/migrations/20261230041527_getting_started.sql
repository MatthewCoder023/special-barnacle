-- Leave existing profiles on their usual path. Only profiles inserted
-- after this migration are offered the optional guide at first sign-in.
alter table public.profiles
  add column show_getting_started boolean not null default false;

alter table public.profiles
  alter column show_getting_started set default true;
