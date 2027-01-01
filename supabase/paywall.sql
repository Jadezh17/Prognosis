-- Prognosis paywall setup. Safe to run more than once.
-- Run AFTER setup.sql: Supabase > SQL Editor > paste this file > Run.
-- Then run content-seed.sql (made by tools/make-seed.mjs) to load the questions.
--
-- What this does
--   * content      every question set, essay theme, Casper scenario, MMI station and PDF name.
--                  A signed-in user only gets rows that are free OR that their subscription covers.
--   * answer_keys  correct answers and explanations. Nobody can read this table directly;
--                  answers come back one at a time from check_answer() after the student answers.
--   * attempts     which questions each user has answered (so their keys can be shown again later).
--   * subscriptions written only by the Stripe webhook (service key) or by you in the SQL editor.
--   * storage      a private "resources" bucket for the PDFs; downloads need a short-lived signed link.

-- 1. Subscriptions ----------------------------------------------------------------------------
create table if not exists public.subscriptions (
  user_id            uuid primary key references auth.users(id) on delete cascade,
  status             text not null default 'inactive',   -- active | trialing | past_due | canceled | comp | inactive
  plan               text,                               -- monthly | yearly | comp
  current_period_end timestamptz,
  stripe_customer_id text unique,
  stripe_subscription_id text unique,
  updated_at         timestamptz not null default now()
);
alter table public.subscriptions enable row level security;
drop policy if exists "read own subscription" on public.subscriptions;
create policy "read own subscription" on public.subscriptions
  for select to authenticated using ((select auth.uid()) = user_id);
revoke all on public.subscriptions from anon, authenticated;
grant select on public.subscriptions to authenticated;   -- read only; no insert/update from the website

-- True when the signed-in user has paid access (or is the super user).
-- past_due keeps access until the period ends, so a failed card retry doesn't lock anyone out early.
create or replace function public.has_access()
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.is_admin() or exists (
    select 1 from public.subscriptions s
    where s.user_id = auth.uid()
      and s.status in ('active','trialing','past_due','comp')
      and (s.current_period_end is null or s.current_period_end > now())
  )
$$;
revoke all on function public.has_access() from public, anon;
grant execute on function public.has_access() to authenticated;

