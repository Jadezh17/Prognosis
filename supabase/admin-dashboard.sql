-- Prognosis live admin dashboard. Safe to run more than once.
-- Run AFTER setup.sql and paywall.sql: Supabase > SQL Editor > paste this file > Run.
--
-- Two read-only functions for the Super user dashboard. Both refuse anyone who is not an admin
-- (app_metadata.role = 'admin') and never return passwords or password hashes.
--   admin_dashboard(p_days)  totals, daily series, section accuracy, most-missed questions, every account
--   admin_user(p_user)       one account in detail: subscription, accuracy by section and topic, recent answers

create index if not exists attempts_answered_at on public.attempts (answered_at);

create or replace function public.admin_dashboard(p_days int default 30)
returns json language plpgsql stable security definer set search_path = ''
as $$
declare d int := greatest(1, least(coalesce(p_days, 30), 365)); since date; result json;
begin
  if not public.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  since := (now() at time zone 'Australia/Sydney')::date - (d - 1);

  with
  prog as (
    select p.user_id, p.updated_at,
           (select count(*)::int from jsonb_each(case when jsonb_typeof(p.data -> 'a') = 'object' then p.data -> 'a' else '{}'::jsonb end)) as p_answered,
           (select count(*)::int from jsonb_each(case when jsonb_typeof(p.data -> 'a') = 'object' then p.data -> 'a' else '{}'::jsonb end) e
             where e.value ->> 'ok' = 'true') as p_correct,
           (select count(*)::int from jsonb_object_keys(case when jsonb_typeof(p.data -> 'cas') = 'object' then p.data -> 'cas' else '{}'::jsonb end)) as casper,
           (select count(*)::int from jsonb_object_keys(case when jsonb_typeof(p.data -> 'lessons') = 'object' then p.data -> 'lessons' else '{}'::jsonb end)) as lessons
      from public.progress p
  ),
  att as (
    select t.user_id, count(*)::int as n, count(*) filter (where t.correct)::int as ok, max(t.answered_at) as last_answer
      from public.attempts t group by t.user_id
  ),
  users as (
    select u.id, u.email::text as email, (u.raw_user_meta_data ->> 'name')::text as name,
           u.created_at as joined, u.last_sign_in_at as last_sign_in,
           (u.email_confirmed_at is not null) as confirmed,
           coalesce((u.raw_app_meta_data ->> 'role') = 'admin', false) as admin,
           greatest(coalesce(a.n, 0), coalesce(pr.p_answered, 0)) as answered,
           case when coalesce(a.n, 0) >= coalesce(pr.p_answered, 0) then coalesce(a.ok, 0) else coalesce(pr.p_correct, 0) end as correct,
           coalesce(pr.casper, 0) as casper, coalesce(pr.lessons, 0) as lessons,
           greatest(a.last_answer, pr.updated_at, u.last_sign_in_at) as last_active,
           s.status, s.plan, s.current_period_end,
           (s.status in ('active','trialing','past_due','comp') and (s.current_period_end is null or s.current_period_end > now())) as paid
      from auth.users u
      left join att a on a.user_id = u.id
      left join prog pr on pr.user_id = u.id
      left join public.subscriptions s on s.user_id = u.id
  ),
  days as (
    select g::date as day from generate_series(since, (now() at time zone 'Australia/Sydney')::date, interval '1 day') g
  ),
  daily as (
    select dd.day,
           (select count(*) from auth.users u where (u.created_at at time zone 'Australia/Sydney')::date = dd.day)::int as signups,
           (select count(distinct x.uid) from (
               select t.user_id as uid from public.attempts t where (t.answered_at at time zone 'Australia/Sydney')::date = dd.day
               union all
               select p.user_id from public.progress p where (p.updated_at at time zone 'Australia/Sydney')::date = dd.day
               union all
               select u.id from auth.users u where (u.last_sign_in_at at time zone 'Australia/Sydney')::date = dd.day
             ) x)::int as active,
           (select count(*) from public.attempts t where (t.answered_at at time zone 'Australia/Sydney')::date = dd.day)::int as answers
      from days dd
  ),
  sections as (
    select c.kind, count(*)::int as n, count(*) filter (where t.correct)::int as ok, count(distinct t.user_id)::int as users
      from public.attempts t
      join public.answer_keys k on k.qid = t.qid
      join public.content c on c.id = k.unit_id
     group by c.kind
  ),
  missed as (
    select t.qid, c.kind, coalesce(c.body ->> 'title', c.id) as title,
           count(*)::int as n, count(*) filter (where not t.correct)::int as wrong
      from public.attempts t
      join public.answer_keys k on k.qid = t.qid
      join public.content c on c.id = k.unit_id
     group by t.qid, c.kind, c.body ->> 'title', c.id
    having count(*) >= 3
     order by (count(*) filter (where not t.correct))::float / count(*) desc, count(*) desc
     limit 10
  )
  select json_build_object(
    'now', now(),
    'days', d,
    'totals', (select json_build_object(
        'users', count(*),
        'confirmed', count(*) filter (where confirmed),
        'new7', count(*) filter (where joined > now() - interval '7 days'),
        'newPrev7', count(*) filter (where joined <= now() - interval '7 days' and joined > now() - interval '14 days'),
        'active1', count(*) filter (where last_active > now() - interval '24 hours'),
        'active7', count(*) filter (where last_active > now() - interval '7 days'),
        'active30', count(*) filter (where last_active > now() - interval '30 days'),
        'paid', count(*) filter (where paid and coalesce(status, '') <> 'comp'),
        'comp', count(*) filter (where paid and status = 'comp'),
        'answered', coalesce(sum(answered), 0),
        'correct', coalesce(sum(correct), 0)) from users),
    'answersToday', (select count(*) from public.attempts t
                      where (t.answered_at at time zone 'Australia/Sydney')::date = (now() at time zone 'Australia/Sydney')::date),
    'daily', (select coalesce(json_agg(daily order by day), '[]'::json) from daily),
    'sections', (select coalesce(json_agg(sections order by kind), '[]'::json) from sections),
    'missed', (select coalesce(json_agg(missed order by missed.wrong::float / missed.n desc, missed.n desc), '[]'::json) from missed),
    'users', (select coalesce(json_agg(users order by last_active desc nulls last, joined desc), '[]'::json) from users)
  ) into result;
  return result;
