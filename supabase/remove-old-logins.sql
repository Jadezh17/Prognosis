-- Removes the old username + password sign-in from before the switch to email accounts.
-- Its passwords live in your own table, outside Supabase Auth, and the public mq_login
-- function still answers anyone who calls it. Run this once everyone who needs their
-- old progress has used "Move progress from an old username account" (Account menu).
-- After this, that import button stops working.

do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'mq\_%'
  loop
    execute 'drop function if exists ' || f.sig;
  end loop;
end $$;

drop table if exists public.mq_accounts;
-- If the old table has another name, find it under Database > Tables (it has a
-- username and a password or hash column) and drop it the same way.
