// email-tap (Workshop 11-30). Records a one-tap answer ("Love it, what's next?" / "Send me prices" / "Book a Growth Plan
// Call") from a designed delivery email. The email links to bejucreative.digital/t/?k=<token>&c=<choice>; that page POSTs
// here, so link scanners that only fetch the page do not count as a tap. It ONLY writes email_taps; it never sends email.
// hot/reply_watch.py turns new taps into TAP lines for Autopilot, which replies in the lead's own thread.
// Answers {first, owner} (+ lead for "call", to prefill cal.com). Deploy with --no-verify-jwt (a lead has no JWT).
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const CHOICES = new Set(["love", "prices", "call"]);
const CORS = {
  "Access-Control-Allow-Origin": "https://bejucreative.digital",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "content-type",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, "content-type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  let b: { t?: unknown; c?: unknown };
  try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
  const t = String(b?.t ?? ""), c = String(b?.c ?? "");
  if (!/^[0-9a-f]{24}$/.test(t) || !CHOICES.has(c)) return json({ error: "bad" }, 400);
  const { data: link, error } = await sb.from("email_links").select("lead,owner,first").eq("token", t).maybeSingle();
  if (error) return json({ error: "db" }, 500);
  if (!link) return json({ error: "unknown" }, 404);
  const ins = await sb.from("email_taps").upsert(
    { token: t, choice: c, ua: (req.headers.get("user-agent") || "").slice(0, 200) },
    { onConflict: "token,choice", ignoreDuplicates: true },
  );
  if (ins.error) return json({ error: "db" }, 500);
  return json({ first: link.first, owner: link.owner, ...(c === "call" ? { lead: link.lead } : {}) });
});
