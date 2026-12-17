-- دردشة / Chat — Supabase schema
-- Paste this whole file into Supabase Dashboard → SQL Editor → Run.
-- Safe to run again after updates.

-- ───────────── Profiles ─────────────
-- A profile is created by the app's "complete profile" screen right after sign-up
-- (email, Google, Apple). An auth user without a profile hasn't finished sign-up.
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text unique not null check (username ~ '^[a-z0-9_]{3,20}$'),
  display_name text not null,
  avatar_url text,
  created_at timestamptz not null default now()
);
alter table public.profiles enable row level security;
drop policy if exists "profiles_read" on public.profiles;
create policy "profiles_read" on public.profiles for select to authenticated using (true);
drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own" on public.profiles for insert to authenticated with check (id = auth.uid());
drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own" on public.profiles for update to authenticated using (id = auth.uid());

-- Older versions created profiles from a trigger; the app does it now.
drop trigger if exists on_auth_user_created on auth.users;
drop function if exists public.handle_new_user();

create or replace function public.username_available(name text) returns boolean
language sql security definer stable set search_path = public as $$
  select not exists (select 1 from profiles where username = lower(name));
$$;
grant execute on function public.username_available(text) to anon, authenticated;

-- ───────────── Conversations ─────────────
create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  is_group boolean not null default false,
  name text,
  avatar_url text,
  created_by uuid references public.profiles(id) on delete set null,
  dm_key text unique,
  last_message_text text,
  last_message_type text,
  last_message_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.conversation_members (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member',
  joined_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  type text not null default 'text'
    check (type in ('text', 'image', 'video', 'voice', 'sticker', 'call', 'file')),
  content text,
  media_url text,
  meta jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists messages_conv_time on public.messages (conversation_id, created_at);

create table if not exists public.reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  emoji text not null,
  created_at timestamptz not null default now(),
  primary key (message_id, user_id)
);
create index if not exists reactions_conv on public.reactions (conversation_id);

create table if not exists public.saved_stickers (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  url text not null,
  created_at timestamptz not null default now(),
  unique (user_id, url)
);

-- ───────────── Friends ─────────────
create table if not exists public.friendships (
  requester uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  addressee uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  created_at timestamptz not null default now(),
  primary key (requester, addressee),
  check (requester <> addressee)
);

-- Membership check that bypasses RLS (avoids recursive policies)
create or replace function public.is_member(conv uuid) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (
    select 1 from conversation_members where conversation_id = conv and user_id = auth.uid()
  );
$$;

alter table public.conversations enable row level security;
alter table public.conversation_members enable row level security;
alter table public.messages enable row level security;
alter table public.reactions enable row level security;
alter table public.saved_stickers enable row level security;
alter table public.friendships enable row level security;

drop policy if exists "conv_read" on public.conversations;
create policy "conv_read" on public.conversations for select to authenticated using (public.is_member(id));
drop policy if exists "conv_update" on public.conversations;
create policy "conv_update" on public.conversations for update to authenticated using (public.is_member(id));

drop policy if exists "members_read" on public.conversation_members;
create policy "members_read" on public.conversation_members for select to authenticated
  using (public.is_member(conversation_id));
drop policy if exists "members_add" on public.conversation_members;
create policy "members_add" on public.conversation_members for insert to authenticated
  with check (
    public.is_member(conversation_id)
    and exists (select 1 from public.conversations c where c.id = conversation_id and c.is_group)
  );
drop policy if exists "members_leave" on public.conversation_members;
create policy "members_leave" on public.conversation_members for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "msg_read" on public.messages;
create policy "msg_read" on public.messages for select to authenticated using (public.is_member(conversation_id));
drop policy if exists "msg_send" on public.messages;
create policy "msg_send" on public.messages for insert to authenticated
  with check (sender_id = auth.uid() and public.is_member(conversation_id));
drop policy if exists "msg_update_own" on public.messages;
create policy "msg_update_own" on public.messages for update to authenticated using (sender_id = auth.uid());
drop policy if exists "msg_delete_own" on public.messages;
create policy "msg_delete_own" on public.messages for delete to authenticated using (sender_id = auth.uid());

