-- Payments. Run after paywall.sql. Safe to run more than once.
-- The "billing" Edge Function writes subscriptions with the secret key; students can still only read their own row.
alter table public.subscriptions add column if not exists cancels boolean not null default false;
grant select, insert, update on public.subscriptions to service_role;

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
                 from (select kind, count(*) n from public.content group by kind) x)
  )
$$;
revoke all on function public.my_access() from public, anon;
grant execute on function public.my_access() to authenticated;

-- Let one account pay with Stripe's test cards while the site is in test mode (sign out and in afterwards):
-- update auth.users set raw_app_meta_data = raw_app_meta_data || '{"stripe_tester":true}' where email = 'you+test@example.com';
-- Before going live, take it away and clear the test subscriptions:
-- update auth.users set raw_app_meta_data = raw_app_meta_data - 'stripe_tester' where raw_app_meta_data ? 'stripe_tester';
