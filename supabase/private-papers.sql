-- Private papers: content whose id starts with 'pv-' is visible to the super user only.
-- Run after paywall.sql and payments.sql, and again if you re-run either of them
-- (they replace check_answer, my_access and my_answer_keys). Safe to run more than once.
--
-- Use the 'pv-' prefix for anything subscribers must never receive, such as third-party
-- test papers kept for your own study. Holds rules only, no questions or answers.

-- 1. The rows themselves. Restrictive = must pass as well as the normal "free or subscribed" rule.
drop policy if exists "private papers: super user only" on public.content;
create policy "private papers: super user only" on public.content
  as restrictive for select to authenticated
  using (id not like 'pv-%' or (select public.is_admin()));

-- 2. Marking. Same function as before, plus one line that hides pv- questions from everyone else.
create or replace function public.check_answer(p_qid text, p_choice text)
returns json language plpgsql volatile security definer set search_path = ''
as $$
declare k record; ok boolean;
begin
  if auth.uid() is null then raise exception 'sign in first' using errcode = '42501'; end if;
  if p_choice is null or p_choice not in ('A','B','C','D') then raise exception 'bad choice' using errcode = '22023'; end if;
  if p_qid like 'pv-%' and not public.is_admin() then raise exception 'unknown question' using errcode = 'P0002'; end if;
  select a.key, a.exp, c.free into k
    from public.answer_keys a join public.content c on c.id = a.unit_id
   where a.qid = p_qid;
  if not found then raise exception 'unknown question' using errcode = 'P0002'; end if;
  if not (k.free or public.has_access()) then raise exception 'subscription required' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('check_answer:' || auth.uid()::text, 0));
  -- Rate limit: 60 new questions a minute, 400 a day (a full GAMSAT sitting is about 185).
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

-- 3. Totals on the pricing page. Same function as before, but private papers aren't counted as part of a plan.
create or replace function public.my_access()
returns json language sql stable security definer set search_path = ''
as $$
  select json_build_object(
    'access', public.has_access(),
    'status', (select s.status from public.subscriptions s where s.user_id = auth.uid()),
    'plan',   (select s.plan from public.subscriptions s where s.user_id = auth.uid()),
    'until',  (select s.current_period_end from public.subscriptions s where s.user_id = auth.uid()),
    'cancels', coalesce((select s.cancels from public.subscriptions s where s.user_id = auth.uid()), false),
    'managed', coalesce((select s.stripe_subscription_id is not null from public.subscriptions s where s.user_id = auth.uid()), false),
    'totals', (select coalesce(json_object_agg(kind, n), '{}'::json)
                 from (select kind, count(*) n from public.content where id not like 'pv-%' group by kind) x)
  )
$$;

-- Saved answers. Same function as before, plus one line: a former super user can't fetch pv- answers.
create or replace function public.my_answer_keys()
returns table(qid text, key text, exp text)
language sql stable security definer set search_path = ''
as $$
  select a.qid, a.key, a.exp
    from public.attempts t
    join public.answer_keys a on a.qid = t.qid
    join public.content c on c.id = a.unit_id
   where t.user_id = auth.uid() and (c.free or public.has_access())
     and (c.id not like 'pv-%' or public.is_admin())
$$;
