-- Fixes C1 to C3 from the codebase assessment (30 November 2026).
--
-- C1  Notifications were written by the app, and any signed-in user could
--     insert one for anyone. They are now created only by the database, from
--     the action that causes them, and clients can no longer insert them.
-- C2  Ballots were not checked, so an out-of-range option could break a
--     poll for everyone. Each ballot is now validated against its poll.
-- C3  An RSVP or vote could be moved to another event or poll by updating
--     its key, and event capacity was checked only in the app. Both are now
--     enforced here.

-- ───────────────────────── C1 Notifications ─────────────────────────

-- Sends one notification, respecting the recipient's preferences. Account
-- notices (approvals, verification, reviews of a listing) are always sent.
create or replace function public.notify_user(
  uid uuid, title text, body text, kind text default 'community'
) returns void
language plpgsql security definer set search_path = public as $$
begin
  if uid is null then
    return;
  end if;
  insert into notifications (user_id, title, body)
  select p.id, notify_user.title, notify_user.body
  from profiles p
  where p.id = uid
    and case kind
      when 'community' then p.notify_community
      when 'events' then p.notify_events
      when 'polls' then p.notify_polls
      else true
    end;
end;
$$;

-- Sends a notification to every member of a community or tribe except one.
create or replace function public.notify_members(
  cid uuid, except_user uuid, title text, body text, kind text default 'community'
) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into notifications (user_id, title, body)
  select p.id, notify_members.title, notify_members.body
  from community_members m
  join profiles p on p.id = m.user_id
  where m.community_id = cid
    and m.user_id is distinct from except_user
    and case kind
      when 'community' then p.notify_community
      when 'events' then p.notify_events
      when 'polls' then p.notify_polls
      else true
    end;
end;
$$;

-- An announcement posted for a new event is not announced twice: the event
-- itself sends the notice (see notify_new_event).
alter table public.announcements
  add column if not exists event_id uuid references public.events (id) on delete set null;

-- Join request approved: someone else added the user as a member.
create or replace function public.notify_member_added() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.role = 'member' and new.user_id is distinct from auth.uid() then
    perform notify_user(
      new.user_id, 'Request approved',
      'You are now a member of ' || (select name from communities where id = new.community_id) || '.'
    );
  end if;
  return new;
end;
$$;

create trigger notify_member_added
  after insert on public.community_members
  for each row execute function public.notify_member_added();

-- Join request declined: a manager removed the request without admitting
-- the user. The app admits the member before removing the request.
create or replace function public.notify_request_declined() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.user_id is distinct from auth.uid()
    and not exists (
      select 1 from community_members
      where community_id = old.community_id and user_id = old.user_id
    )
  then
    perform notify_user(
      old.user_id, 'Request declined',
      'Your request to join ' || (select name from communities where id = old.community_id) || ' was declined.'
    );
  end if;
  return old;
end;
$$;

create trigger notify_request_declined
  after delete on public.join_requests
  for each row execute function public.notify_request_declined();

create or replace function public.notify_role_changed() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.role is distinct from old.role and new.role in ('officer', 'member') then
    perform notify_user(
      new.user_id, 'Role updated',
      'You are now ' || new.role || ' of ' || (select name from communities where id = new.community_id) || '.'
    );
  end if;
  return new;
end;
$$;

create trigger notify_role_changed
  after update of role on public.community_members
  for each row execute function public.notify_role_changed();

create or replace function public.notify_announcement() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.event_id is null then
    perform notify_members(
      new.community_id, new.author_id, 'New announcement',
      (select name from communities where id = new.community_id) || ': ' || new.title
    );
  end if;
  return new;
end;
$$;

create trigger notify_announcement
  after insert on public.announcements
  for each row execute function public.notify_announcement();

create or replace function public.notify_new_event() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform notify_members(
    new.community_id, new.creator_id, 'New event',
    (select name from communities where id = new.community_id) || ': ' || new.title,
    'events'
  );
  return new;
end;
$$;

create trigger notify_new_event
  after insert on public.events
  for each row execute function public.notify_new_event();

create or replace function public.notify_event_cancelled() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.cancelled and not old.cancelled then
    perform notify_user(r.user_id, 'Event cancelled', new.title, 'events')
    from rsvps r
    where r.event_id = new.id and r.user_id is distinct from auth.uid();
  end if;
  return new;
end;
$$;

create trigger notify_event_cancelled
  after update of cancelled on public.events
  for each row execute function public.notify_event_cancelled();

create or replace function public.notify_poll_closed() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.closed and not old.closed then
    perform notify_members(
      new.community_id, auth.uid(), 'Poll result published', new.title, 'polls'
    );
  end if;
  return new;
end;
$$;

create trigger notify_poll_closed
  after update of closed on public.proposals
  for each row execute function public.notify_poll_closed();

create or replace function public.notify_summary() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform notify_members(
    new.community_id, new.author_id, 'Position summary published', new.title
  );
  return new;
end;
$$;

create trigger notify_summary
  after insert on public.position_summaries
  for each row execute function public.notify_summary();

