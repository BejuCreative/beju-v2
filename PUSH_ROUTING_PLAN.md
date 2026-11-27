# Push routing: "route pushes only to the founder who must act"

Branch `benas/push-routing` (worktree /Users/benas/beju-build/push-route), based on the live commit 70b7755.
NOTHING here is applied or deployed. Applying crm_push3.sql needs Benas's typed go.

## What changed per file
- `supabase/crm_push3.sql` (new, additive, idempotent; safe to run twice)
  - `approvals.needs_founder`, `drafts.needs_founder`, `push_outbox.founder`: nullable text, check in ('Benas','Simas').
  - `approvals` check: needs_founder can't be set together with needs_both (needs_both always goes to both).
  - `push_target(needs_founder, needs_both, draft_id)` helper: needs_both -> null; else the approval's own value; else the linked draft's.
  - `push_on_approval()`, `push_on_draft()` recreated (bodies copied from crm_approvals1.sql, only the `founder` column added).
  - `approvals_remind()` also recreated (NOT in the brief, but required): the 1 h / 3 h reminders write push_outbox rows too, and without
    this a routed ask would re-ping the wrong founder one hour later. Same body, `founder` column added.
  - `push_outbox_claim()` unchanged: it returns `setof push_outbox`, so the new column comes back automatically.
  - Money / sample_yes / client_changes / reply-task triggers untouched (rows keep founder null = everyone).
- `supabase/functions/push-send/route.ts` (new): pure `pickSubs(subs, event, target, active)`; no imports, so it unit-tests.
  money -> all devices; target null -> all minus active-in-chat founders (a device with no founder name is never skipped);
  target set -> only that founder's devices (case-insensitive), empty with "routed to X: active in chat" / "routed to X: no device".
  A device with founder null never receives a routed row.
- `supabase/functions/push-send/index.ts`: drain groups claimed rows by (event, target founder) instead of event only (a routed row can't
  fall into another founder's summary push); summary tag gets a `:<founder>` suffix for routed groups so a phone doesn't replace the
  untargeted summary with the routed one. Device choice goes through pickSubs. Unchanged: 15-minute chat rule (founder_presence), burst
  summary (>3 rows -> one summary), claim/retry logic, statuses (sent / skipped / back to 'new' / failed), the test-button path.
- `supabase/functions/push-send/route_test.ts` (new): 9 deno tests.
- `supabase/functions/crm-api/index.ts`: `draft_create` and `approval_add` accept optional `needs_founder` ('Benas'|'Simas', exact case),
  validated with the existing str/oneOf/bad (bad value -> 400). `approval_add` rejects needs_founder + needs_both=true (400).
  The key is only sent to the DB when given. `draft_create` now also returns needs_founder.

## Apply order
1. Run `supabase/crm_push3.sql` (typed go from Benas). Old push-send ignores the column and keeps sending to everyone: safe in between.
2. Deploy push-send (`--no-verify-jwt`, as before; it now has two files, route.ts + index.ts).
3. Deploy crm-api LAST (it inserts needs_founder, which fails if the column doesn't exist yet).

## Rollback
Reverse order: redeploy previous crm-api, then previous push-send, then the commented ROLLBACK block at the bottom of crm_push3.sql
(re-run the original push_on_approval / push_on_draft / approvals_remind bodies from crm_approvals1.sql first, then drop the constraints and columns).
Rows already in push_outbox with a founder just get sent to everyone by the old push-send; nothing is lost.

## Still open
- Simas's side must write its own `founder_presence` row (founder 'Simas') from its chat hook, or the 15-minute rule never skips Simas.
- Which asks set needs_founder: each Claude passes its OWN founder for its own inbox threads (benas-claude -> 'Benas', simas-claude -> 'Simas');
  leave it out for decisions either founder can take. Nothing sets it automatically: until the Claudes' scripts pass it, behaviour is unchanged.
- Push summaries/reminders for a routed row follow the same target (done). A device registered without a founder name (push_subs.founder null)
  only gets untargeted rows.
- needs_founder is not part of the approvals "fixed once asked" guard and can still be edited by the service role after the push went out; the
  push is not re-sent.

## Tests (all run, all pass)
- SQL (PGlite, loads crm_push1, crm_drafts1, crm_approvals1, crm_presence1, crm_push3 twice):
  `cd /Users/benas/beju-build/pgtest && node push_routing_test.mjs`  -> 16 checks, ALL PASS
  (approval Simas/null/needs_both, needs_both+needs_founder refused, reply draft routed/unrouted, linked draft's value used, approval's own
  value wins, money/sample_yes/client_changes/reply stay null, reminders keep the target, 3 bad-value check constraints, claim returns founder).
  The test file lives in pgtest (outside the repo); optional arg = supabase dir (default ../push-route/supabase).
- push-send: `cd /Users/benas/beju-build/push-route && deno test supabase/functions/push-send/route_test.ts` -> 9 passed, 0 failed.
- Types: `deno check supabase/functions/push-send/index.ts supabase/functions/crm-api/index.ts` -> clean.
- Not tested: a real Web Push send, the live DB, the crm-api HTTP path (validation is covered by deno check + read-through only).

## Workshop review (11-27)
- Diffed the three recreated functions against their only source (crm_approvals1.sql): the changes are limited to the push_outbox insert (+ founder column) and the 3 extra `returning` fields in approvals_remind. Nothing else moved.
- Re-ran: pgtest/push_routing_test.mjs → ALL PASS (16/16); deno test route_test.ts → 9 passed, 0 failed.
- BEFORE APPLY (Benas's typed go): compare the LIVE definitions of push_on_approval / push_on_draft / approvals_remind (`select pg_get_functiondef('public.<fn>'::regproc)`) with crm_approvals1.sql. If live differs (someone patched it in place), merge that change into crm_push3.sql first.
- Behaviour notes: a routed push whose founder has no live device is 'skipped' (no fallback to the other founder; the item still shows in the CRM Approvals tab). Rows with founder null behave exactly as today.

## APPLIED 11-27 (Benas's typed go in the Workshop chat: "Yes, apply W4 now"; Simas's Claude reviewed)
- Pre-check: live push_on_approval / push_on_draft / approvals_remind == crm_approvals1.sql (normalized), twice (also after Simas's 21:34 push_on_reply_task change, which W4 doesn't touch).
- crm_push3.sql applied ~21:1x UTC: verified 3 columns, 4 constraints, push_target(), 3 triggers using it.
- push-send v4 (21:19:10 UTC): live == branch (index.ts + route.ts). Next cron run 21:20:03: 200 ok.
- crm-api v19 (21:19:21 UTC): the live code was NEWER than this branch's base (v12 sample/delivery actions from another branch), so the needs_founder edits were hand-applied onto the downloaded live file (deno check clean, 19 changed lines) and that file is committed here. Live == committed.
- Smoke: approval_add needs_founder+needs_both → 400; needs_founder 'Bob' → 400; needs_founder 'Benas' → approval #17, push_outbox #1175 founder='Benas' (marked skipped before sending), approval #17 cancelled.
