-- What 1.5.0 adds to the database (also at the end of schema.sql).
-- Run once by .github/workflows/release.yml before the update goes out.

-- ───────────── Ticks, online, blocking (1.5.0) ─────────────
-- Each member's copy of a chat remembers when their phone last got its messages
-- (one tick → two ticks) and when they last read it (two coloured ticks).
alter table public.conversation_members add column if not exists delivered_at timestamptz;
alter table public.conversation_members add column if not exists read_at timestamptz;

-- Privacy: hiding read ticks or last seen also hides other people's from you.
alter table public.profiles add column if not exists hide_read boolean not null default false;
alter table public.profiles add column if not exists hide_seen boolean not null default false;

-- Only touches chats with something new, so a second call changes nothing
-- (and the home screen, which listens to these rows, doesn't loop).
create or replace function public.mark_delivered() returns void
language sql security definer set search_path = public as $$
  update conversation_members m set delivered_at = now()
  from conversations c
  where m.user_id = auth.uid() and c.id = m.conversation_id
    and (m.delivered_at is null or m.delivered_at < c.last_message_at);
$$;

create or replace function public.mark_read(conv uuid) returns void
language plpgsql security definer set search_path = public as $$
declare hidden boolean := coalesce((select hide_read from profiles where id = auth.uid()), false);
begin
  update conversation_members m set
    delivered_at = now(),
    read_at = case when hidden then m.read_at else now() end
  from conversations c
  where m.conversation_id = conv and m.user_id = auth.uid() and c.id = conv
    and (m.delivered_at is null or m.delivered_at < c.last_message_at
         or (not hidden and (m.read_at is null or m.read_at < c.last_message_at)));
end $$;

-- ───── Blocking ─────
create table if not exists public.blocks (
  blocker uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  blocked uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked),
  check (blocker <> blocked)
);
alter table public.blocks enable row level security;
drop policy if exists "blocks_own" on public.blocks;
create policy "blocks_own" on public.blocks for all to authenticated
  using (blocker = auth.uid()) with check (blocker = auth.uid());

create or replace function public.blocked_between(a uuid, b uuid) returns boolean
language sql security definer stable set search_path = public as $$
  -- Only about yourself, so nobody can look up who blocked whom.
  select auth.uid() in (a, b)
    and exists (select 1 from blocks where (blocker = a and blocked = b) or (blocker = b and blocked = a));
$$;

-- A one-to-one chat where either person blocked the other.
create or replace function public.dm_blocked(conv uuid) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (
    select 1 from conversations c join conversation_members o on o.conversation_id = c.id
    where c.id = conv and not c.is_group and o.user_id <> auth.uid()
      and public.blocked_between(auth.uid(), o.user_id)
  );
$$;

-- For the chat screen: 'me' when I blocked the other person, 'them' when they blocked me.
create or replace function public.dm_block(conv uuid) returns text
language sql security definer stable set search_path = public as $$
  select case
    when exists (select 1 from blocks where blocker = auth.uid() and blocked = o.user_id) then 'me'
    when exists (select 1 from blocks where blocker = o.user_id and blocked = auth.uid()) then 'them'
  end
  from conversation_members o join conversations c on c.id = o.conversation_id
  where o.conversation_id = conv and o.user_id <> auth.uid() and not c.is_group and public.is_member(conv)
  limit 1;
$$;

-- Blocked people can't write in their one-to-one chat (either way) or ask to be friends.
-- Groups go on as before.
drop policy if exists "blocked_send" on public.messages;
create policy "blocked_send" on public.messages as restrictive for insert to authenticated
  with check (not public.dm_blocked(conversation_id));
drop policy if exists "blocked_friend" on public.friendships;
create policy "blocked_friend" on public.friendships as restrictive for insert to authenticated
  with check (not public.blocked_between(requester, addressee));

-- Statuses: as before, but never between blocked people.
create or replace function public.can_see_status(owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select owner = auth.uid()
    or (
      not public.blocked_between(auth.uid(), owner)
      and (
        exists (
          select 1 from friendships
          where status = 'accepted'
            and ((requester = auth.uid() and addressee = owner) or (requester = owner and addressee = auth.uid()))
        )
        or exists (
          select 1 from conversation_members a
          join conversation_members b on b.conversation_id = a.conversation_id
          join conversations c on c.id = a.conversation_id
          where c.is_group and a.user_id = auth.uid() and b.user_id = owner
        )
      )
    );
$$;

-- ───── Online and last seen ─────
-- Read and written only through the functions below.
create table if not exists public.presence (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  online boolean not null default false,
  seen_at timestamptz not null default now()
);
alter table public.presence enable row level security;

-- The app says "here" every minute while open, and "gone" when it closes.
create or replace function public.touch(here boolean) returns void
language sql security definer set search_path = public as $$
  insert into presence (user_id, online, seen_at) values (auth.uid(), here, now())
  on conflict (user_id) do update set online = excluded.online, seen_at = now();
$$;

-- Online counts only with a recent "here", in case the app closed without saying so.
create or replace function public.presence_of(ids uuid[])
returns table (user_id uuid, online boolean, seen_at timestamptz)
language sql security definer stable set search_path = public as $$
  select p.user_id, p.online and p.seen_at > now() - interval '2 minutes', p.seen_at
  from presence p
  join profiles who on who.id = p.user_id
  where p.user_id = any(ids)
    and p.user_id <> auth.uid()
    and not who.hide_seen
    and not coalesce((select hide_seen from profiles where id = auth.uid()), false)
    and not public.blocked_between(auth.uid(), p.user_id);
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'mark_delivered()', 'mark_read(uuid)', 'blocked_between(uuid, uuid)', 'dm_blocked(uuid)',
    'dm_block(uuid)', 'touch(boolean)', 'presence_of(uuid[])'
  ] loop
    execute format('revoke execute on function public.%s from anon, public', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ───────────── Home-made emojis (1.5.0) ─────────────
-- A picture in the media bucket; messages carry its path, so anyone who got one can keep it.
create table if not exists public.saved_emojis (
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  path text not null check (path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}.png$'),
  created_at timestamptz not null default now(),
  primary key (user_id, path)
);
alter table public.saved_emojis enable row level security;
drop policy if exists "emojis_own" on public.saved_emojis;
create policy "emojis_own" on public.saved_emojis for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
