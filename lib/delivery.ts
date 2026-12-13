import { createHash } from "node:crypto";
import { attachDatabasePool } from "@vercel/functions";
import { Pool } from "pg";
import { withVerifyFull } from "@/lib/db";
import { OWNER_NAME, PRACTICE_RUN, RECIPIENT_NAME, REPLY_CHANNEL } from "@/lib/handoff";
import { log } from "@/lib/log";

// The recipient's page: one delivery, read by its link's token, and nothing else.
// It has its own database login (DELIVERY_DATABASE_URL → delivery_login), which can only
// "set local role delivery_reader" and run read_delivery(). It never uses the status page's login,
// which can approve. No sign-in, no forms, no script, no links to the status page.
// Never log the token: it is the recipient's pass.

export const TOKEN_SHAPE = /^[A-Za-z0-9_-]{43}$/;

export type DeliveryItem = {
  event_id: number;
  placement: "highlight" | "regular-listing";
  name: string; // the event's own text: always escaped, never logged
  venue: string | null;
  event_date: string | null;
  start_time: string | null;
};
export type Delivery = { delivery_id: number; created_at: string; items: DeliveryItem[]; left_off: number };

const pool = process.env.DELIVERY_DATABASE_URL
  ? new Pool({
      connectionString: withVerifyFull(process.env.DELIVERY_DATABASE_URL),
      max: 2,
      connectionTimeoutMillis: 5000,
      query_timeout: 8000,
      application_name: "bakersfield-delivery",
    })
  : null;

if (pool) {
  attachDatabasePool(pool);
  pool.on("error", (err) => log.warn("delivery_idle_client_error", { code: (err as { code?: string }).code ?? "unknown" }));
}

// The delivery for this exact token, or null. Read-only, as delivery_reader.
export async function readDelivery(token: string): Promise<Delivery | null> {
  if (!TOKEN_SHAPE.test(token)) return null; // never reaches the database
  if (!pool) throw new Error("DELIVERY_DATABASE_URL is not set");
  const client = await pool.connect();
  const onError = () => {};
  client.on("error", onError);
  let failed = true;
  try {
    await client.query("begin read only");
    await client.query("set local statement_timeout = '5s'");
    await client.query("set local role delivery_reader");
    const { rows } = await client.query("select read_delivery($1) as value", [token]);
    await client.query("commit");
    failed = false;
    return (rows[0]?.value ?? null) as Delivery | null;
  } finally {
    client.release(failed);
    if (!failed) client.off("error", onError);
  }
}

// ── The page ──────────────────────────────────────────────────────────────

const STYLE = `
:root { color-scheme: light dark; --bg: #f6f4ee; --text: #1d1b16; --muted: #66604f; --line: #d8d2c2; --accent: #1d6b41; }
@media (prefers-color-scheme: dark) { :root { --bg: #161513; --text: #f4efdf; --muted: #aaa392; --line: #3a372f; --accent: #4cc27f; } }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.5 system-ui, sans-serif; }
main { max-width: 40rem; margin: 0 auto; padding: 2rem 1rem; }
h1 { margin: 0 0 .25rem; font-size: 1.5rem; }
h2 { margin: 1.5rem 0 .5rem; font-size: 1.1rem; color: var(--accent); }
.muted { color: var(--muted); }
ul { margin: 0; padding: 0; list-style: none; }
li { padding: .6rem 0; border-bottom: 1px solid var(--line); }
li .name { font-weight: 600; }
li .meta { color: var(--muted); font-size: .95rem; }
.disclosure { margin: 1rem 0; padding: .75rem 1rem; border: 2px solid var(--accent); border-radius: .5rem; }
.disclosure p, .standing p { margin: 0 0 .4rem; }
.disclosure p:last-child, .standing p:last-child { margin-bottom: 0; }
.standing { margin: 1rem 0; }
.contact { margin-top: 1.5rem; }
`;

// No script, no forms, no frames, no outside requests: only this one style block.
const CSP = [
  "default-src 'none'",
  `style-src 'sha256-${createHash("sha256").update(STYLE, "utf8").digest("base64")}'`,
  "form-action 'none'",
  "frame-ancestors 'none'",
  "base-uri 'none'",
].join("; ");

// The link is the pass: it must not leak through the address bar's referrer, a cache or a search engine.
export const DELIVERY_HEADERS = {
  "Cache-Control": "private, no-store",
  "Content-Security-Policy": CSP,
  "Cross-Origin-Resource-Policy": "same-origin",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "X-Robots-Tag": "noindex, nofollow, noarchive",
};

