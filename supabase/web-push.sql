-- Pushes to browsers (web/sw.js): their tokens are marked, as Firebase needs them
-- sent differently from the phone app's. Safe to run again.
alter table public.push_tokens add column if not exists web boolean not null default false;
