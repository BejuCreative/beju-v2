// push-send routing (Benas's Claude, 2026-11-27; needs crm_push3.sql). Pure and import-free so `deno test` can run it:
// "route pushes only to the founder who must act".
//   target = push_outbox.founder: 'Benas' | 'Simas' | null (null = every device).
//   active = founders who wrote in the Claude chat in the last 15 min (the 15-minute rule; founder_presence).
// Rules:
//   * money ALWAYS goes to every device, whatever the target and whatever the chat state.
//   * target null  -> every device except those of a founder who is active in chat. A device with no founder name is never skipped.
//   * target set   -> only that founder's devices (case-insensitive), minus them if that founder is active in chat.
//                     A device with founder null never receives a routed row (it only gets untargeted ones).
// Returns the devices to send to, or an empty list with the reason that goes into push_outbox.detail.
export type RouteSub = { founder?: string | null };
const lc = (s: string | null | undefined) => (s ?? "").trim().toLowerCase();

export function pickSubs<T extends RouteSub>(subs: T[], event: string, target: string | null | undefined, active: Iterable<string>): { subs: T[]; reason?: string } {
  if (event === "money") return subs.length ? { subs } : { subs: [], reason: "no device has this event on" };
  const names = [...active], act = new Set(names.map(lc));
  const t = lc(target);
  if (!t) {
    if (!subs.length) return { subs: [], reason: "no device has this event on" };
    const left = subs.filter((s) => !(lc(s.founder) && act.has(lc(s.founder))));
    return left.length ? { subs: left } : { subs: [], reason: `founder active in chat (${names.join(", ")})` };
  }
  const mine = subs.filter((s) => lc(s.founder) === t);
  if (!mine.length) return { subs: [], reason: `routed to ${target}: no device` };
  if (act.has(t)) return { subs: [], reason: `routed to ${target}: active in chat` };
  return { subs: mine };
}
