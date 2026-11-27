-- crm_push3.sql (Benas's Claude, 2026-11-27): per-founder push routing ("route pushes only to the founder who must act").
-- WHY: today every iPhone push goes to BOTH founders' devices. A Claude that asks for an OK on its own inbox's thread knows which
--   founder must act; that founder alone should be pinged. needs_founder = 'Benas' | 'Simas' | null (null = either founder = every device).
-- WHAT IT DOES
--   * approvals.needs_founder and drafts.needs_founder (nullable, check in ('Benas','Simas')). An approval can't carry needs_founder
--     together with needs_both (check constraint; needs_both always goes to both founders).
--   * push_outbox.founder (nullable, check in ('Benas','Simas')): the target. null = all devices. push-send (deployed AFTER this file)
--     delivers a routed row only to devices whose push_subs.founder matches; money always goes to every device.
--   * push_on_approval(), push_on_draft() and approvals_remind() copy the target into the outbox row (approval linked to a draft:
--     the approval's own needs_founder, else the draft's; needs_both = null). Bodies are copied from crm_approvals1.sql with only the
--     founder column added. Sample / client / money / reply-task triggers are untouched (their rows keep founder null).
--   * push_outbox_claim() returns setof push_outbox, so the new column comes back to push-send with no change to the function.
-- NEEDS crm_push1.sql and crm_approvals1.sql (and crm_drafts1.sql, crm_presence1.sql for the 15-minute chat rule) applied first.
-- ADDITIVE + idempotent (add column if not exists, create or replace function). Safe to run twice.
-- APPLY ORDER: 1) this file, 2) deploy push-send, 3) deploy crm-api. (Old push-send ignores the column and keeps sending to everyone;
--   crm-api before this file would insert an unknown column and fail, so crm-api goes last.)
-- APPLY NEEDS BENAS'S TYPED GO. Rollback: bottom of the file.
begin;

alter table public.approvals add column if not exists needs_founder text;
alter table public.approvals drop constraint if exists approvals_needs_founder_check;
alter table public.approvals add constraint approvals_needs_founder_check check (needs_founder is null or needs_founder in ('Benas', 'Simas'));
alter table public.approvals drop constraint if exists approvals_needs_founder_both_check;
alter table public.approvals add constraint approvals_needs_founder_both_check check (needs_founder is null or not needs_both);

alter table public.drafts add column if not exists needs_founder text;
alter table public.drafts drop constraint if exists drafts_needs_founder_check;
alter table public.drafts add constraint drafts_needs_founder_check check (needs_founder is null or needs_founder in ('Benas', 'Simas'));

alter table public.push_outbox add column if not exists founder text;
alter table public.push_outbox drop constraint if exists push_outbox_founder_check;
alter table public.push_outbox add constraint push_outbox_founder_check check (founder is null or founder in ('Benas', 'Simas'));

-- one place for the rule: needs_both -> everyone; else the approval's own target; else the linked draft's
create or replace function public.push_target(p_needs_founder text, p_needs_both boolean, p_draft_id bigint) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when coalesce(p_needs_both, false) then null
              else coalesce(p_needs_founder, (select d.needs_founder from public.drafts d where d.id = p_draft_id)) end
$$;
revoke all on function public.push_target(text, boolean, bigint) from public, anon, authenticated;

create or replace function public.push_on_approval() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  begin
    if new.status = 'pending' and not (new.draft_id is not null and exists (select 1 from public.push_outbox o where o.event = 'approval' and o.ref = 'draft:' || new.draft_id)) then
      insert into public.push_outbox (event, ref, title, body, url, tag, founder)
      values ('approval', 'approval:' || new.id, 'Needs your OK', left(new.title, 160), '?p=approvals&id=' || new.id, 'approval:' || new.id,
              public.push_target(new.needs_founder, new.needs_both, new.draft_id))
      on conflict (event, ref) do nothing;
    end if;
  exception when others then null;
  end;
  return null;
end $$;

create or replace function public.push_on_draft() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare nm text;
begin
  begin
    if new.status = 'pending' and new.category in ('big_deal', 'client_problem', 'new_terms', 'big_name', 'other') then
      select p.name into nm from public.pipeline p where lower(p.email) = lower(new.lead_email) limit 1;
      insert into public.push_outbox (event, ref, title, body, url, tag, founder)
      values ('approval', 'draft:' || new.id, 'Needs your OK', 'Reply to ' || public.push_first(nm), '?p=approvals&id=d' || new.id, 'draft:' || new.id, new.needs_founder)
      on conflict (event, ref) do nothing;
    end if;
  exception when others then null;
  end;
  return null;