end $$;
revoke all on function public.admin_dashboard(int) from public, anon;
grant execute on function public.admin_dashboard(int) to authenticated;

create or replace function public.admin_user(p_user uuid)
returns json language plpgsql stable security definer set search_path = ''
as $$
declare result json;
begin
  if not public.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  select json_build_object(
    'sections', (select coalesce(json_agg(x order by x.kind), '[]'::json) from (
        select c.kind, count(*)::int as n, count(*) filter (where t.correct)::int as ok
          from public.attempts t join public.answer_keys k on k.qid = t.qid join public.content c on c.id = k.unit_id
         where t.user_id = p_user group by c.kind) x),
    'topics', (select coalesce(json_agg(x), '[]'::json) from (
        select c.kind, coalesce(c.body ->> 'cat', c.body ->> 'subject', '') as topic,
               count(*)::int as n, count(*) filter (where t.correct)::int as ok
          from public.attempts t join public.answer_keys k on k.qid = t.qid join public.content c on c.id = k.unit_id
         where t.user_id = p_user
         group by c.kind, coalesce(c.body ->> 'cat', c.body ->> 'subject', '')
        having count(*) >= 2
         order by count(*) filter (where t.correct)::float / count(*), count(*) desc
         limit 8) x),
    'recent', (select coalesce(json_agg(x), '[]'::json) from (
        select t.qid, c.kind, coalesce(c.body ->> 'title', c.id) as title, t.choice, t.correct, t.answered_at
          from public.attempts t join public.answer_keys k on k.qid = t.qid join public.content c on c.id = k.unit_id
         where t.user_id = p_user order by t.answered_at desc limit 15) x),
    'activity', (select coalesce(json_agg(x order by x.day), '[]'::json) from (
        select (t.answered_at at time zone 'Australia/Sydney')::date as day, count(*)::int as n
          from public.attempts t where t.user_id = p_user and t.answered_at > now() - interval '30 days'
         group by 1) x)
  ) into result;
  return result;
end $$;
revoke all on function public.admin_user(uuid) from public, anon;
grant execute on function public.admin_user(uuid) to authenticated;
