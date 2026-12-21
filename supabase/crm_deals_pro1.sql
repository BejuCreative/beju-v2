-- crm_deals_pro1.sql · BENAS 2026-12-21 ("make the CRM run like a pro sales team's CRM, go all out")
-- ADDITIVE ONLY: one new function + one new view. No table, no column, no existing view is changed. No data is written.
--
-- public.crm_segment(campaign)  : campaign name -> audience segment (Coaches, Pro sellers, Edu YouTubers, ...)
-- public.deal_board              : one row per lead in public.lead_stage (same stage logic), plus what a sales CRM needs:
--   owner + owner_src   ('set' = pipeline.owner; 'inbox' = the side whose inbox they wrote to (BRAIN rule); 'pushed' = push_ledger.side)
--   next_step / next_at  (a next step set on the Deals page (touch source 'deals') first, else public.lead_next_step, else pipeline)
--   last_activity_at, days_quiet, gone_quiet (no touch either way for longer than the stage's max_quiet_days)
--   late (next step date passed), no_next (open deal with no next step)
--   value_usd + value_src ('quoted' = big_deals_v2 / open opportunity; 'est' = the stage default)
--   source_channel (cold_email | inbound | referral | unknown), campaign, segment
--   entered_at (first reply, else first message), reached_engaged / reached_proposal (evidence, also for lost/parked deals)
--   paid_usd + first_paid_at (Stripe payments, refunds out, client emails included), lost_reason, snoozed_until
-- Security: security_invoker (RLS of the base tables applies), anon revoked, authenticated (founders) select.
-- Rollback: drop view if exists public.deal_board; drop function if exists public.crm_segment(text);

create or replace function public.crm_segment(c text) returns text
language sql immutable as $$
  select case
    when c is null or btrim(c) = '' then null
    when c ~* 'referr'                       then 'Referral'
    when c ~* 'partner'                      then 'Partners'
    when c ~* '(^|\W)IG(\W|$)|instagram'     then 'Instagram'
    when c ~* 'podcast'                      then 'Podcasters'
    when c ~* '(\mT1\M|pro sell)'            then 'Pro sellers'
    when c ~* 'course'                       then 'Course creators'
    when c ~* '(\medu\M|how-to)'             then 'Edu YouTubers'
    when c ~* 'coach'                        then 'Coaches'
    when c ~* 'e-?com'                       then 'E-com'
    when c ~* 'premium'                      then 'Premium 50k+'
    when c ~* 'agency'                       then 'Agency'
    when c ~* 'crypto'                       then 'Crypto'
    when c ~* 'hispanic'                     then 'Hispanic'
    when c ~* '(operator|expert)'            then 'Operators & experts'
    when c ~* 'screen1'                      then 'Screen1 test'
    when c ~* 'catch'                        then 'Catch-all'
    when c ~* '\mT2\M|active creator'        then 'Active creators'
    else 'Other'
  end
$$;

create or replace view public.deal_board with (security_invoker = on) as
with ls as (
  select * from public.lead_stage
), pl as (
  select distinct on (lower(email)) lower(email) e, owner, inbox, campaign, yes_at, delivered_at, fu_stage
  from public.pipeline where email is not null
  order by lower(email), updated_at desc nulls last
), il as (
  select distinct on (lower(email)) lower(email) e, campaign, inbox
  from public.interested_leads where email is not null
  order by lower(email), last_reply_at desc nulls last
), lc as (
  select distinct on (lower(email)) lower(email) e, campaign_name
  from public.lead_campaigns where email is not null and coalesce(campaign_name, '') <> ''
  order by lower(email), added_at desc nulls last
), px as (
  select distinct on (lower(email)) lower(email) e, side, campaign_name
  from public.push_ledger where email is not null and status = 'pushed'
  order by lower(email), pushed_at desc nulls last
), th as (
  select lower(lead_email) e, min(at) first_at, min(at) filter (where direction = 'in') first_in,
         max(at) last_at, (array_agg(inbox order by at) filter (where inbox is not null))[1] first_inbox
  from public.threads where lead_email is not null group by 1
), io as (   -- inbox -> owner, learned from the pipeline rows that have both (one owner per inbox side)
  select lower(inbox) inbox, mode() within group (order by owner) owner
  from public.pipeline where owner in ('Benas', 'Simas') and inbox is not null group by 1
), fm as (
  select lower(email) e, min(submitted_at) at from public.form_leads_v2 where email is not null group by 1
), fe as (
  select lower(email) e, min(at) at from public.funnel_events where email is not null group by 1
), rf as (
  select distinct lower(email) e from public.referrals where email is not null
), offer as (
  select lower(lead_email) e, min(at) at from public.threads
  where direction = 'out' and body ~* '(buy\.stripe\.com|bejucreative\.digital/(plans|scope)/)' group by 1
), booked as (
  select lower(email) e from public.calls where email is not null and coalesce(status, '') <> 'cancelled' group by 1
), pay as (   -- UNION (not ALL) + payment id: one payment counts once per lead, whatever the email case or repeats in clients.emails
  select lower(p.email) e, p.id, p.amount, p.paid_at from public.payments p
  where p.email is not null and not coalesce(p.refunded, false) and p.voided_at is null
  union
  select lower(ce.ce), p.id, p.amount, p.paid_at from public.payments p join public.clients c on c.id = p.client_id, lateral unnest(c.emails) ce(ce)
  where not coalesce(p.refunded, false) and p.voided_at is null and ce.ce is not null
), paid as (
  select e, sum(amount) usd, min(paid_at) first_at from pay group by e
), bd as (
  select lower(email) e, max(value_usd) v, bool_or(monthly) monthly from public.big_deals_v2 where email is not null group by 1
), fx as (   -- a next step set on the Deals page wins over older planned touches
  select distinct on (lower(lead_email)) lower(lead_email) e, summary, scheduled_at, id, actor
  from public.touches where source = 'deals' and status = 'planned'
  order by lower(lead_email), created_at desc, id desc
), ns as (   -- one row per lead even if pipeline holds two case variants of an email
  select distinct on (email) * from public.lead_next_step order by email, next_at nulls last
), base as (
  select ls.*, ds.max_quiet_days,
    coalesce(pl.inbox, il.inbox, th.first_inbox) inbox,
    coalesce(nullif(pl.campaign, ''), nullif(il.campaign, ''), lc.campaign_name, nullif(px.campaign_name, '')) campaign,
    px.side px_side, th.first_at, th.first_in, th.last_at th_last,
    fm.at form_at, fe.at funnel_at, rf.e is not null is_referral,
    offer.at offer_at, booked.e is not null has_call, pl.yes_at, pl.delivered_at,
    paid.usd paid_usd, paid.first_at first_paid_at, bd.v bd_value, bd.monthly bd_monthly,
    fx.summary fx_step, fx.scheduled_at fx_at, fx.id fx_id, fx.actor fx_actor,
    ns.next_step ns_step, ns.next_at ns_at, ns.source ns_src,
    lf.lost_reason, lf.snoozed_until
  from ls
  join public.deal_stages ds on ds.stage = ls.stage
  left join pl on pl.e = ls.email
  left join il on il.e = ls.email
  left join lc on lc.e = ls.email
  left join px on px.e = ls.email
  left join th on th.e = ls.email
  left join fm on fm.e = ls.email
  left join fe on fe.e = ls.email
  left join rf on rf.e = ls.email
  left join offer on offer.e = ls.email
  left join booked on booked.e = ls.email
  left join paid on paid.e = ls.email
  left join bd on bd.e = ls.email
  left join fx on fx.e = ls.email
  left join ns on ns.email = ls.email
  left join public.lead_flags lf on lf.email = ls.email
), o as (
  select b.*,
    case when b.owner in ('Benas', 'Simas') then b.owner
         else coalesce(
           (select io.owner from io where io.inbox = lower(b.inbox)),
           case when split_part(lower(b.inbox), '@', 1) ~ '^(ben|benas)$' then 'Benas'
                when split_part(lower(b.inbox), '@', 1) ~ '^(simas|simon)$' then 'Simas' end,
           case b.px_side when 'benas' then 'Benas' when 'simas' then 'Simas' end) end deal_owner,
    case when b.owner in ('Benas', 'Simas') then 'set'
         when (select io.owner from io where io.inbox = lower(b.inbox)) is not null
           or split_part(lower(b.inbox), '@', 1) ~ '^(ben|benas|simas|simon)$' then 'inbox'
         when b.px_side in ('benas', 'simas') then 'pushed' end owner_src,
    case when b.fx_id is not null then b.fx_step
         when b.ns_step is not null then b.ns_step
         else nullif(btrim(b.next_action), '') end nx_step,
    case when b.fx_id is not null then b.fx_at
         when b.ns_step is not null then b.ns_at
         else b.next_action_at end nx_at,
    case when b.fx_id is not null then 'deals'
         when b.ns_step is not null then b.ns_src
         when nullif(btrim(b.next_action), '') is not null then 'pipeline' end nx_src,
    nullif(greatest(coalesce(b.last_contact_at, '-infinity'), coalesce(b.th_last, '-infinity')), '-infinity'::timestamptz) last_act
  from base b
)
select
  o.email, o.name, o.stage, o.ord, o.is_open, o.probability, o.evidence, o.stage_since, o.days_in_stage, o.status, o.fu_stage,
  o.deal_owner as owner, o.owner_src,
  o.nx_step as next_step, o.nx_at as next_at, o.nx_src as next_src, o.fx_id as next_touch_id,
  o.last_act as last_activity_at,
  case when o.last_act is null then null else floor(extract(epoch from now() - o.last_act) / 86400)::int end as days_quiet,
  coalesce(o.is_open and o.max_quiet_days is not null and (o.last_act is null or o.last_act < now() - make_interval(days => o.max_quiet_days)), false) as gone_quiet,
  o.max_quiet_days,
  coalesce(o.is_open and o.nx_at is not null and o.nx_at < now(), false) as late,
  coalesce(o.is_open and o.nx_step is null, false) as no_next,
  coalesce(o.bd_value, o.opp_value, o.deal_value_usd) as value_usd,
  case when o.bd_value is not null or o.opp_value is not null then 'quoted' else 'est' end as value_src,
  coalesce(o.bd_monthly, false) as monthly,
  case when o.is_referral or o.campaign ~* 'referr' then 'referral'
       when o.campaign is not null then 'cold_email'
       when o.form_at is not null or o.funnel_at is not null then 'inbound'
       else 'unknown' end as source_channel,
  o.campaign,
  coalesce(public.crm_segment(o.campaign),
           case when o.is_referral then 'Referral' when o.form_at is not null or o.funnel_at is not null then 'Inbound' end,
           'Unknown') as segment,
  o.inbox,
  coalesce(o.first_in, o.first_at, o.form_at, o.funnel_at, o.stage_since) as entered_at,
  (o.ord between 2 and 5 or o.yes_at is not null or o.delivered_at is not null or o.has_call or o.offer_at is not null
     or o.fu_stage in ('sample_sent', 'thinking', 'asked_price', 'said_yes')) as reached_engaged,
  (o.ord between 3 and 5 or o.offer_at is not null or o.fu_stage in ('asked_price', 'said_yes')) as reached_proposal,
  coalesce(o.paid_usd, 0) as paid_usd, o.first_paid_at,
  o.lost_reason, o.snoozed_until
from o;

revoke all on public.deal_board from anon;
grant select on public.deal_board to authenticated;
grant execute on function public.crm_segment(text) to authenticated;
