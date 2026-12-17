-- ───────────── Away (1.7.0) ─────────────
-- The app says "away" after 5 minutes open without a touch or key, and goes
-- offline after 10; last seen is then when the person last did something.

alter table public.presence add column if not exists away boolean not null default false;

-- Older apps call touch(here) and get the defaults.
drop function if exists public.touch(boolean);
create or replace function public.touch(here boolean, away boolean default false, idle_since timestamptz default null)
returns void
language sql security definer set search_path = public as $$
  insert into presence (user_id, online, away, seen_at)
  values (auth.uid(), here, here and away, least(coalesce(idle_since, now()), now()))
  on conflict (user_id) do update set online = excluded.online, away = excluded.away, seen_at = excluded.seen_at;
$$;

drop function if exists public.presence_of(uuid[]);
create function public.presence_of(ids uuid[])
returns table (user_id uuid, online boolean, away boolean, seen_at timestamptz)
language sql security definer stable set search_path = public as $$
  select p.user_id, live, live and p.away, p.seen_at
  from presence p
  cross join lateral (select p.online and p.seen_at > now() - interval '2 minutes' as live) l
  join profiles who on who.id = p.user_id
  where p.user_id = any(ids)
    and p.user_id <> auth.uid()
    and not who.hide_seen
    and not coalesce((select hide_seen from profiles where id = auth.uid()), false)
    and not public.blocked_between(auth.uid(), p.user_id);
$$;

revoke execute on function public.touch(boolean, boolean, timestamptz) from anon, public;
grant execute on function public.touch(boolean, boolean, timestamptz) to authenticated;
revoke execute on function public.presence_of(uuid[]) from anon, public;
grant execute on function public.presence_of(uuid[]) to authenticated;

-- ───────────── Polls (1.7.0) ─────────────
-- A poll is a message: the question in content, meta = {options: [..], multi: bool}.

alter table public.messages drop constraint if exists messages_type_check;
alter table public.messages add constraint messages_type_check
  check (type in ('text', 'image', 'video', 'voice', 'sticker', 'call', 'file', 'poll'));

-- The chat list shows a poll's question.
create or replace function public.on_message_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update conversations set
    last_message_text = case when new.type in ('text', 'file', 'poll') then left(new.content, 120) else null end,
    last_message_type = new.type,
    last_message_at = new.created_at
  where id = new.conversation_id;
  return new;
end $$;

create table if not exists public.poll_votes (
  message_id uuid not null references public.messages(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  option smallint not null,
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, option)
);
create index if not exists poll_votes_conv on public.poll_votes (conversation_id);
alter table public.poll_votes enable row level security;

-- Everyone in the chat sees who voted for what; votes change only through vote().
drop policy if exists "poll_votes_read" on public.poll_votes;
create policy "poll_votes_read" on public.poll_votes for select to authenticated
  using (public.is_member(conversation_id));

-- My answer to a poll, in place of my earlier one; an empty list takes my vote back.
create or replace function public.vote(msg uuid, choices int[]) returns void
language plpgsql security definer set search_path = public as $$
declare
  m messages;
  n int;
begin
  select * into m from messages where id = msg and type = 'poll';
  if m.id is null or not public.is_member(m.conversation_id) then
    raise exception 'not in this chat';
  end if;
  n := coalesce(jsonb_array_length(m.meta -> 'options'), 0);
  choices := array(select distinct c from unnest(coalesce(choices, '{}')) c where c >= 0 and c < n);
  if not coalesce((m.meta ->> 'multi')::boolean, false) and cardinality(choices) > 1 then
    raise exception 'one answer only';
  end if;
  delete from poll_votes where message_id = msg and user_id = auth.uid();
  insert into poll_votes (message_id, conversation_id, user_id, option)
  select msg, m.conversation_id, auth.uid(), c from unnest(choices) c;
end $$;

revoke execute on function public.vote(uuid, int[]) from anon, public;
grant execute on function public.vote(uuid, int[]) to authenticated;

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'poll_votes') then
    alter publication supabase_realtime add table public.poll_votes;
  end if;
end $$;

-- Pushes to browsers (web/sw.js): their tokens are marked, as Firebase needs them
-- sent differently from the phone app's.
alter table public.push_tokens add column if not exists web boolean not null default false;

-- ───── Channels: groups where only owners send ─────
-- A group can be set so only its owners send (owners_only). Each member can also
-- be set apart (can_send): true lets them send anyway, false stops them, even an
-- owner; null follows the group. The main owner can always send. Owners change
-- these; everyone can still react, vote and answer calls.
alter table public.conversations add column if not exists owners_only boolean not null default false;
alter table public.conversation_members add column if not exists can_send boolean;

create or replace function public.can_send(conv uuid) returns boolean
language sql security definer stable set search_path = public as $$
  select coalesce((
    select c.created_by = auth.uid() or coalesce(m.can_send, not c.owners_only or m.role = 'admin')
    from conversation_members m join conversations c on c.id = m.conversation_id
    where m.conversation_id = conv and m.user_id = auth.uid()
  ), false);
$$;
revoke execute on function public.can_send(uuid) from anon, public;
grant execute on function public.can_send(uuid) to authenticated;

-- Restrictive: added to the other insert checks. Call records are written by
-- whoever called, and calls stay open to everyone.
drop policy if exists "msg_send_allowed" on public.messages;
create policy "msg_send_allowed" on public.messages as restrictive for insert to authenticated
  with check (type = 'call' or public.can_send(conversation_id));

-- Every member may rename the group, but only owners say who sends.
create or replace function public.guard_owners_only() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.owners_only is distinct from old.owners_only and auth.uid() is not null
     and not public.is_admin(new.id) then
    raise exception 'only the group''s owners choose who sends';
  end if;
  return new;
end $$;
drop trigger if exists conversations_owners_only on public.conversations;
create trigger conversations_owners_only before update on public.conversations
  for each row execute function public.guard_owners_only();
