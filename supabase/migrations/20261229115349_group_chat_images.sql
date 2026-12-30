-- One opaque image ID per message. Keep it reserved after redaction so an
-- old upload cannot be attached again. No media bytes or URLs in Realtime.
alter table public.group_chat_messages add column image_id uuid;
create unique index group_chat_image_once on public.group_chat_messages(image_id)
  where image_id is not null;

insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('group-chat-images', 'group-chat-images', false, 2097152, array['image/png']);

create schema if not exists chat_private;
revoke all on schema chat_private from public, anon;
grant usage on schema chat_private to authenticated;

-- Use the unique image index for Storage permission checks, even when
-- other buckets have arbitrary filenames. Invalid paths yield NULL.
create function chat_private.image_key(path text) returns uuid
language sql immutable strict set search_path = '' as $$
  select case when split_part(path, '/', 3) ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.png$'
    then left(split_part(path, '/', 3), 36)::uuid end;
$$;
revoke all on function chat_private.image_key(text) from public, anon;
grant execute on function chat_private.image_key(text) to authenticated;

-- Only accept a new object in this member's directory. Never overwrite.
create policy "chat members upload their own images" on storage.objects
for insert to authenticated with check (
  bucket_id = 'group-chat-images'
  and storage.allow_only_operation('object.upload')
  and split_part(name, '/', 2) = (select auth.uid())::text
  and case when name ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f-]{36}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.png$'
    then public.group_chat_joined_at(split_part(name, '/', 1)::uuid) is not null
    else false end
);

-- Evaluate message RLS for each download. No listing, public URLs, or signed
-- URL creation that could outlive a membership or moderation decision.
create policy "chat members download visible images" on storage.objects
for select to authenticated using (
  bucket_id = 'group-chat-images'
  and storage.allow_only_operation('object.get_authenticated')
  and exists (
    select 1 from public.group_chat_messages m
    where m.image_id = chat_private.image_key(name) and m.removed_at is null
      and name = m.community_id::text || '/' || m.sender_id::text || '/' || m.image_id::text || '.png'
  )
);

-- Check links outside the caller's message visibility. Losing membership
-- must not let the uploader delete a still-visible image.
create function chat_private.can_discard_image(path text, uploader text)
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and (
    (uploader = auth.uid()::text and not exists (
      select 1 from public.group_chat_messages m
      where m.image_id = chat_private.image_key(path) and m.removed_at is null
        and path = m.community_id::text || '/' || m.sender_id::text || '/' || m.image_id::text || '.png'
    )) or exists (
      select 1 from public.group_chat_messages m
      where m.image_id = chat_private.image_key(path) and m.removed_at is not null
        and path = m.community_id::text || '/' || m.sender_id::text || '/' || m.image_id::text || '.png'
        and public.can_manage(m.community_id)
    )
  );
$$;
revoke all on function chat_private.can_discard_image(text,text) from public, anon;
grant execute on function chat_private.can_discard_image(text,text) to authenticated;

create policy "chat cleanup lookup" on storage.objects
for select to authenticated using (
  bucket_id = 'group-chat-images' and storage.allow_only_operation('object.delete_many')
  and chat_private.can_discard_image(name, owner_id)
);
create policy "chat cleanup" on storage.objects
for delete to authenticated using (
  bucket_id = 'group-chat-images' and storage.allow_only_operation('object.delete_many')
  and chat_private.can_discard_image(name, owner_id)
);

-- Use the same group lock and admission checks as the text sender. Only
-- the server binds an existing upload to a message, in one transaction.
create function chat_private.send_image(cid uuid, photo uuid, caption text)
returns setof public.group_chat_messages
language plpgsql security definer set search_path = '' as $$
declare
  viewer uuid := auth.uid();
  joined timestamptz;
begin
  perform 1 from public.communities where id = cid and chat_enabled
    and public.group_chat_joined_at(cid) is not null for no key update;
  if not found or viewer is null then
    raise exception 'Chat unavailable.' using errcode = '42501';
  end if;
  select joined_at into joined from public.community_members
    where community_id = cid and user_id = viewer for key share;
  perform 1 from storage.objects where bucket_id = 'group-chat-images'
    and name = cid::text || '/' || viewer::text || '/' || photo::text || '.png'
    and owner_id = viewer::text and created_at >= joined
    and metadata->>'mimetype' = 'image/png'
    and (metadata->>'size')::bigint between 1 and 2097152
    for update;
  if not found then
    raise exception 'Image unavailable.' using errcode = '42501';
  end if;
  return query insert into public.group_chat_messages(community_id, sender_id, image_id, body)
    values (cid, viewer, photo,
      coalesce(nullif(regexp_replace(caption, '^[[:space:]]+|[[:space:]]+$', '', 'g'), ''), 'Photo'))
    returning *;
end;
$$;

create function public.send_group_chat_image(cid uuid, photo uuid, caption text)
returns setof public.group_chat_messages
language sql security invoker set search_path = '' as $$
  select * from chat_private.send_image(cid, photo, caption);
$$;
revoke all on function chat_private.send_image(uuid,uuid,text),
  public.send_group_chat_image(uuid,uuid,text) from public, anon;
grant execute on function chat_private.send_image(uuid,uuid,text),
  public.send_group_chat_image(uuid,uuid,text) to authenticated;
