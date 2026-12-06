// The "proposals are waiting" message, built only from numbers and fixed words: never an event's
// name, a reason or listing text. Format approved by Lee on 2026-12-05:
//
//   **Bakersfield-At-Night: 10 proposals are waiting for you** (week of Monday, Nov 30)
//   ⚠️ Event #23 flagged suspicious. Look at it first. Proposal P-19.
//   Event #1 → highlight? Proposal P-7.
//   Event #8 → flag: unclear. Proposal P-14.
//   Approve or reject: https://bakersfield-at-night.vercel.app/status
//
// Suspicious flags come first, then event-id order (review_summary() returns them in that order).
// Only proposals not announced before are listed. When others are still waiting from earlier
// messages, the header says so: "2 new proposals are waiting for you (9 waiting in total, ...)".
// Longer lists are split so each message stays under Discord's limit and ends with the link.
// Returns [{ text, ids }], so each message's proposals can be marked announced once it's accepted.

import { DISCORD_LIMIT } from "./discord.mjs";

// The status page's address, from the APP_URL setting (the app's deployed address, e.g.
// https://bakersfield-at-night.vercel.app). Only a bare address is accepted: no path, query or
// fragment, so a key can never ride along. https is required on Vercel. Returns null if unusable.
export function statusPageUrl() {
  const raw = process.env.APP_URL ?? "";
  let u;
  try { u = new URL(raw); } catch { return null; }
  const bare = u.pathname === "/" && !u.search && !u.hash && !u.username && !u.password;
  const local = u.protocol === "http:" && (u.hostname === "localhost" || u.hostname === "127.0.0.1");
  if (!bare || !(u.protocol === "https:" || (local && !process.env.VERCEL))) return null;
  return `${u.origin}/status`;
}

const PLACEMENTS = new Set(["highlight", "regular-listing", "leave-off"]);
const FLAGS = new Set(["unclear", "suspicious"]);
const id = (n) => {
  if (!Number.isSafeInteger(n) || n < 1) throw new Error("bad id in review summary");
  return n;
};

function line(p) {
  const event = id(p.event_id);
  const proposal = id(p.proposal_id);
  if (p.flag === "suspicious") return `⚠️ Event #${event} flagged suspicious. Look at it first. Proposal P-${proposal}.`;
  if (FLAGS.has(p.flag)) return `Event #${event} → flag: ${p.flag}. Proposal P-${proposal}.`;
  if (PLACEMENTS.has(p.placement)) return `Event #${event} → ${p.placement}? Proposal P-${proposal}.`;
  throw new Error("bad placement in review summary");
}

// "2026-11-30" -> "Monday, Nov 30", or null if the pending list spans more than one week.
function week(pending) {
  const dates = new Set(pending.map((p) => p.batch_date));
  if (dates.size !== 1) return null;
  const [d] = dates;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(d)) return null;
  return new Date(`${d}T12:00:00Z`).toLocaleDateString("en-US", { timeZone: "UTC", weekday: "long", month: "short", day: "numeric" });
}

// pending: the new proposals. waiting: how many are pending in all (at least pending.length).
export function reviewMessages(pending, link, waiting = pending?.length ?? 0) {
  if (!Array.isArray(pending) || pending.length === 0) return [];
  if (typeof link !== "string" || !link) throw new Error("no status page link");
  const n = pending.length;
  const total = Number.isSafeInteger(waiting) && waiting > n ? waiting : n;
  const w = week(pending);
  const notes = [total > n ? `${total} waiting in total` : "", w ? `week of ${w}` : ""].filter(Boolean).join(", ");
  const what = total > n ? `${n} new ${n === 1 ? "proposal is" : "proposals are"}` : `${n} ${n === 1 ? "proposal is" : "proposals are"}`;
  const header = `**Bakersfield-At-Night: ${what} waiting for you**${notes ? ` (${notes})` : ""}`;
  const footer = `Approve or reject: ${link}`;

  const messages = [];
  let current = [header];
  let ids = [];
  const size = (lines) => lines.join("\n").length + 1 + footer.length;
  for (const p of pending) {
    const l = line(p);
    if (size([...current, l]) > DISCORD_LIMIT) {
      messages.push({ text: [...current, footer].join("\n"), ids });
      current = [];
      ids = [];
    }
    current.push(l);
    ids.push(p.proposal_id);
  }
  messages.push({ text: [...current, footer].join("\n"), ids });
  return messages;
}