end $$;

-- the 1 h / 3 h reminders must follow the same target, or a routed ask would re-ping the wrong founder
create or replace function public.approvals_remind() returns int
language plpgsql security definer set search_path = public, pg_temp as $$
declare n int := 0; k int;
begin
  begin
    with due as (update public.approvals set reminded_1h_at = now()
                  where status = 'pending' and reminded_1h_at is null and created_at < now() - interval '1 hour' and created_at > now() - interval '3 days'
                  returning id, title, needs_founder, needs_both, draft_id)
    insert into public.push_outbox (event, ref, title, body, url, tag, founder)
      select 'approval', 'approval:' || id || ':1h', 'Still needs your OK', left(title, 160), '?p=approvals&id=' || id, 'approval:' || id,
             public.push_target(needs_founder, needs_both, draft_id) from due
      on conflict (event, ref) do nothing;
    get diagnostics k = row_count; n := n + k;
    with due as (update public.approvals set reminded_3h_at = now()
                  where status = 'pending' and reminded_3h_at is null and created_at < now() - interval '3 hours' and created_at > now() - interval '3 days'
                  returning id, title, needs_founder, needs_both, draft_id)
    insert into public.push_outbox (event, ref, title, body, url, tag, founder)
      select 'approval', 'approval:' || id || ':3h', 'Still waiting for your OK (3 h)', left(title, 160), '?p=approvals&id=' || id, 'approval:' || id,
             public.push_target(needs_founder, needs_both, draft_id) from due
      on conflict (event, ref) do nothing;
    get diagnostics k = row_count; n := n + k;
    insert into public.push_outbox (event, ref, title, body, url, tag, founder)
      select 'approval', 'draft:' || d.id || ':1h', 'Still needs your OK', 'A reply draft has waited an hour', '?p=approvals&id=d' || d.id, 'draft:' || d.id, d.needs_founder
        from public.drafts d where d.status = 'pending' and d.category in ('big_deal', 'client_problem', 'new_terms', 'big_name', 'other')
         and d.created_at < now() - interval '1 hour' and d.created_at > now() - interval '3 days'
      on conflict (event, ref) do nothing;
    get diagnostics k = row_count; n := n + k;
    insert into public.push_outbox (event, ref, title, body, url, tag, founder)
      select 'approval', 'draft:' || d.id || ':3h', 'Still waiting for your OK (3 h)', 'A reply draft has waited 3 hours', '?p=approvals&id=d' || d.id, 'draft:' || d.id, d.needs_founder
        from public.drafts d where d.status = 'pending' and d.category in ('big_deal', 'client_problem', 'new_terms', 'big_name', 'other')
         and d.created_at < now() - interval '3 hours' and d.created_at > now() - interval '3 days'
      on conflict (event, ref) do nothing;
    get diagnostics k = row_count; n := n + k;
  exception when others then null;
  end;
  return n;
end $$;
revoke all on function public.approvals_remind() from public, anon, authenticated;
grant execute on function public.approvals_remind() to service_role;
revoke execute on function public.push_on_approval(), public.push_on_draft() from public, anon, authenticated;

commit;

-- ---------------------------------------------------------------- rollback
-- begin;
-- -- 1) re-run the original push_on_approval() / push_on_draft() / approvals_remind() bodies from crm_approvals1.sql (they don't use the new columns)
-- drop function if exists public.push_target(text, boolean, bigint);
-- alter table public.push_outbox drop constraint if exists push_outbox_founder_check;   alter table public.push_outbox drop column if exists founder;
-- alter table public.drafts drop constraint if exists drafts_needs_founder_check;       alter table public.drafts drop column if exists needs_founder;
-- alter table public.approvals drop constraint if exists approvals_needs_founder_both_check;
-- alter table public.approvals drop constraint if exists approvals_needs_founder_check; alter table public.approvals drop column if exists needs_founder;
-- commit;
-- (order matters: restore the three functions first, or they would reference dropped columns; push-send and crm-api must be rolled back
--  to the previous deploy first, since crm-api would insert needs_founder.)
