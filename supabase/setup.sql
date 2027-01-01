-- Prognosis database setup. Safe to run more than once.
-- Supabase > SQL Editor > paste this file > Run.
--
-- Passwords: sign-in uses Supabase Auth. Passwords travel only over HTTPS and are stored by
-- Supabase as salted bcrypt hashes in auth.users; this app never stores or sees them again.
-- The browser keeps only a refresh token (and only when "keep me signed in" is ticked).

-- 1. Progress, one row per user. Each user can read and write only their own row.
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

-- 2. Super user. The role is read from app_metadata in the signed-in user's token.
-- Only the database owner (this SQL editor or the service key) can change app_metadata,
-- so nobody can make themselves a super user from the website.
create or replace function public.is_admin()
returns boolean language sql stable set search_path = ''
as $$ select coalesce((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin', false) $$;

drop policy if exists "super user reads all progress" on public.progress;
create policy "super user reads all progress" on public.progress
  for select to authenticated using ((select public.is_admin()));

-- Read-only overview for the Super user page. Never returns passwords or password hashes.
create or replace function public.admin_overview()
returns table (user_id uuid, email text, name text, joined timestamptz, last_sign_in timestamptz,
               answered int, correct int, updated_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
#variable_conflict use_column
begin
  if not public.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return query
    select u.id, u.email::text, (u.raw_user_meta_data ->> 'name')::text, u.created_at, u.last_sign_in_at,
           (select count(*)::int from jsonb_each(case when jsonb_typeof(p.data -> 'a') = 'object' then p.data -> 'a' else '{}'::jsonb end)),
           (select count(*)::int from jsonb_each(case when jsonb_typeof(p.data -> 'a') = 'object' then p.data -> 'a' else '{}'::jsonb end) e
             where e.value ->> 'ok' = 'true'),
           p.updated_at
    from auth.users u
    left join public.progress p on p.user_id = u.id
    order by p.updated_at desc nulls last, u.created_at desc;
end $$;

revoke all on function public.admin_overview() from public, anon;
grant execute on function public.admin_overview() to authenticated;
revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- 3. Make your account the super user. Sign up on the site first (with your own password),
-- put your email below, remove the two leading dashes and run just that line.
-- Then sign out of the site and back in so your token picks up the role.
-- update auth.users set raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb) || '{"role":"admin"}' where email = 'you@example.com';
--
-- To take the role away again:
-- update auth.users set raw_app_meta_data = raw_app_meta_data - 'role' where email = 'you@example.com';
