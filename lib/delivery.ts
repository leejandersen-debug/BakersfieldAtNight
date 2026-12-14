import { createHash } from "node:crypto";
import { attachDatabasePool } from "@vercel/functions";
import { Pool } from "pg";
import { withVerifyFull } from "@/lib/db";
import { OWNER_NAME, PRACTICE_RUN, RECIPIENT_NAME, REPLY_CHANNEL } from "@/lib/handoff";
import { log } from "@/lib/log";

// The recipient's page: one delivery, read by its link's token, and nothing else.
// It has its own database login (DELIVERY_DATABASE_URL → delivery_login), which can only
// "set local role delivery_reader" and run read_delivery(), record_delivery_visit() and
// record_delivery_answer(). It never uses the status page's login, which can approve.
// No sign-in, no script, no links to the status page. Its only forms are the two answer buttons,
// which post back to the same link and change nothing but one answer row and one log line.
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
export type Answer = "looks-right" | "fix-this";
export type Delivery = {
  delivery_id: number;
  created_at: string;
  items: DeliveryItem[];
  left_off: number;
  answer?: { answer: Answer; answered_at: string } | null; // missing until migration eighteen has run
  test?: boolean; // missing until migration nineteen has run
};
export type VisitKind = "opened" | "preview" | "owner";
export type AnswerResult =
  | { result: "answered" | "replay"; delivery_id: number; answer: Answer; answered_at: string }
  | { result: "not-found" }
  | { result: "refused"; why: string };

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

// Runs one statement as delivery_reader and returns its first row's value.
async function asReader<T>(readOnly: boolean, sql: string, values: unknown[]): Promise<T> {
  if (!pool) throw new Error("DELIVERY_DATABASE_URL is not set");
  const client = await pool.connect();
  const onError = () => {};
  client.on("error", onError);
  let failed = true;
  try {
    await client.query(readOnly ? "begin read only" : "begin");
    await client.query("set local statement_timeout = '5s'");
    await client.query("set local role delivery_reader");
    const { rows } = await client.query(sql, values);
    const done = await client.query("commit");
    // Postgres answers a commit with ROLLBACK, not an error, if the transaction had failed.
    if (done.command !== "COMMIT") throw new Error("the commit was not confirmed");
    failed = false;
    return (rows[0]?.value ?? null) as T;
  } finally {
    client.release(failed);
    if (!failed) client.off("error", onError);
  }
}

// The delivery for this exact token, or null. Read-only, as delivery_reader.
export async function readDelivery(token: string): Promise<Delivery | null> {
  if (!TOKEN_SHAPE.test(token)) return null; // never reaches the database
  return asReader<Delivery | null>(true, "select read_delivery($1) as value", [token]);
}

// One load of the page: an open, or a link previewer. At most one line of each kind per delivery
// per minute (the database decides).
export async function recordVisit(token: string, kind: VisitKind): Promise<void> {
  if (!TOKEN_SHAPE.test(token)) return;
  await asReader<unknown>(false, "select record_delivery_visit($1, $2) as value", [token, kind]);
}

// Looks right or Fix this. The first answer is kept; a later press is a replay that changes nothing.
export async function recordAnswer(token: string, answer: Answer, note: string | null): Promise<AnswerResult> {
  if (!TOKEN_SHAPE.test(token)) return { result: "not-found" };
  return asReader<AnswerResult>(false, "select record_delivery_answer($1, $2, $3) as value", [token, answer, note]);
}

