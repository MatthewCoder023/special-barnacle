-- Co-Leader is the display name of the existing group-scoped officer role.
-- Leave memberships, permissions and historical notifications unchanged.
create or replace function public.notify_role_changed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.role is distinct from old.role and new.role in ('officer', 'member') then
    perform public.notify_user(
      new.user_id, 'Role updated',
      'You are now a ' || case new.role when 'officer' then 'Co-Leader' else 'member' end
        || ' of ' || (select name from public.communities where id = new.community_id) || '.'
    );
  end if;
  return new;
end;
$$;
revoke execute on function public.notify_role_changed() from public, anon, authenticated;
