-- email_taps1.sql (Workshop 11-30): one-tap answers in designed emails (HQ test: mailto taps never reach Instantly as replies).
-- Additive + idempotent. NOT applied: needs Benas's typed go. RLS on, no policies: only the service role (edge function
-- email-tap, local scripts) can read or write. Rollback at the bottom.
create table if not exists public.email_links (
  token      text primary key check (token ~ '^[0-9a-f]{24}$'),
  lead       text not null,
  inbox      text not null,
  owner      text not null,
  first      text,
  kind       text not null default 'delivery',
  created_at timestamptz not null default now()
);
create table if not exists public.email_taps (
  id     bigserial primary key,
  token  text not null references public.email_links(token) on delete cascade,
  choice text not null check (choice in ('love', 'prices', 'call')),
  at     timestamptz not null default now(),
  ua     text,
  unique (token, choice)
);
alter table public.email_links enable row level security;
alter table public.email_taps  enable row level security;
-- ROLLBACK: drop table if exists public.email_taps; drop table if exists public.email_links;
