// Instantly → founders CRM, every 10 minutes (pg_cron calls this with the x-cron-secret header).
// About 6–10 Instantly requests per run: Instantly allows 20 a minute, shared with both Claudes' reply watchers.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const KEY = Deno.env.get("INSTANTLY_API_KEY")!;
const BASE = "https://api.instantly.ai/api/v2";

// 12-10 (daily audit: 429s on 12-09 still wrote ok=true): on 429 wait Retry-After (else 5 s, 10 s) and retry twice.
// A Retry-After over 20 s is not waited out (the run would hit the function time limit): it fails, and the run is marked not ok.
let RETRIES = 0;
async function call(path: string, init: RequestInit = {}) {
  for (let attempt = 0; ; attempt++) {
    const r = await fetch(BASE + path, { ...init, headers: { Authorization: `Bearer ${KEY}`, ...(init.headers ?? {}) } });
    const rh = r.headers.get("retry-after") ?? "", ra = rh && isNaN(+rh) ? (Date.parse(rh) - Date.now()) / 1000 : Number(rh);   // seconds or HTTP date
    if (r.status === 429 && attempt < 2 && !(ra > 20)) {
      await r.body?.cancel();
      RETRIES++;
      await new Promise(res => setTimeout(res, (ra > 0 ? ra : 5 * 2 ** attempt) * 1000));
      continue;
    }
    if (!r.ok) throw new Error(`Instantly ${r.status} on ${path.split("?")[0]}: ${(await r.text()).slice(0, 200)}`);
    return r.json();
  }
}
const ig = (path: string) => call(path);
const ymd = (d: Date) => d.toISOString().slice(0, 10);

// Midnight of the campaigns' sending day (America/Chicago) as a UTC ISO string.
function chicagoMidnightUTC(now = new Date()) {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-US", { timeZone: "America/Chicago", hourCycle: "h23",
    year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" }).formatToParts(now).map(x => [x.type, x.value]));
  const offset = Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute) - Math.floor(now.getTime() / 6e4) * 6e4;
  return new Date(Date.UTC(+p.year, +p.month - 1, +p.day) - offset).toISOString();
}

// Instantly's per-account analytics lags far behind (10-21 17:5x: simon@ showed 3 sent, 10 had gone out),
// so "sent today" is counted from the sent emails themselves. first = each inbox's earliest send today (pages are newest first).
async function sentToday() {
  const since = chicagoMidnightUTC(), n: Record<string, number> = {}, first: Record<string, string> = {};
  let truncated = false;
  let cur = "";
  for (let page = 0; page < 8; page++) {
    const r = await ig(`/emails?email_type=sent&limit=100${cur ? `&starting_after=${cur}` : ""}`);
    const items = r.items ?? [];
    for (const e of items) {
      if (e.timestamp_email < since) return { n, first, truncated };
      n[e.eaccount] = (n[e.eaccount] ?? 0) + 1;
      first[e.eaccount] = e.timestamp_email;
    }
    cur = r.next_starting_after;
    if (!cur || !items.length) break;
    truncated = page === 7;                        // 800 sends read and today goes further back: counts are incomplete
  }
  return { n, first, truncated };
}
// 12-03: a campaign that has not sent yet has no analytics row, so "uncontacted" read 0 (AP-A 47 / AP-B 54 queued showed as EMPTY).
// For those only, count the never-emailed active leads from the leads list (1-2 requests per new campaign).
async function queuedLeads(cid: string) {
  let n = 0, cur = "";
  for (let page = 0; page < 10; page++) {
    const j = await call("/leads/list", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ campaign: cid, limit: 100, ...(cur ? { starting_after: cur } : {}) }) }), items = j.items ?? [];
    n += items.filter((l: any) => l.status === 1 && !l.timestamp_last_contact).length;
    cur = j.next_starting_after;
    if (!cur || !items.length) break;
  }
  return n;
}
const must = (r: { error: unknown }) => { if (r.error) throw new Error(JSON.stringify(r.error)); };