drop policy if exists "reactions_read" on public.reactions;
create policy "reactions_read" on public.reactions for select to authenticated using (public.is_member(conversation_id));
drop policy if exists "reactions_write_own" on public.reactions;
create policy "reactions_write_own" on public.reactions for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and public.is_member(conversation_id));

drop policy if exists "stickers_own" on public.saved_stickers;
create policy "stickers_own" on public.saved_stickers for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "friends_read" on public.friendships;
create policy "friends_read" on public.friendships for select to authenticated
  using (auth.uid() in (requester, addressee));
drop policy if exists "friends_request" on public.friendships;
create policy "friends_request" on public.friendships for insert to authenticated
  with check (requester = auth.uid() and status = 'pending');
drop policy if exists "friends_accept" on public.friendships;
create policy "friends_accept" on public.friendships for update to authenticated
  using (addressee = auth.uid()) with check (status = 'accepted');
drop policy if exists "friends_remove" on public.friendships;
create policy "friends_remove" on public.friendships for delete to authenticated
  using (auth.uid() in (requester, addressee));

-- Open (or create) the one-to-one chat with another user
create or replace function public.get_or_create_dm(other uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  k text := least(auth.uid()::text, other::text) || ':' || greatest(auth.uid()::text, other::text);
  cid uuid;
begin
  select id into cid from conversations where dm_key = k;
  if cid is null then
    insert into conversations (is_group, dm_key, created_by) values (false, k, auth.uid()) returning id into cid;
    insert into conversation_members (conversation_id, user_id) values (cid, auth.uid());
    if other <> auth.uid() then
      insert into conversation_members (conversation_id, user_id) values (cid, other);
    end if;
  end if;
  return cid;
end $$;

create or replace function public.create_group(group_name text, member_ids uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare cid uuid;
begin
  insert into conversations (is_group, name, created_by) values (true, group_name, auth.uid()) returning id into cid;
  insert into conversation_members (conversation_id, user_id, role) values (cid, auth.uid(), 'admin');
  insert into conversation_members (conversation_id, user_id)
    select cid, m from unnest(member_ids) as m where m <> auth.uid()
    on conflict do nothing;
  return cid;
end $$;

-- Keep the chat list's "last message" up to date
create or replace function public.on_message_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update conversations set
    last_message_text = case when new.type in ('text', 'file') then left(new.content, 120) else null end,
    last_message_type = new.type,
    last_message_at = new.created_at
  where id = new.conversation_id;
  return new;
end $$;

drop trigger if exists messages_after_insert on public.messages;
create trigger messages_after_insert after insert on public.messages
  for each row execute function public.on_message_insert();


-- An edited message updates the chat list if it is the latest one
create or replace function public.on_message_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update conversations set last_message_text = left(new.content, 120)
  where id = new.conversation_id and new.type = 'text' and last_message_at = new.created_at;
  return new;
end $$;

drop trigger if exists messages_after_update on public.messages;
create trigger messages_after_update after update of content on public.messages
  for each row execute function public.on_message_update();

-- Files (documents, archives…) as a message type; their name doubles as the chat-list preview.
alter table public.messages drop constraint if exists messages_type_check;
alter table public.messages add constraint messages_type_check
  check (type in ('text', 'image', 'video', 'voice', 'sticker', 'call', 'file'));

-- ───────────── Group owner ─────────────
-- Whoever creates a group is its owner (role 'admin'): they can remove members,
-- delete anyone's message and delete the group. Name and photo stay editable by every member.
create or replace function public.is_admin(conv uuid) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (
    select 1 from conversation_members where conversation_id = conv and user_id = auth.uid() and role = 'admin'
  );
$$;

drop policy if exists "members_leave" on public.conversation_members;
create policy "members_leave" on public.conversation_members for delete to authenticated
  using (user_id = auth.uid() or public.is_admin(conversation_id));

drop policy if exists "msg_delete_own" on public.messages;
create policy "msg_delete_own" on public.messages for delete to authenticated
  using (sender_id = auth.uid() or public.is_admin(conversation_id));

drop policy if exists "conv_delete_owner" on public.conversations;
create policy "conv_delete_owner" on public.conversations for delete to authenticated
  using (is_group and public.is_admin(id));


-- Owners can make other members owners too, or take it back. The main owner
-- (whoever created the group, or was handed it) can't be demoted or removed by
-- them, and is the only one who can hand the group over.
create or replace function public.is_creator(conv uuid, member uuid) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from conversations where id = conv and created_by = member);
$$;

drop policy if exists "members_role" on public.conversation_members;
create policy "members_role" on public.conversation_members for update to authenticated
  using (public.is_admin(conversation_id) and not public.is_creator(conversation_id, user_id))
  with check (role in ('admin', 'member'));

drop policy if exists "members_leave" on public.conversation_members;
create policy "members_leave" on public.conversation_members for delete to authenticated
  using (
    user_id = auth.uid()
    or (public.is_admin(conversation_id) and not public.is_creator(conversation_id, user_id))
  );

-- The main owner hands the group to [new_owner], who becomes its only owner.
create or replace function public.transfer_group(conv uuid, new_owner uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_creator(conv, auth.uid()) then
    raise exception 'only the group''s owner can hand it over';
  end if;
  if not exists (select 1 from conversation_members where conversation_id = conv and user_id = new_owner) then
    raise exception 'not a member';
  end if;
  update conversation_members set role = case when user_id = new_owner then 'admin' else 'member' end
  where conversation_id = conv;
  update conversations set created_by = new_owner where id = conv;
end $$;

-- An owner who leaves: if nobody else owns the group, whoever has been in it
-- longest gets it; if they were the main owner, the longest-standing owner
-- becomes the main owner.
create or replace function public.on_member_leave() returns trigger
language plpgsql security definer set search_path = public as $$
declare heir uuid;
begin
  if old.role <> 'admin' or not exists (select 1 from conversations where id = old.conversation_id) then
    return old; -- not an owner, or the whole group is being deleted
  end if;
  if not exists (select 1 from conversation_members where conversation_id = old.conversation_id and role = 'admin') then
    update conversation_members set role = 'admin'
    where conversation_id = old.conversation_id
      and user_id = (
        select user_id from conversation_members where conversation_id = old.conversation_id order by joined_at limit 1
      );
  end if;
  if public.is_creator(old.conversation_id, old.user_id) then
    select user_id into heir from conversation_members
    where conversation_id = old.conversation_id and role = 'admin' order by joined_at limit 1;
    update conversations set created_by = heir where id = old.conversation_id;
  end if;
  return old;
end $$;

drop trigger if exists members_after_delete on public.conversation_members;
create trigger members_after_delete after delete on public.conversation_members
  for each row execute function public.on_member_leave();

-- Only the main owner deletes the whole group.
drop policy if exists "conv_delete_owner" on public.conversations;
create policy "conv_delete_owner" on public.conversations for delete to authenticated
  using (is_group and public.is_creator(id, auth.uid()));

-- ───────────── Push notifications ─────────────
-- One row per phone. The `push` Edge Function reads these with the service role.
create table if not exists public.push_tokens (
  token text primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  lang text not null default 'ar',
  updated_at timestamptz not null default now()
);
create index if not exists push_tokens_user on public.push_tokens (user_id);
alter table public.push_tokens enable row level security;
drop policy if exists "push_tokens_own" on public.push_tokens;
create policy "push_tokens_own" on public.push_tokens for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- A phone that switches accounts moves its token to the new one.
create or replace function public.register_push_token(t text, l text) returns void
language sql security definer set search_path = public as $$
  insert into push_tokens (token, user_id, lang) values (t, auth.uid(), l)
  on conflict (token) do update set user_id = auth.uid(), lang = excluded.lang, updated_at = now();
$$;
revoke execute on function public.register_push_token(text, text) from anon, public;
grant execute on function public.register_push_token(text, text) to authenticated;

-- Each phone's notification settings (the app's Settings page). `channel` is the
-- Android channel, which decides the sound; `people` gives some senders their own.
alter table public.push_tokens add column if not exists messages_on boolean not null default true;
alter table public.push_tokens add column if not exists calls_on boolean not null default true;
alter table public.push_tokens add column if not exists channel text check (length(channel) < 100);
alter table public.push_tokens add column if not exists people jsonb not null default '{}'
  check (pg_column_size(people) < 20000);
-- A browser's token (web/sw.js shows its pushes), not the phone app's.
alter table public.push_tokens add column if not exists web boolean not null default false;

-- ───────────── Deleting an account ─────────────
-- Everything of theirs goes with the profile (on delete cascade); groups they
-- made stay for the others.
create or replace function public.delete_my_account() returns void
language sql security definer set search_path = public as $$
  delete from auth.users where id = auth.uid();
$$;
revoke execute on function public.delete_my_account() from anon, public;
grant execute on function public.delete_my_account() to authenticated;

-- ───────────── Realtime ─────────────
do $$
declare t text;
begin
  foreach t in array array['messages', 'conversations', 'conversation_members', 'reactions', 'friendships'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ───────────── Storage (photos, videos, voice, stickers) ─────────────
insert into storage.buckets (id, name, public, file_size_limit)
values ('media', 'media', true, 52428800)
on conflict (id) do nothing;

drop policy if exists "media_upload_own_folder" on storage.objects;
create policy "media_upload_own_folder" on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "media_delete_own" on storage.objects;
create policy "media_delete_own" on storage.objects for delete to authenticated
  using (bucket_id = 'media' and owner = auth.uid());

-- ───────────── Reports and bans ─────────────
create table if not exists public.moderators (
  user_id uuid primary key references public.profiles(id) on delete cascade
);
alter table public.moderators enable row level security;
drop policy if exists "moderators_read_own" on public.moderators;
create policy "moderators_read_own" on public.moderators for select to authenticated using (user_id = auth.uid());
insert into public.moderators (user_id) select id from public.profiles where username = 'abdullah'
on conflict do nothing;

create or replace function public.is_moderator() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from moderators where user_id = auth.uid());
$$;

create table if not exists public.bans (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  until timestamptz, -- null: for good
  reason text,
  created_at timestamptz not null default now()
);
alter table public.bans enable row level security;
drop policy if exists "bans_read" on public.bans;
create policy "bans_read" on public.bans for select to authenticated
  using (user_id = auth.uid() or public.is_moderator());

create or replace function public.is_banned(member uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from bans where user_id = member and (until is null or until > now()));
$$;

-- The app shows a banned person a closed door; these are what really stop them.
drop policy if exists "banned_send" on public.messages;
create policy "banned_send" on public.messages as restrictive for insert to authenticated
  with check (not public.is_banned(auth.uid()));
drop policy if exists "banned_edit" on public.messages;
create policy "banned_edit" on public.messages as restrictive for update to authenticated
  using (not public.is_banned(auth.uid()));
drop policy if exists "banned_react" on public.reactions;
create policy "banned_react" on public.reactions as restrictive for insert to authenticated
  with check (not public.is_banned(auth.uid()));
drop policy if exists "banned_friend" on public.friendships;
create policy "banned_friend" on public.friendships as restrictive for insert to authenticated
  with check (not public.is_banned(auth.uid()));

-- Keeps its own copy of the message, so the case still reads after it is deleted.
create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  message_id uuid references public.messages(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reported_id uuid references public.profiles(id) on delete set null,
  message_type text not null,
  message_content text,
  message_media_url text,
  message_at timestamptz not null,
  note text,
  status text not null default 'open' check (status in ('open', 'resolved')),
  action text check (action in ('none', 'delete', 'temp_ban', 'ban')),
  ban_until timestamptz,
  reason text,
  notice_seen boolean not null default false,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  unique (message_id, reporter_id)
);
alter table public.reports enable row level security;
-- Written only through the functions below. The reported person never reads it,
-- so they can't learn who reported them.
drop policy if exists "reports_read" on public.reports;
create policy "reports_read" on public.reports for select to authenticated using (public.is_moderator());

create or replace function public.report_message(msg uuid, note text) returns uuid
language plpgsql security definer set search_path = public as $$
declare m messages; rep uuid;
begin
  select * into m from messages where id = msg;
  if not found or not public.is_member(m.conversation_id) then raise exception 'not allowed'; end if;
  if m.sender_id = auth.uid() then raise exception 'not allowed'; end if;
  insert into reports (message_id, conversation_id, reporter_id, reported_id, message_type, message_content,
                       message_media_url, message_at, note)
  values (m.id, m.conversation_id, auth.uid(), m.sender_id, m.type, m.content, m.media_url, m.created_at,
          nullif(left(trim(report_message.note), 1000), ''))
  on conflict (message_id, reporter_id) do update set note = coalesce(excluded.note, reports.note)
  returning id into rep;
  return rep;
end $$;

-- A moderator sees the messages around a reported one, and no other chats:
-- this goes through a function so no table policy opens conversations up.
create or replace function public.report_context(rep uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r reports; result jsonb;
begin
  if not public.is_moderator() then raise exception 'not allowed'; end if;
  select * into r from reports where id = rep;
  if not found then raise exception 'not found'; end if;
  select jsonb_build_object('name', c.name, 'is_group', c.is_group, 'messages', coalesce((
    select jsonb_agg(jsonb_build_object('id', x.id, 'sender', p.display_name, 'type', x.type,
             'content', x.content, 'media_url', x.media_url, 'created_at', x.created_at) order by x.created_at)
    from (
      (select * from messages where conversation_id = r.conversation_id and created_at <= r.message_at
        order by created_at desc limit 26)
      union all
      (select * from messages where conversation_id = r.conversation_id and created_at > r.message_at
        order by created_at limit 25)
    ) x left join profiles p on p.id = x.sender_id
  ), '[]'::jsonb))
  into result from conversations c where c.id = r.conversation_id;
  return coalesce(result, jsonb_build_object('messages', '[]'::jsonb));
end $$;

create or replace function public.resolve_report(rep uuid, act text, minutes int, why text) returns void
language plpgsql security definer set search_path = public as $$
declare r reports; ends timestamptz; said text := nullif(left(trim(why), 1000), '');
begin
  if not public.is_moderator() then raise exception 'not allowed'; end if;
  select * into r from reports where id = rep and status = 'open' for update;
  if not found then raise exception 'already handled'; end if;
  if act in ('temp_ban', 'ban') then
    if r.reported_id is null or exists (select 1 from moderators where user_id = r.reported_id) then
      raise exception 'cannot ban this account';
    end if;
    if act = 'temp_ban' then
      if coalesce(minutes, 0) <= 0 then raise exception 'how long?'; end if;
      ends := now() + make_interval(mins => minutes);
    end if;
    insert into bans (user_id, until, reason) values (r.reported_id, ends, said)
    on conflict (user_id) do update set until = excluded.until, reason = excluded.reason, created_at = now();
  elsif act = 'delete' then
    delete from messages where id = r.message_id;
  elsif act <> 'none' then
    raise exception 'unknown action';
  end if;
  update reports set status = 'resolved', action = act, ban_until = ends, reason = said, resolved_at = now()
  where id = rep;
  -- Anyone else's reports of a deleted message are settled with it.
  if act = 'delete' then
    update reports set status = 'resolved', action = act, reason = said, notice_seen = true, resolved_at = now()
    where message_id is null and status = 'open' and conversation_id = r.conversation_id
      and message_at = r.message_at and reported_id = r.reported_id;
  end if;
end $$;

create or replace function public.lift_ban(member uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_moderator() then raise exception 'not allowed'; end if;
  delete from bans where user_id = member;
end $$;

-- Once, the next time they open the app: which message of theirs was removed and why.
create or replace function public.take_moderation_notice() returns jsonb
language plpgsql security definer set search_path = public as $$
declare r reports;
begin
  select * into r from reports
  where reported_id = auth.uid() and action = 'delete' and not notice_seen
  order by resolved_at limit 1 for update;
  if not found then return null; end if;
  update reports set notice_seen = true where id = r.id;
  return jsonb_build_object('type', r.message_type, 'content', r.message_content, 'reason', r.reason);
end $$;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'bans'
  ) then
    alter publication supabase_realtime add table public.bans;
  end if;
end $$;

-- ───────────── Statuses ─────────────
-- Everyone's status is a hidden chat of their own, so it can send whatever a chat
-- can. Nobody else is a member: viewers only read it through status_feed().
alter table public.conversations add column if not exists is_status boolean not null default false;
create unique index if not exists conversations_one_status on public.conversations (created_by) where is_status;

-- Friends and anyone sharing a group, both ways.
create or replace function public.can_see_status(owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select owner = auth.uid()
    or exists (
      select 1 from friendships
      where status = 'accepted'
        and ((requester = auth.uid() and addressee = owner) or (requester = owner and addressee = auth.uid()))
    )
    or exists (
      select 1 from conversation_members a
      join conversation_members b on b.conversation_id = a.conversation_id
      join conversations c on c.id = a.conversation_id
      where c.is_group and a.user_id = auth.uid() and b.user_id = owner
    );
$$;

-- Opens my status chat, clearing out what has already expired.
create or replace function public.my_status() returns uuid
language plpgsql security definer set search_path = public as $$
declare cid uuid;
begin
  select id into cid from conversations where is_status and created_by = auth.uid();
  if cid is null then
    insert into conversations (is_group, is_status, created_by) values (false, true, auth.uid()) returning id into cid;
    insert into conversation_members (conversation_id, user_id) values (cid, auth.uid());
  else
    delete from messages where conversation_id = cid and created_at <= now() - interval '24 hours';
  end if;
  return cid;
end $$;

create or replace function public.status_feed() returns setof public.messages
language sql stable security definer set search_path = public as $$
  select m.* from messages m
  join conversations c on c.id = m.conversation_id
  where c.is_status
    and c.created_by <> auth.uid()
    and m.sender_id = c.created_by
    and m.created_at > now() - interval '24 hours'
    and public.can_see_status(c.created_by)
    and not public.is_banned(c.created_by)
  order by m.created_at;
$$;

-- Someone who can see a status can report it, like a message in their own chat.
create or replace function public.report_message(msg uuid, note text) returns uuid
language plpgsql security definer set search_path = public as $$
declare m messages; rep uuid;
begin
  select * into m from messages where id = msg;
  if not found then raise exception 'not allowed'; end if;
  if not public.is_member(m.conversation_id) and not exists (
    select 1 from conversations c
    where c.id = m.conversation_id and c.is_status
      and m.created_at > now() - interval '24 hours'
      and public.can_see_status(c.created_by)
  ) then raise exception 'not allowed'; end if;
  if m.sender_id = auth.uid() then raise exception 'not allowed'; end if;
  insert into reports (message_id, conversation_id, reporter_id, reported_id, message_type, message_content,
                       message_media_url, message_at, note)
  values (m.id, m.conversation_id, auth.uid(), m.sender_id, m.type, m.content, m.media_url, m.created_at,
          nullif(left(trim(report_message.note), 1000), ''))
  on conflict (message_id, reporter_id) do update set note = coalesce(excluded.note, reports.note)
  returning id into rep;
  return rep;
end $$;

revoke execute on function public.can_see_status(uuid) from anon, public;
revoke execute on function public.my_status() from anon, public;
revoke execute on function public.status_feed() from anon, public;
grant execute on function public.can_see_status(uuid) to authenticated;
grant execute on function public.my_status() to authenticated;
grant execute on function public.status_feed() to authenticated;

-- ───────────── Photo and video reviews (removed in 1.4.3) ─────────────
drop table if exists public.reviews;
drop function if exists public.sweep_reviews();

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
  away boolean not null default false,
  seen_at timestamptz not null default now()
);
alter table public.presence enable row level security;

-- The app says "here" every minute while open, "away" after 5 minutes without a
-- touch or key, and "gone" after 10 or when it closes; last seen is then when the
-- person last did something.
create or replace function public.touch(here boolean, away boolean default false, idle_since timestamptz default null)
returns void
language sql security definer set search_path = public as $$
  insert into presence (user_id, online, away, seen_at)
  values (auth.uid(), here, here and away, least(coalesce(idle_since, now()), now()))
  on conflict (user_id) do update set online = excluded.online, away = excluded.away, seen_at = excluded.seen_at;
$$;

-- Online counts only with a recent "here", in case the app closed without saying so.
create or replace function public.presence_of(ids uuid[])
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

do $$
declare f text;
begin
  foreach f in array array[
    'mark_delivered()', 'mark_read(uuid)', 'blocked_between(uuid, uuid)', 'dm_blocked(uuid)',
    'dm_block(uuid)', 'touch(boolean, boolean, timestamptz)', 'presence_of(uuid[])'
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

-- ───────────── What people are playing ─────────────
-- Off until someone turns it on. Friends and group mates (not blocked) see it.
alter table public.profiles add column if not exists share_games boolean not null default false;

-- Read and written only through the functions below. A game found by the phone
-- or the computer (auto) is kept fresh every minute or so and counts for three;
-- one typed in by hand lasts six hours.
create table if not exists public.activities (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  game text not null check (length(game) between 1 and 80),
  device text not null check (device in ('phone', 'pc', 'console')),
  auto boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.activities enable row level security;

-- The phone's background watcher has no sign-in of its own: it gets a key,
-- kept here only as a hash, that can do nothing but say what is being played.
create table if not exists public.activity_keys (
  key_hash text primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.activity_keys enable row level security;

create or replace function public.set_activity(game text, device text, auto boolean default false) returns void
language plpgsql security definer set search_path = public as $$
begin
  if game is null or trim(game) = '' then
    -- A watcher that sees no game only clears what a watcher put there.
    delete from activities a where a.user_id = auth.uid() and (a.auto or not set_activity.auto);
    return;
  end if;
  if not coalesce((select share_games from profiles where id = auth.uid()), false) then return; end if;
  -- A game typed by hand isn't replaced by a watcher's guess while it lasts.
  if set_activity.auto and exists (
    select 1 from activities a
    where a.user_id = auth.uid() and not a.auto and a.updated_at > now() - interval '6 hours'
  ) then return; end if;
  insert into activities (user_id, game, device, auto, updated_at)
  values (auth.uid(), left(trim(game), 80), device, set_activity.auto, now())
  on conflict (user_id) do update set game = excluded.game, device = excluded.device,
    auto = excluded.auto, updated_at = now();
end $$;

-- A new key for this phone's watcher; older ones of mine past five are dropped.
create or replace function public.make_activity_key() returns text
language plpgsql security definer set search_path = public, extensions as $$
declare k text := encode(gen_random_bytes(24), 'hex');
begin
  insert into activity_keys (key_hash, user_id) values (encode(digest(k, 'sha256'), 'hex'), auth.uid());
  delete from activity_keys where user_id = auth.uid() and key_hash not in (
    select key_hash from activity_keys where user_id = auth.uid() order by created_at desc limit 5
  );
  return k;
end $$;

create or replace function public.forget_activity_keys() returns void
language sql security definer set search_path = public as $$
  delete from activity_keys where user_id = auth.uid();
$$;

-- What the phone's watcher calls, signed in only by its key.
create or replace function public.set_activity_by_key(k text, game text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare uid uuid;
begin
  select user_id into uid from activity_keys where key_hash = encode(digest(k, 'sha256'), 'hex');
  if uid is null then return; end if;
  if game is null or trim(game) = '' then
    delete from activities a where a.user_id = uid and a.auto;
    return;
  end if;
  if not coalesce((select share_games from profiles where id = uid), false) then return; end if;
  if exists (
    select 1 from activities a where a.user_id = uid and not a.auto and a.updated_at > now() - interval '6 hours'
  ) then return; end if;
  insert into activities (user_id, game, device, auto, updated_at)
  values (uid, left(trim(game), 80), 'phone', true, now())
  on conflict (user_id) do update set game = excluded.game, device = 'phone', auto = true, updated_at = now();
end $$;

-- Turning it off wipes what was showing, right away.
create or replace function public.set_share_games(share boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  update profiles set share_games = share where id = auth.uid();
  if not share then
    delete from activities where user_id = auth.uid();
    delete from activity_keys where user_id = auth.uid();
  end if;
end $$;

-- What these people are playing, for those allowed to see it.
create or replace function public.activity_of(ids uuid[])
returns table (user_id uuid, game text, device text)
language sql security definer stable set search_path = public as $$
  select a.user_id, a.game, a.device
  from activities a
  join profiles p on p.id = a.user_id
  where a.user_id = any(ids)
    and p.share_games
    and a.updated_at > now() - case when a.auto then interval '3 minutes' else interval '6 hours' end
    and (a.user_id = auth.uid() or public.can_see_status(a.user_id));
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'set_activity(text, text, boolean)', 'make_activity_key()', 'forget_activity_keys()',
    'set_share_games(boolean)', 'activity_of(uuid[])'
  ] loop
    execute format('revoke execute on function public.%s from anon, public', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
-- The watcher has only its key, so this one is open to anon too.
revoke execute on function public.set_activity_by_key(text, text) from public;
grant execute on function public.set_activity_by_key(text, text) to anon, authenticated;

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
