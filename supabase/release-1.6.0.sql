-- What 1.6.0 adds to the database (also at the end of schema.sql).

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
