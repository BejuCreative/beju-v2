-- crm_presence1.sql (Benas's Claude, 2026-11-26): the 15-minute "in chat" rule for phone notifications.
-- WHY: BENAS 11-26 "I keep getting CRM notifications when I am literally in the chat". The chat hook (UserPromptSubmit)
-- writes the founder's last message time here; push-send skips that founder's devices for 15 min (money always goes).
-- Service role only (no grants to anon/authenticated); RLS on with no policies.
create table if not exists public.founder_presence (
  founder        text primary key check (founder in ('Benas', 'Simas')),
  last_active_at timestamptz not null default now()
);
alter table public.founder_presence enable row level security;
revoke all on public.founder_presence from anon, authenticated;
-- ROLLBACK: drop table if exists public.founder_presence;
