// deno test supabase/functions/push-send/route_test.ts
import { pickSubs } from "./route.ts";

const S = (id: number, founder: string | null) => ({ id, founder });
const subs = [S(1, "Benas"), S(2, "Benas"), S(3, "Simas"), S(4, null)];
const ids = (r: { subs: { id: number }[] }) => r.subs.map((s) => s.id);
const eq = (a: unknown, b: unknown, m: string) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: got ${JSON.stringify(a)}, want ${JSON.stringify(b)}`); };

Deno.test("target null: all devices minus the active founder's", () => {
  eq(ids(pickSubs(subs, "approval", null, [])), [1, 2, 3, 4], "nobody active");
  eq(ids(pickSubs(subs, "approval", null, ["Benas"])), [3, 4], "Benas active");
  eq(ids(pickSubs(subs, "reply", undefined, ["benas", "SIMAS"])), [4], "both active (case-insensitive), nameless device stays");
});
Deno.test("target null: everyone active -> empty with the old reason", () => {
  const r = pickSubs([S(1, "Benas")], "approval", null, ["Benas"]);
  eq(ids(r), [], "no devices"); eq(r.reason, "founder active in chat (Benas)", "reason");
});
Deno.test("target Simas: only Simas's devices", () => {
  eq(ids(pickSubs(subs, "approval", "Simas", [])), [3], "Simas only");
  eq(ids(pickSubs(subs, "approval", "Benas", ["Simas"])), [1, 2], "the other founder being active does not matter");
});
Deno.test("money goes to every device even if a target is set and the founder is active", () => {
  eq(ids(pickSubs(subs, "money", "Simas", ["Simas", "Benas"])), [1, 2, 3, 4], "money");
  eq(ids(pickSubs(subs, "money", null, ["Benas"])), [1, 2, 3, 4], "money, untargeted, Benas active");
});
Deno.test("target founder active in chat: empty with a clear reason", () => {
  const r = pickSubs(subs, "approval", "Simas", ["Simas"]);
  eq(ids(r), [], "no devices"); eq(r.reason, "routed to Simas: active in chat", "reason");
});
Deno.test("target with no device: clear reason", () => {
  const r = pickSubs([S(1, "Benas"), S(4, null)], "approval", "Simas", []);
  eq(ids(r), [], "no devices"); eq(r.reason, "routed to Simas: no device", "reason");
  eq(pickSubs([], "approval", "Benas", []).reason, "routed to Benas: no device", "no subs at all");
});
Deno.test("case-insensitive match on the device's founder name", () => {
  eq(ids(pickSubs([S(1, "simas"), S(2, "SIMAS "), S(3, "Benas")], "approval", "Simas", [])), [1, 2], "simas / SIMAS");
  eq(ids(pickSubs([S(1, "Simas")], "approval", "simas", [])), [1], "target lower case");
});
Deno.test("devices with founder null only get untargeted rows", () => {
  eq(ids(pickSubs([S(4, null)], "approval", "Benas", [])), [], "routed row: not delivered");
  eq(ids(pickSubs([S(4, null)], "approval", null, ["Benas"])), [4], "untargeted row: delivered");
});
Deno.test("no devices for an untargeted row", () => {
  eq(pickSubs([], "approval", null, []).reason, "no device has this event on", "reason");
});