-- 2. Content ----------------------------------------------------------------------------------
create table if not exists public.content (
  id    text primary key,
  kind  text not null check (kind in ('s1','s3','s2theme','s2bank','casper','casper_set','mmi','pdf')),
  sort  int  not null default 0,
  free  boolean not null default false,
  body  jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create index if not exists content_kind_sort on public.content (kind, sort);
alter table public.content enable row level security;
drop policy if exists "free or subscribed" on public.content;
create policy "free or subscribed" on public.content
  for select to authenticated using (free or (select public.has_access()));
revoke all on public.content from anon, authenticated;
grant select on public.content to authenticated;

-- 3. Answer keys (never readable directly) -----------------------------------------------------
create table if not exists public.answer_keys (
  qid     text primary key,
  unit_id text not null references public.content(id) on delete cascade,
  key     text not null check (key in ('A','B','C','D')),
  exp     text not null default ''
);
create index if not exists answer_keys_unit on public.answer_keys (unit_id);
alter table public.answer_keys enable row level security;   -- no policies = no direct access
revoke all on public.answer_keys from anon, authenticated;

create table if not exists public.attempts (
  user_id uuid not null references auth.users(id) on delete cascade,
  qid     text not null references public.answer_keys(qid) on delete cascade,
  choice  text not null,
  correct boolean not null,
  answered_at timestamptz not null default now(),
  primary key (user_id, qid)
);
alter table public.attempts enable row level security;
drop policy if exists "read own attempts" on public.attempts;
create policy "read own attempts" on public.attempts
  for select to authenticated using ((select auth.uid()) = user_id);
revoke all on public.attempts from anon, authenticated;
grant select on public.attempts to authenticated;

-- Grade one answer. Only works for questions the user is allowed to see.
create or replace function public.check_answer(p_qid text, p_choice text)
returns json language plpgsql volatile security definer set search_path = ''
as $$
declare k record; ok boolean;
begin
  if auth.uid() is null then raise exception 'sign in first' using errcode = '42501'; end if;
  if p_choice is null or p_choice not in ('A','B','C','D') then raise exception 'bad choice' using errcode = '22023'; end if;
  select a.key, a.exp, c.free into k
    from public.answer_keys a join public.content c on c.id = a.unit_id
   where a.qid = p_qid;
  if not found then raise exception 'unknown question' using errcode = 'P0002'; end if;
  if not (k.free or public.has_access()) then raise exception 'subscription required' using errcode = '42501'; end if;
  -- One check at a time per account, so parallel requests can't slip past the limit below.
  perform pg_advisory_xact_lock(hashtextextended('check_answer:' || auth.uid()::text, 0));
  -- Rate limit, so one account can't pull every answer key in a script. Each different question answered
  -- counts once (re-answering the same question doesn't add up). Generous for real study:
  -- 60 new questions a minute, 400 a day (a full GAMSAT sitting is about 185).
  if not exists (select 1 from public.attempts t where t.user_id = auth.uid() and t.qid = p_qid) then
    if (select count(*) from public.attempts t where t.user_id = auth.uid() and t.answered_at > now() - interval '1 minute') >= 60
       or (select count(*) from public.attempts t where t.user_id = auth.uid() and t.answered_at > now() - interval '1 day') >= 400 then
      raise exception 'too many answers, slow down' using errcode = '54000';
    end if;
  end if;
  ok := (p_choice = k.key);
  insert into public.attempts (user_id, qid, choice, correct) values (auth.uid(), p_qid, p_choice, ok)
    on conflict (user_id, qid) do update set choice = excluded.choice, correct = excluded.correct, answered_at = now();
  return json_build_object('ok', ok, 'key', k.key, 'exp', k.exp);
end $$;
revoke all on function public.check_answer(text, text) from public, anon;
grant execute on function public.check_answer(text, text) to authenticated;

-- Keys for questions this user has already answered (and can still see), for review screens.
create or replace function public.my_answer_keys()
returns table (qid text, key text, exp text)
language sql stable security definer set search_path = ''
as $$
  select a.qid, a.key, a.exp
    from public.attempts t
    join public.answer_keys a on a.qid = t.qid
    join public.content c on c.id = a.unit_id
   where t.user_id = auth.uid() and (c.free or public.has_access())
$$;
revoke all on function public.my_answer_keys() from public, anon;
grant execute on function public.my_answer_keys() to authenticated;

-- What the signed-in user has, plus totals so the site can say "3 of 68 sets in the free sample".
create or replace function public.my_access()
returns json language sql stable security definer set search_path = ''
as $$
  select json_build_object(
    'access', public.has_access(),
    'status', (select s.status from public.subscriptions s where s.user_id = auth.uid()),
    'until',  (select s.current_period_end from public.subscriptions s where s.user_id = auth.uid()),
    'totals', (select coalesce(json_object_agg(kind, n), '{}'::json)
                 from (select kind, count(*) n from public.content group by kind) x)
  )
$$;
revoke all on function public.my_access() from public, anon;
grant execute on function public.my_access() to authenticated;

-- 4. Private storage for the PDFs ----------------------------------------------------------------
-- Upload the files in Supabase > Storage > resources. A user can only create a signed link for a
-- file whose name is a 'pdf' row in content that they can see (free, or covered by their subscription).
insert into storage.buckets (id, name, public) values ('resources', 'resources', false)
  on conflict (id) do update set public = false;
drop policy if exists "resources: free or subscribed" on storage.objects;
create policy "resources: free or subscribed" on storage.objects
  for select to authenticated
  using (bucket_id = 'resources'
         and exists (select 1 from public.content c where c.kind = 'pdf' and c.id = storage.objects.name));

-- 5. Existing users keep their review screens --------------------------------------------------
-- Copies answers already saved in progress into attempts. Run again after loading content-seed.sql
-- (it skips questions that aren't in answer_keys yet).
insert into public.attempts (user_id, qid, choice, correct, answered_at)
select p.user_id, e.key, e.value ->> 'c', (e.value ->> 'c') = k.key, p.updated_at
  from public.progress p
  cross join lateral jsonb_each(case when jsonb_typeof(p.data -> 'a') = 'object' then p.data -> 'a' else '{}'::jsonb end) e
  join public.answer_keys k on k.qid = e.key
 where (e.value ->> 'c') in ('A','B','C','D')
on conflict (user_id, qid) do nothing;

-- 6. Cap the size of each user's saved progress (stops one account filling the database) ---------
-- 1 MB is far more than real progress needs. NOT VALID means existing rows aren't re-checked.
alter table public.progress drop constraint if exists progress_size_cap;
alter table public.progress add constraint progress_size_cap check (pg_column_size(data) < 1000000) not valid;

-- 7. Giving someone free access (a tester, a friend, yourself on a second account) -------------
-- insert into public.subscriptions (user_id, status, plan, current_period_end)
-- select id, 'comp', 'comp', now() + interval '1 year' from auth.users where email = 'friend@example.com'
-- on conflict (user_id) do update set status = 'comp', plan = 'comp', current_period_end = excluded.current_period_end;
