-- Prognosis: progress storage for Supabase Auth users.
-- Run once in Supabase > SQL Editor.
-- Each signed-in user can read and write only their own row (row level security).

create table if not exists public.progress (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

alter table public.progress enable row level security;

drop policy if exists "read own progress"   on public.progress;
drop policy if exists "insert own progress" on public.progress;
drop policy if exists "update own progress" on public.progress;

create policy "read own progress" on public.progress
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "insert own progress" on public.progress
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "update own progress" on public.progress
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

revoke all on public.progress from anon;
grant select, insert, update on public.progress to authenticated;

-- After you have imported your old progress (Account > Move progress from an old username account),
-- remove the old username sign-in so its passwords are no longer stored. Check the names in
-- Database > Functions / Tables first, then for example:
--   drop function if exists public.mq_signup(text, text, text);
--   drop function if exists public.mq_signup(text, text);
--   drop function if exists public.mq_login(text, text);
--   drop function if exists public.mq_save(text, text, jsonb);
--   drop table if exists public.mq_accounts;