create or replace function public.notify_provider_review() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  listing record;
begin
  if new.target_type = 'provider' then
    select name, owner_id into listing from providers where id = new.target_id;
    if listing.owner_id is not null and listing.owner_id <> new.author_id then
      perform notify_user(
        listing.owner_id, 'New review',
        (select name from profiles where id = new.author_id) || ' reviewed ' || listing.name || '.',
        'account'
      );
    end if;
  end if;
  return new;
end;
$$;

create trigger notify_provider_review
  after insert on public.reviews
  for each row execute function public.notify_provider_review();

create or replace function public.notify_community_decision() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status and new.status in ('approved', 'rejected') then
    perform notify_members(
      new.id, auth.uid(),
      case new.status when 'approved' then 'Community approved' else 'Community not approved' end,
      new.name
    );
  end if;
  return new;
end;
$$;

create trigger notify_community_decision
  after update of status on public.communities
  for each row execute function public.notify_community_decision();

create or replace function public.notify_listing_decision() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status and new.status in ('approved', 'rejected') then
    perform notify_user(
      new.owner_id,
      case new.status when 'approved' then 'Listing approved' else 'Listing not approved' end,
      new.name, 'account'
    );
  end if;
  return new;
end;
$$;

create trigger notify_listing_decision
  after update of status on public.providers
  for each row execute function public.notify_listing_decision();

create or replace function public.notify_verification_decision() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.verification is distinct from old.verification
    and old.verification = 'pending'
    and new.verification in ('verified', 'rejected')
  then
    perform notify_user(
      new.id,
      case new.verification when 'verified' then 'Ownership verified' else 'Verification declined' end,
      case new.verification
        when 'verified' then 'Your profile now shows the verified-owner label.'
        else 'You can submit a new proof from Profile.'
      end,
      'account'
    );
  end if;
  return new;
end;
$$;

create trigger notify_verification_decision
  after update of verification on public.profiles
  for each row execute function public.notify_verification_decision();

-- Clients can no longer write notifications; they only read and mark their
-- own as read.
drop policy "send notifications" on public.notifications;

-- ─────────────────────────── C2 Ballots ───────────────────────────

-- A ballot holds option indexes. Each must exist in the poll and appear
-- once; a single-choice poll takes exactly one. The vote cannot be moved to
-- another poll or voter (C3), and the server sets the time.
create or replace function public.guard_vote() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  option_count int;
  is_ranked boolean;
begin
  if tg_op = 'UPDATE'
    and (new.proposal_id <> old.proposal_id or new.user_id <> old.user_id)
  then
    raise exception 'A vote cannot be moved to another poll.' using errcode = '42501';
  end if;

  select cardinality(options), ranked into option_count, is_ranked
  from proposals where id = new.proposal_id;

  if exists (select 1 from unnest(new.choice) c where c is null or c < 0 or c >= option_count)
    or cardinality(new.choice) <> (select count(distinct c) from unnest(new.choice) c)
    or (not is_ranked and cardinality(new.choice) <> 1)
  then
    raise exception 'That ballot does not match the poll''s options.' using errcode = '23514';
  end if;

  new.updated_at := now();
  return new;
end;
$$;

create trigger guard_vote
  before insert or update on public.votes
  for each row execute function public.guard_vote();

-- ─────────────────────────── C3 RSVPs ───────────────────────────

-- An RSVP cannot be moved to another event or member, and a new RSVP is
-- refused once the event is full. Changing the battery level of an
-- existing RSVP is still allowed when the event is full.
create or replace function public.guard_rsvp() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  event_capacity int;
begin
  if tg_op = 'UPDATE' then
    if new.event_id <> old.event_id or new.user_id <> old.user_id then
      raise exception 'An RSVP cannot be moved to another event.' using errcode = '42501';
    end if;
    return new;
  end if;

  -- Lock the event so two members cannot take the last place at once.
  select capacity into event_capacity from events where id = new.event_id for update;

  if not exists (
      select 1 from rsvps where event_id = new.event_id and user_id = new.user_id
    )
    and (select count(*) from rsvps where event_id = new.event_id) >= event_capacity
  then
    raise exception 'This event is full.' using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger guard_rsvp
  before insert or update on public.rsvps
  for each row execute function public.guard_rsvp();

-- ───────────────────────── Function privileges ─────────────────────────
-- None of these are called by the app; triggers still fire.

revoke execute on function
  public.notify_user(uuid, text, text, text),
  public.notify_members(uuid, uuid, text, text, text),
  public.notify_member_added(),
  public.notify_request_declined(),
  public.notify_role_changed(),
  public.notify_announcement(),
  public.notify_new_event(),
  public.notify_event_cancelled(),
  public.notify_poll_closed(),
  public.notify_summary(),
  public.notify_provider_review(),
  public.notify_community_decision(),
  public.notify_listing_decision(),
  public.notify_verification_decision(),
  public.guard_vote(),
  public.guard_rsvp()
from public, anon, authenticated;