async function sync() {
  const today = new Date(), from = new Date(Date.now() - 13 * 864e5);
  const camps = ((await ig("/campaigns?limit=100")).items ?? []).filter((c: any) => c.status === 1);
  const stats: any[] = await ig("/campaigns/analytics");
  const byId = Object.fromEntries(stats.map(a => [a.campaign_id, a]));

  const live = [], daily = [];
  for (const c of camps) {
    const a = byId[c.id] ?? {};
    const queued = a.leads_count ? Math.max(0, a.leads_count - (a.new_leads_contacted_count ?? 0)) : await queuedLeads(c.id);
    live.push({
      campaign_id: c.id, name: c.name, status: c.status, daily_max_leads: c.daily_max_leads, daily_limit: c.daily_limit,
      inboxes: (c.email_list ?? []).length, leads_total: a.leads_count ?? 0, new_contacted: a.new_leads_contacted_count ?? 0,
      uncontacted: queued, emails_sent: a.emails_sent_count ?? 0,
      replies: a.reply_count_unique ?? 0, replies_auto: a.reply_count_automatic_unique ?? 0, bounced: a.bounced_count ?? 0,
      unsubscribed: a.unsubscribed_count ?? 0, opportunities: a.total_opportunities ?? 0, updated_at: new Date().toISOString(),
    });
    for (const d of await ig(`/campaigns/analytics/daily?campaign_id=${c.id}&start_date=${ymd(from)}&end_date=${ymd(today)}`))
      daily.push({ campaign_id: c.id, day: d.date, sent: d.sent ?? 0, new_leads: d.new_leads_contacted ?? 0, replies: d.unique_replies ?? 0,
                   replies_auto: d.unique_replies_automatic ?? 0, opportunities: d.unique_opportunities ?? 0 });
  }
  must(await sb.from("campaign_live").upsert(live));
  if (daily.length) must(await sb.from("campaign_daily").upsert(daily));

  const accs = (await ig("/accounts?limit=100")).items ?? [];
  const inCamp = (e: string) => camps.filter((c: any) => (c.email_list ?? []).includes(e)).map((c: any) => c.name);
  // 11-19: /emails shares Instantly's 20-requests-a-minute limit with the reply watchers and 429'd this whole sync (12:20 UTC on).
  // "Sent today" is a nice-to-have: on any error keep the last saved values and let the rest of the sync finish.
  let sent: Record<string, number> | null = null, first: Record<string, string> = {}, sentErr = "", truncated = false;
  try { ({ n: sent, first, truncated } = await sentToday()); } catch (e) { sentErr = String(e).slice(0, 80); }
  must(await sb.from("inbox_live").upsert(accs.map((a: any) => ({
    email: a.email, status: a.status, warmup_score: a.stat_warmup_score, daily_limit: a.daily_limit, campaigns: inCamp(a.email),
    ...(sent ? { sent_today: sent[a.email] ?? 0 } : {}), updated_at: new Date().toISOString() }))));
  const q = new URLSearchParams({ start_date: ymd(from), end_date: ymd(today), emails: accs.map((a: any) => a.email).join(",") });
  const per: any[] = await ig(`/accounts/analytics/daily?${q}`);
  if (per.length) must(await sb.from("inbox_daily").upsert(per.map(d => ({
    email: d.email_account, day: d.date, sent: d.sent ?? 0, new_leads: d.new_leads_contacted ?? 0, replies: d.unique_replies ?? 0, bounced: d.bounced ?? 0 }))));
  // 12-10: partial = ok false. Analytics only lists inboxes that sent, and lags, so expected = inboxes whose first send today
  // (Chicago day, from /emails) is over 30 min old; each must have an inbox_daily row for that day.
  const partial: string[] = [];
  if (sentErr) partial.push(`sent-today unavailable (${sentErr}), inbox coverage not checked`);
  else if (truncated) partial.push("sent-today stopped at 800 emails, counts low and inbox coverage not checked");
  else {
    const day = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Chicago" }).format(new Date());
    const settled = new Date(Date.now() - 30 * 6e4).toISOString();
    const expected = Object.keys(first).filter(e => first[e] < settled);
    const got = new Set(per.filter(d => d.date === day).map(d => d.email_account));
    const missing = expected.filter(e => !got.has(e));
    if (missing.length) partial.push(`inbox-days ${day}: expected ${expected.length} inboxes that sent, got ${expected.length - missing.length}; missing ${missing.slice(0, 5).join(", ")}`);
  }
  const detail = `${live.length} campaigns, ${daily.length} campaign-days, ${accs.length} inboxes, ${per.length} inbox-days${RETRIES ? `, ${RETRIES} 429-retries` : ""}`;
  return { detail: partial.length ? `PARTIAL: ${partial.join(" | ")} | ${detail}` : detail, ok: !partial.length };
}

Deno.serve(async (req) => {
  if (req.headers.get("x-cron-secret") !== Deno.env.get("CRON_SECRET")) return new Response("forbidden", { status: 403 });
  try {
    RETRIES = 0;
    const { detail, ok } = await sync();
    await sb.from("sync_status").upsert({ name: "instantly", ran_at: new Date().toISOString(), ok, detail: detail.slice(0, 500) });
    return new Response(detail);
  } catch (e) {
    await sb.from("sync_status").upsert({ name: "instantly", ran_at: new Date().toISOString(), ok: false, detail: String(e).slice(0, 500) });
    return new Response(String(e), { status: 500 });
  }
});
