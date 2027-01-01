-- Applied to the live database on 31 Dec 2026. Safe to run again until remove-old-logins.sql has been run.
revoke all on function public.mq_signup(text,text) from public, anon, authenticated;
revoke all on function public.mq_signup(text,text,text) from public, anon, authenticated;
revoke all on function public.mq_save(text,text,jsonb) from public, anon, authenticated;
revoke all on function public.mq_login(text,text) from public, anon;
grant execute on function public.mq_login(text,text) to authenticated;
revoke all on public.mq_users, public.mq_progress from public, anon, authenticated;
revoke truncate, references, trigger on public.progress from authenticated;
