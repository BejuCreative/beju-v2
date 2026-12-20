// brief-intake (SIMAS 11-23 "forms go straight to the CRM"): bejucreative.digital/your-style posts each brief HERE as well as to the
// Google Form. One row in public.briefs at once (answers._source = "web") + a crm_events 'form' row for the CRM bell, so a form shows
// in the CRM within seconds even when the Mac sync is off. briefs_sync.py later merges the Google Sheet copy INTO this row
// (same email, within 10 min) instead of adding a second one. Public endpoint: no secrets in, strict validation, small payload,
// one form per email per minute, browser origin must be our site.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  { global: { headers: { "x-actor": "brief-intake", "x-source": "web" } }, auth: { persistSession: false } });
const ORIGINS = new Set(["https://bejucreative.digital", "https://www.bejucreative.digital"]);
const cors = (o: string) => ({ "Access-Control-Allow-Origin": ORIGINS.has(o) ? o : "https://bejucreative.digital",
  "Access-Control-Allow-Methods": "POST, OPTIONS", "Access-Control-Allow-Headers": "content-type", "Vary": "Origin" });
// form field -> briefs column (same columns briefs_sync.py fills from the sheet)
const MAP: Record<string, string> = { name: "name", phone: "phone", channel_url: "channel", sells: "sells", cadence: "post_freq",
  need: "needs", video: "video", timestamp: "part_ts", goal: "cta", captions: "captions", graphics: "busyness", brand: "brand",
  reference: "dream_short", source: "found_us" };
const clean = (v: unknown, max = 600) => { const s = String(v ?? "").replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, "").trim(); return s ? s.slice(0, max) : null; };

Deno.serve(async (req) => {
  const o = req.headers.get("origin") || "", H = { ...cors(o), "Content-Type": "application/json" };
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors(o) });
  if (req.method !== "POST") return new Response('{"ok":false}', { status: 405, headers: H });
  if (o && !ORIGINS.has(o)) return new Response('{"ok":false,"error":"origin"}', { status: 403, headers: H });
  const raw = await req.text(); if (raw.length > 12000) return new Response('{"ok":false,"error":"too big"}', { status: 413, headers: H });
  let a: Record<string, unknown>; try { a = JSON.parse(raw); } catch { return new Response('{"ok":false,"error":"json"}', { status: 400, headers: H }); }
  if (clean(a.website)) return new Response('{"ok":true}', { headers: H });   // honeypot filled = a bot; say ok, store nothing
  const email = (clean(a.email, 200) || "").toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) return new Response('{"ok":false,"error":"email"}', { status: 400, headers: H });
  const now = new Date(); now.setMilliseconds(0);
  const { data: recent } = await sb.from("briefs").select("submitted_at").eq("email", email).gte("submitted_at", new Date(now.getTime() - 60000).toISOString()).limit(1);
  if (recent && recent.length) return new Response('{"ok":true,"dup":true}', { headers: H });
  const row: Record<string, unknown> = { email, submitted_at: now.toISOString(), synced_at: new Date().toISOString() };
  const answers: Record<string, string> = { _source: "web" };
  for (const [k, col] of Object.entries(MAP)) { const v = clean(a[k], k === "brand" || k === "reference" ? 1500 : 600); row[col] = v; if (v) answers[k] = v; }
  if (clean(a.updates)) answers.updates = clean(a.updates)!;
  row.answers = answers;
  // 12-20 Hub (/sample/ v2): keep every extra field the form sends. Own columns (briefs_sync's sheet upsert rewrites `answers`,
  // never these): src = audit|cold|social|direct (missing = old form = null); intake = the v2 extras. Never reject on them.
  const SRC = new Set(["audit", "cold", "social", "direct"]), s0 = (clean(a.src, 20) || "").toLowerCase();
  row.src = s0 ? (SRC.has(s0) ? s0 : "other") : null;
  const intake: Record<string, string> = {};
  for (const [k, v] of Object.entries(a)) {
    if (k in MAP || ["email", "website", "updates"].includes(k) || !/^[a-z][a-z0-9_]{0,30}$/.test(k) || Object.keys(intake).length >= 40) continue;
    const c = clean(v, 600); if (c) intake[k] = c;
  }
  if (s0 && !SRC.has(s0)) intake.src_raw = s0;
  row.intake = Object.keys(intake).length ? intake : null;
  let { error } = await sb.from("briefs").insert(row);
  if (error && /src|intake/.test(error.message || "")) {   // never lose an order over the extras: store the old shape
    delete row.src; delete row.intake; ({ error } = await sb.from("briefs").insert(row));
  }
  if (error) return new Response(JSON.stringify({ ok: false, error: "store" }), { status: 500, headers: H });
  const test = email.endsWith("@example.test");   // 12-20: deploy check rows; no CRM bell
  if (test) return new Response(JSON.stringify({ ok: true, test: true, src: row.src ?? null, intake: row.intake ?? null, part_ts: row.part_ts, channel: row.channel, found_us: row.found_us }), { headers: H });
  const body = [row.src ? `from ${row.src}` : "", row.post_freq ? `posts ${row.post_freq}` : "", row.needs ? `needs ${row.needs}` : "", row.sells ? `sells ${row.sells}` : "", row.phone ? "phone given" : ""].filter(Boolean).join(" · ");
  await sb.from("crm_events").insert({ kind: "form", severity: "info", title: `New brief form: ${row.name || email}`, body, lead_email: email,
    source: "brief-intake", ref: `brief:${email}:${row.submitted_at}`, actor: "brief-intake" });
  return new Response('{"ok":true}', { headers: H });
});
