-- Public inside EVyahe means signed-in accounts, including the guest role.
-- Group discussions and their membership policies remain entirely separate.
create table public.forum_posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  category text not null check (category in (
    'ownership','charging','battery','maintenance','recommendations','policy','trips','general'
  )),
  is_question boolean not null default false,
  title text not null check (char_length(title) between 1 and 140 and title ~ '[^[:space:]]'),
  body text not null check (char_length(body) between 1 and 5000 and body ~ '[^[:space:]]'),
  created_at timestamptz not null default clock_timestamp()
);
create index forum_posts_recent on public.forum_posts(created_at desc, id desc);
create index forum_posts_category on public.forum_posts(category, created_at desc, id desc);
create index forum_posts_author on public.forum_posts(author_id);

create table public.forum_replies (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.forum_posts(id) on delete cascade,
  author_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 2000 and body ~ '[^[:space:]]'),
  created_at timestamptz not null default clock_timestamp()
);
create index forum_replies_thread on public.forum_replies(post_id, created_at desc, id desc);
create index forum_replies_author on public.forum_replies(author_id);

alter table public.forum_posts enable row level security;
alter table public.forum_replies enable row level security;
revoke all on public.forum_posts, public.forum_replies from public, anon, authenticated;
grant select on public.forum_posts, public.forum_replies to authenticated;
-- Clients cannot supply authors, timestamps or IDs, or edit another user's work.
grant insert(category, is_question, title, body) on public.forum_posts to authenticated;
grant insert(post_id, body) on public.forum_replies to authenticated;

create policy "Read public forum posts" on public.forum_posts
  for select to authenticated using ((select auth.uid()) is not null);
create policy "Read public forum replies" on public.forum_replies
  for select to authenticated using ((select auth.uid()) is not null);

-- Consult the current protected profile for every write. A previously issued
-- token or a stale composer cannot bypass a verification or role change.
create policy "Verified members publish forum posts" on public.forum_posts
  for insert to authenticated with check (
    author_id = (select auth.uid()) and exists (
      select 1 from public.profiles p where p.id = (select auth.uid())
        and p.role = 'member' and p.verification = 'verified'
    )
  );
create policy "Verified members publish forum replies" on public.forum_replies
  for insert to authenticated with check (
    author_id = (select auth.uid()) and exists (
      select 1 from public.profiles p where p.id = (select auth.uid())
        and p.role = 'member' and p.verification = 'verified'
    )
  );

-- One look-ahead record lets the UI omit an empty next page. Search is a
-- literal substring, so punctuation and SQL wildcard characters stay literal.
create function public.forum_feed(
  search_text text default '', topic text default null, unanswered boolean default false,
  before_time timestamptz default null, before_id uuid default null
) returns table (
  id uuid, author_id uuid, category text, is_question boolean, title text,
  body text, created_at timestamptz, reply_count bigint
) language sql stable security invoker set search_path = '' as $$
  select p.id, p.author_id, p.category, p.is_question, p.title,
    p.body, p.created_at,
    (select count(*) from public.forum_replies r where r.post_id = p.id)
  from public.forum_posts p
  where (before_time is null or (p.created_at, p.id) < (before_time, before_id))
    and (topic is null or p.category = topic)
    and (not unanswered or (p.is_question and not exists (
      select 1 from public.forum_replies r where r.post_id = p.id
    )))
    and (search_text = '' or strpos(lower(p.title), lower(search_text)) > 0
      or strpos(lower(p.body), lower(search_text)) > 0)
  order by p.created_at desc, p.id desc limit 21;
$$;

-- A missing post yields NULL rather than reviving an old feed preview.
create function public.forum_thread(
  target uuid, before_time timestamptz default null, before_id uuid default null
) returns jsonb language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'post', to_jsonb(p) || jsonb_build_object('reply_count',
      (select count(*) from public.forum_replies r where r.post_id = p.id)),
    'replies', coalesce((
      select jsonb_agg(page order by page.created_at desc, page.id desc)
      from (
        select r.* from public.forum_replies r
        where r.post_id = p.id
          and (before_time is null or (r.created_at, r.id) < (before_time, before_id))
        order by r.created_at desc, r.id desc limit 21
      ) page
    ), '[]'::jsonb)
  ) from public.forum_posts p where p.id = target;
$$;

revoke all on function public.forum_feed(text,text,boolean,timestamptz,uuid),
  public.forum_thread(uuid,timestamptz,uuid) from public, anon;
grant execute on function public.forum_feed(text,text,boolean,timestamptz,uuid),
  public.forum_thread(uuid,timestamptz,uuid) to authenticated;