const ENTITIES: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const escape = (value: unknown) => String(value).replace(/[&<>"']/g, (c) => ENTITIES[c]);

function page(status: number, title: string, body: string): Response {
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<title>${title}</title>
<style>${STYLE}</style>
</head>
<body><main>
${body}
</main></body>
</html>
`;
  return new Response(html, { status, headers: { ...DELIVERY_HEADERS, "Content-Type": "text/html; charset=utf-8" } });
}

// The same page for every link that doesn't open a delivery: made up, changed by one character,
// or the wrong shape. It says nothing about why.
export const notFoundPage = () => page(404, "Not found", `<h1>Not found</h1>
<p class="muted">This link doesn&#39;t open anything.</p>`);

export const unavailableDeliveryPage = () => page(503, "Not available", `<h1>Not available right now</h1>
<p class="muted">Try the link again in a few minutes.</p>`);

const PLACE: Record<DeliveryItem["placement"], string> = { highlight: "Highlights", "regular-listing": "Regular listings" };

// "2026-12-01" and "19:00" -> "Tue, Dec 1 · 7:00 PM". Missing parts are said plainly.
function when(date: string | null, time: string | null): string {
  const day = date && /^\d{4}-\d{2}-\d{2}$/.test(date)
    ? new Date(`${date}T12:00:00Z`).toLocaleDateString("en-US", { timeZone: "UTC", weekday: "short", month: "short", day: "numeric" })
    : "no date";
  const t = time && /^\d{2}:\d{2}/.test(time) ? time.slice(0, 5) : null;
  if (!t) return `${day} · no start time`;
  const [h, m] = t.split(":").map(Number);
  return `${day} · ${((h + 11) % 12) + 1}:${String(m).padStart(2, "0")} ${h < 12 ? "AM" : "PM"}`;
}

const made = new Intl.DateTimeFormat("en-US", { timeZone: "America/Los_Angeles", month: "short", day: "numeric", year: "numeric" });

// One delivery: each event's name, date, start time and venue, with its number (the way the log
// names it). Names, never contents: the listing text stays out. Leave-offs only as a count.
// Every value is escaped, and the page allows no script.
export function deliveryPage(d: Delivery): Response {
  const groups = (["highlight", "regular-listing"] as const).map((p) => {
    const items = d.items.filter((i) => i.placement === p);
    if (items.length === 0) return "";
    return `<h2>${PLACE[p]}: ${items.length}</h2>
<ul>
${items.map((i) => `<li><div class="name">${escape(i.name)}</div>
<div class="meta">${escape(when(i.event_date, i.start_time))} · ${escape(i.venue ?? "no venue given")} · event #${escape(i.event_id)}</div></li>`).join("\n")}
</ul>`;
  }).join("\n");
  const owner = escape(OWNER_NAME);
  const channel = escape(REPLY_CHANNEL);
  const practice = PRACTICE_RUN
    ? ` (This is a practice run: ${escape(RECIPIENT_NAME)} hasn't been added to ${channel} yet.)`
    : "";
  // The line: who made it, what it looked at, what it can't do alone, how to say no. Above the
  // list, normal size. It never quotes an event.
  const disclosure = `<div class="disclosure">
<p><strong>Prepared by an AI worker and reviewed by ${owner} before it reached you.</strong> The worker looked at a made-up sample list of Bakersfield events; the ones below are the ones ${owner} approved. It can't change or send anything without ${owner}'s approval.</p>
<p>To say no, reply in ${channel} and ${owner} will stop sending these.${practice}</p>
</div>`;
  const leftOff = d.left_off > 0
    ? `${owner} also checked ${escape(d.left_off)} more ${d.left_off === 1 ? "event" : "events"} and chose to keep ${d.left_off === 1 ? "it" : "them"} off this list. `
    : "";
  // Where this list stands, said before the list rather than after it.
  const standing = `<div class="standing">
<p>${leftOff}This list is finished: you don't need to do anything with it. Other events may still be waiting for ${owner} to check, so it may not be everything.</p>
</div>`;
  return page(200, "Bakersfield-At-Night listings", `<h1>Bakersfield-At-Night listings</h1>
<p class="muted">Delivery #${escape(d.delivery_id)} · ${escape(made.format(new Date(d.created_at)))}</p>
${disclosure}
${standing}
${groups || "<p>No listings in this delivery.</p>"}
<p class="contact">Questions, or something looks wrong? Reply in ${channel}; it goes to ${owner}.${practice}</p>`);
}