// Link previewers name themselves when they ask for a page. A load from one of these is logged
// as a preview, never as an open. So is a load with no user agent at all (no browser sends none).
// Anything else that loads the page counts as opened: a hint, not proof.
const PREVIEWERS = /discordbot|slackbot|slack-imgproxy|twitterbot|facebookexternalhit|whatsapp|telegrambot|linkedinbot|skypeuripreview|microsoftpreview|applebot|redditbot|embedly|iframely|mastodon|bluesky|cardyb|googlebot|bingbot|bingpreview|duckduckbot/i;
export const isPreviewer = (userAgent: string | null) => !userAgent || PREVIEWERS.test(userAgent);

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
.answer { margin: 1.5rem 0 0; padding: .75rem 1rem; border: 1px solid var(--line); border-radius: .5rem; }
.answer h2 { margin-top: 0; }
.answer form { margin: .5rem 0; }
.answer label { display: block; margin: .5rem 0 .25rem; }
.answer textarea { width: 100%; min-height: 5rem; font: inherit; padding: .4rem; border: 1px solid var(--line); border-radius: .3rem; background: var(--bg); color: var(--text); }
.answer button { font: inherit; padding: .45rem 1rem; border-radius: .4rem; border: 2px solid var(--accent); background: var(--bg); color: var(--text); cursor: pointer; }
.answer button.yes { background: var(--accent); color: var(--bg); }
.answer summary { display: inline-block; cursor: pointer; padding: .45rem 1rem; border-radius: .4rem; border: 2px solid var(--accent); }
.answer details[open] summary { margin-bottom: .25rem; }
.notice { padding: .6rem 1rem; border-left: 4px solid var(--accent); margin: 1rem 0; }
`;

// No script, no frames, no images, no outside requests: only this one style block. Forms may post
// to this site only (the two answer buttons post back to the same link).
const CSP = [
  "default-src 'none'",
  `style-src 'sha256-${createHash("sha256").update(STYLE, "utf8").digest("base64")}'`,
  "form-action 'self'",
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
const answeredAt = new Intl.DateTimeFormat("en-US", { timeZone: "America/Los_Angeles", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
export const ANSWER_WORDS: Record<Answer, string> = { "looks-right": "Looks right", "fix-this": "Fix this" };
export const NOTE_MAX = 500;

// What the page says right after a button press. Fixed words only: never the note.
export type Notice = "answered" | "replay" | "note-too-long" | "note-missing" | "not-accepted";

// One delivery: each event's name, date, start time and venue, with its number (the way the log
// names it). Names, never contents: the listing text stays out. Leave-offs only as a count.
// Every value is escaped, and the page allows no script.
export function deliveryPage(d: Delivery, notice: Notice | null = null): Response {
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
<p><strong>Prepared by an AI worker and reviewed by ${owner} before it reached you.</strong> The worker looked at a made-up sample list of Bakersfield events; the ones below are the ones ${owner} approved. It can't change anything without ${owner}'s approval, and your answer below changes nothing on its own.</p>
<p>To say no, press Fix this below, or reply in ${channel}, and ${owner} will stop sending these.${practice}</p>
</div>`;
  const leftOff = d.left_off > 0
    ? `${owner} also checked ${escape(d.left_off)} more ${d.left_off === 1 ? "event" : "events"} and chose to keep ${d.left_off === 1 ? "it" : "them"} off this list. `
    : "";
  // Where this list stands, said before the list rather than after it.
  const standing = `<div class="standing">
<p>${leftOff}This list is finished: you don't have to do anything with it. Other events may still be waiting for ${owner} to check, so it may not be everything.</p>
</div>`;
  const NOTICES: Record<Notice, string> = {
    answered: `Thank you: your answer is in, and ${owner} will see it.`,
    replay: `You had already answered this list, so nothing changed.`,
    "note-too-long": `Nothing was saved: the note is longer than ${NOTE_MAX} characters.`,
    "note-missing": `Nothing was saved: Fix this needs a few words about what should change.`,
    "not-accepted": `Nothing was saved: that answer wasn't accepted. Try the buttons on this page again.`,
  };
  // The two answer buttons, or the answer already given. They post back to this same link.
  const kept = d.answer ?? null;
  const buttons = `<form method="post"><button class="yes" name="answer" value="looks-right">Looks right</button></form>
<details${notice === "note-missing" || notice === "note-too-long" ? " open" : ""}>
<summary>Fix this</summary>
<form method="post">
<label for="note">What should change? (up to ${NOTE_MAX} characters)</label>
<textarea id="note" name="note" maxlength="${NOTE_MAX}" required></textarea>
<button name="answer" value="fix-this">Send Fix this</button>
</form>
</details>`;
  const refusal = notice && notice !== "answered" && notice !== "replay" ? `<p class="notice">${NOTICES[notice]}</p>` : "";
  // The first answer stands. The buttons stay, so a second press can happen, and it changes nothing.
  const answer = kept
    ? `<section class="answer"><h2>Your answer</h2>
<p>You answered <strong>${escape(ANSWER_WORDS[kept.answer] ?? kept.answer)}</strong> on ${escape(answeredAt.format(new Date(kept.answered_at)))}. It changes nothing on its own: ${owner} sees it and decides what happens next.</p>
<p class="muted">Your first answer stands. Pressing again is recorded but changes nothing.</p>
${buttons}
</section>`
    : `<section class="answer"><h2>Does this list look right?</h2>
${refusal}
<p>Your answer goes to ${owner}. It changes nothing on its own.</p>
${buttons}
</section>`;
  const top = notice ? `<p class="notice">${NOTICES[notice]}</p>` : "";
  // A test delivery says so first: someone is trying out the page, not sending a real list.
  const testBanner = d.test ? `<p class="notice"><strong>Test delivery.</strong> ${owner} is trying out this page; it isn't a real list for you.</p>` : "";
  return page(200, "Bakersfield-At-Night listings", `<h1>Bakersfield-At-Night listings</h1>
<p class="muted">${d.test ? "Test delivery" : "Delivery"} #${escape(d.delivery_id)} · ${escape(made.format(new Date(d.created_at)))}</p>
${testBanner}
${top}
${disclosure}
${standing}
${groups || "<p>No listings in this delivery.</p>"}
${answer}
<p class="contact">Questions, or something looks wrong? Reply in ${channel}; it goes to ${owner}.${practice}</p>`);
}
