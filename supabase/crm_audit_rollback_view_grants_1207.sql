-- ROLLBACK 12-07 view write-grant revoke (anon)
grant truncate,insert,update,delete on public.fu_state to anon;
grant insert,update,delete,truncate on public.needs_attention to anon;
