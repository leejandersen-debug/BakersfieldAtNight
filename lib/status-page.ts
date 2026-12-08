import { createHash } from "node:crypto";
import type { Approval, DecisionResult, KillSwitch, KillSwitchResult, LogLine } from "@/lib/status-log";

// The status page's HTML. It has no scripts, analytics, or shared header.

const STYLE = `
:root { color-scheme: light dark; --bg: #f6f4ee; --text: #1d1b16; --muted: #66604f; --line: #d8d2c2; --green: #1d6b41; --red: #b3261e; --box: #fff; }
@media (prefers-color-scheme: dark) { :root { --bg: #161513; --text: #f4efdf; --muted: #aaa392; --line: #3a372f; --green: #4cc27f; --red: #ff6b61; --box: #22201c; } }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.5 system-ui, sans-serif; }
main { max-width: 52rem; margin: 0 auto; padding: 2rem 1rem; }
h1 { margin: 0 0 1rem; font-size: 1.6rem; }
h2 { margin: 0 0 .5rem; font-size: 1.1rem; color: var(--green); }
.code { margin: 0; color: var(--red); font: 700 1.1rem ui-monospace, monospace; }
.muted { color: var(--muted); }
.scroll { overflow-x: auto; }
table { width: 100%; border-collapse: collapse; font: 14px/1.5 ui-monospace, monospace; }
th, td { padding: .5rem .75rem .5rem 0; border-bottom: 1px solid var(--line); text-align: left; white-space: nowrap; }
th { color: var(--muted); font-weight: 600; }
tr.ignored td { color: var(--green); }
tr.page td { color: var(--red); }
.lastrun { margin: 0 0 1.5rem; font-size: 1.1rem; font-weight: 600; }
.lastrun.stale { color: var(--red); }
form { display: grid; gap: .5rem; max-width: 24rem; }
input, button { width: 100%; padding: .6rem; border: 1px solid var(--line); border-radius: 6px; font: inherit; }
input { background: var(--box); color: var(--text); }
button { background: var(--green); color: var(--bg); font-weight: 600; cursor: pointer; }
.card { margin: 0 0 1rem; padding: 1rem; border: 1px solid var(--line); border-radius: 8px; background: var(--box); }
.card p { margin: 0 0 .35rem; }
.card .what { font-size: 1.15rem; font-weight: 600; }
.actions { display: flex; gap: .75rem; margin-top: .75rem; }
.actions form { display: block; }
.actions button { width: auto; min-width: 7rem; }
button.reject { background: transparent; color: var(--text); border-color: var(--muted); }
.done { margin: 0 0 1rem; padding: 1rem; border-left: 4px solid var(--green); background: var(--box); }
.done.no { border-left-color: var(--muted); }
section { margin: 0 0 2rem; }
.switch { margin: 0 0 1.5rem; padding: 1rem; border: 2px solid var(--line); border-radius: 8px; background: var(--box); }
.switch.on { border-color: var(--red); }
.switch .state { margin: 0 0 .75rem; font-size: 1.15rem; font-weight: 700; }
.switch.on .state { color: var(--red); }
.switch form { max-width: none; }
.switch button { padding: 1.1rem; font-size: 1.25rem; letter-spacing: .02em; }
button.stop { background: var(--red); color: #fff; border-color: var(--red); }
`;

// Allows this one style block and a form that posts back here. Everything else is blocked.
const CSP = [
  "default-src 'none'",
  `style-src 'sha256-${createHash("sha256").update(STYLE, "utf8").digest("base64")}'`,
  "form-action 'self'",
  "frame-ancestors 'none'",
  "base-uri 'none'",
].join("; ");

// For every reply, including redirects. Referrer-Policy can't be no-referrer: browsers would then
// send "Origin: null" with the form, and sign-in would be refused.
export const PRIVATE_HEADERS = {
  "Cache-Control": "private, no-store",
  "Content-Security-Policy": CSP,
  "Cross-Origin-Resource-Policy": "same-origin",
  "Referrer-Policy": "same-origin",
  Vary: "Cookie",
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "X-Robots-Tag": "noindex, nofollow",
};

const ENTITIES: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const escape = (value: unknown) => String(value).replace(/[&<>"']/g, (c) => ENTITIES[c]);

const bakersfieldTime = new Intl.DateTimeFormat("en-US", {
  timeZone: "America/Los_Angeles", year: "numeric", month: "short", day: "numeric",
  hour: "numeric", minute: "2-digit", second: "2-digit",
});

function page(status: number, title: string, body: string): Response {
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title}</title>
<style>${STYLE}</style>
</head>
<body><main>
${body}
</main></body>
</html>
`;
  return new Response(html, { status, headers: { ...PRIVATE_HEADERS, "Content-Type": "text/html; charset=utf-8" } });
}

// The same page for every refusal: nothing but the way in.
export const lockedPage = () => page(401, "Not signed in", `<p class="code">401</p>
<h1>This browser is not signed in yet</h1>
<p>If you tapped a link inside Discord or another app, it may have opened that app&#39;s own browser.
Copy the link into the browser where you signed in, or sign in here.</p>
<form method="post" action="/status">
<label for="key">Your key</label>
<input id="key" name="key" type="password" required autocomplete="off" autocapitalize="off" spellcheck="false">
<button>Sign in</button>
</form>`);

export const unavailablePage = () => page(503, "Event Sorter", `<h1>Event Sorter</h1>
<p>The log isn&#39;t available right now. Try again in a few minutes.</p>`);

function row(line: LogLine): string {
  const details = [
    line.row_count === null ? "" : `${line.row_count} ${line.row_count === 1 ? "row" : "rows"}`,
    line.event_id === null ? "" : `event ${line.event_id}`,
    line.placement ?? "",
    line.flag ? `flag: ${line.flag}` : "",
    line.proposal_id == null ? "" : `P-${line.proposal_id}`,
    line.before_value == null ? "" : `${line.before_value} → ${line.after_value}`,
    line.status_code == null ? "" : `status ${line.status_code}`,
    line.refused_why ? `refused: ${line.refused_why}` : "",
    line.page_kind ? `page: ${line.page_kind}` : "",
  ].filter(Boolean).join(", ");
  const cells = [bakersfieldTime.format(new Date(line.at)), line.actor, line.action, line.target, details];
  // A repeat that changed nothing (duplicate proposal, repeat Approve or Reject) shows in green.
  const ignored = ["propose-duplicate", "approve-replay", "reject-replay"].includes(line.action);
  // A page to the alerts channel, and anything about the kill switch, shows in red.
  const paged = line.action.startsWith("page-") || line.action.includes("kill-switch");
  return `<tr${ignored ? ' class="ignored"' : paged ? ' class="page"' : ""}>${cells.map((cell) => `<td>${escape(cell)}</td>`).join("")}</tr>`;
}

// "2026-12-01" and "19:00" -> "Tue, Dec 1, 7:00 PM". Missing parts are said plainly.
function when(date: string | null, time: string | null): string {
  const day = date && /^\d{4}-\d{2}-\d{2}$/.test(date)
    ? new Date(`${date}T12:00:00Z`).toLocaleDateString("en-US", { timeZone: "UTC", weekday: "short", month: "short", day: "numeric" })
    : "no date";
  if (!time || !/^\d{2}:\d{2}$/.test(time)) return `${day}, no start time`;
  const [h, m] = time.split(":").map(Number);
  return `${day}, ${((h + 11) % 12) + 1}:${String(m).padStart(2, "0")} ${h < 12 ? "AM" : "PM"}`;
}

const proposalLabel = (a: { proposal_id?: number; event_id?: number }) => `P-${a.proposal_id} · event #${a.event_id}`;

function decisionForm(a: Approval, decision: "approve" | "reject"): string {
  return `<form method="post" action="/status/decide">
<input type="hidden" name="proposal" value="${escape(a.proposal_id)}">
<button name="decision" value="${decision}"${decision === "reject" ? ' class="reject"' : ""}>${decision === "approve" ? "Approve" : "Reject"}</button>
</form>`;
}

function card(a: Approval): string {
  const what = a.flag ? `flag: ${a.flag}` : `→ ${a.placement}?`;
  const actions = a.flag
    ? `${decisionForm(a, "reject")}</div>
<p class="muted">Flagged events can only be rejected for now. Placement buttons come later.</p>`
    : `${decisionForm(a, "approve")}${decisionForm(a, "reject")}</div>`;
  return `<article class="card">
<p class="muted">${escape(proposalLabel(a))}</p>
<p class="what">${escape(what)}</p>
<p>${escape(a.name)}</p>
<p class="muted">${escape(when(a.event_date, a.start_time))} · ${escape(a.venue ?? "no venue")}</p>
<p class="muted">Worker&#39;s reason: ${escape(a.reason)}</p>
<div class="actions">${actions}
</article>`;
}

function decidedRow(a: Approval): string {
  const cells = [`P-${a.proposal_id}`, `event #${a.event_id}`, a.flag ? `flag: ${a.flag}` : a.placement, a.status,
    a.decided_at ? bakersfieldTime.format(new Date(a.decided_at)) : ""];
  return `<tr>${cells.map((cell) => `<td>${escape(cell)}</td>`).join("")}</tr>`;
}

// A rejected event that still has no placement: Lee said no to the worker's answer, so it needs
// Lee's. Shown until it has a placement or its date has passed. No buttons yet: placement buttons
// come with the flagged-event ones in a later session.
function needsYouCard(a: Approval): string {
  return `<article class="card">
<p class="muted">${escape(proposalLabel(a))} · rejected ${a.decided_at ? escape(bakersfieldTime.format(new Date(a.decided_at))) : ""}</p>
<p class="what">You rejected: ${escape(a.flag ? `flag: ${a.flag}` : a.placement)}</p>
<p>${escape(a.name)}</p>
<p class="muted">${escape(when(a.event_date, a.start_time))} · ${escape(a.venue ?? "no venue")}</p>
<p class="muted">The worker won&#39;t propose for it again. Placing it yourself comes in a later session.</p>
</article>`;
}

function approvalsSection(approvals: Approval[]): string {
  const pending = approvals.filter((a) => a.status === "pending");
  const needsYou = approvals.filter((a) => a.status === "rejected" && a.needs_you);
  const decided = approvals.filter((a) => a.status !== "pending" && !a.needs_you);
  return `<section>
<h2>Waiting for you: ${pending.length}</h2>
${pending.length === 0 ? "<p>Nothing is waiting.</p>" : pending.map(card).join("\n")}
${needsYou.length === 0 ? "" : `<h2>Rejected, needs you: ${needsYou.length}</h2>
${needsYou.map(needsYouCard).join("\n")}`}
${decided.length === 0 ? "" : `<h2>Decided in the last 7 days</h2>
<div class="scroll"><table>
<thead><tr><th>Proposal</th><th>Event</th><th>Proposed</th><th>Decision</th><th>Bakersfield time</th></tr></thead>
<tbody>
${decided.map(decidedRow).join("\n")}
</tbody></table></div>`}
</section>`;
}

// The line for the problem nothing else can catch: a run that never started sends nothing.
// Red when the newest run is older than LAST_RUN_STALE_HOURS (26 by default: a daily run plus slack).
function staleHours(): number {
  const n = Number(process.env.LAST_RUN_STALE_HOURS);
  return Number.isFinite(n) && n > 0 && n <= 24 * 30 ? n : 26;
}

function ago(ms: number): string {
  const minutes = Math.floor(ms / 60000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 48) return `${hours} h ago`;
  return `${Math.floor(hours / 24)} days ago`;
}

export function lastRunLine(at: string | null, now = Date.now()): string {
  if (!at) return `<p class="lastrun stale">Last run: never</p>`;
  const age = now - new Date(at).getTime();
  const stale = age > staleHours() * 3600 * 1000;
  return `<p class="lastrun${stale ? " stale" : ""}">Last run: ${escape(ago(age))} (${escape(bakersfieldTime.format(new Date(at)))})${stale ? ` · overdue: more than ${staleHours()} hours` : ""}</p>`;
}

// The kill switch: one big button, first on the page. null means the switch couldn't be read; the
// worker is refused then too (the door treats an unreadable switch as on), and STOP is still offered.
export function killSwitchSection(sw: KillSwitch | null): string {
  const stopForm = `<form method="post" action="/status/kill-switch">
<button class="stop" name="state" value="on">STOP EVERYTHING</button>
</form>`;
  if (sw === null) {
    return `<section class="switch on"><p class="state">Worker: the kill switch can&#39;t be read right now, so the worker can&#39;t run.</p>
${stopForm}</section>`;
  }
  if (sw.missing) {
    return `<section class="switch on"><p class="state">Worker: STOPPED. The settings row is missing, so the worker is refused until the database is fixed.</p></section>`;
  }
  const since = sw.since ? ` since ${escape(bakersfieldTime.format(new Date(sw.since)))}` : "";
  if (sw.on) {
    return `<section class="switch on"><p class="state">Worker: STOPPED${since}. Every door call is refused. Your Approve and Reject buttons still work.</p>
<form method="post" action="/status/kill-switch">
<button name="state" value="off">Resume</button>
</form></section>`;
  }
  return `<section class="switch"><p class="state">Worker: running${since}. The kill switch is off.</p>
${stopForm}</section>`;
}

// What one tap on the switch did, in words.
export function killSwitchLine(r: KillSwitchResult): { changed: boolean; text: string } {
  const at = r.at ? ` at ${bakersfieldTime.format(new Date(r.at))}` : "";
  switch (r.result) {
    case "on":
      return { changed: true, text: `Kill switch ON${at}: worker stopped. Every door call from now on is refused.` };
    case "off":
      return { changed: true, text: `Kill switch OFF${at}: the worker can run again.` };
    case "already-on":
      return { changed: false, text: "The kill switch was already on. Nothing changed." };
    case "already-off":
      return { changed: false, text: "The kill switch was already off. Nothing changed." };
    default:
      return { changed: false, text: `Nothing changed: ${r.why ?? "the request was refused."}` };
  }
}

export const logPage = (lines: LogLine[], approvals: Approval[] = [], lastRunAt: string | null = null, sw: KillSwitch | null = null) => page(200, "Event Sorter", `<h1>Event Sorter</h1>
${killSwitchSection(sw)}
${lastRunLine(lastRunAt)}
${approvalsSection(approvals)}
<section>
<h2>Logbook (latest lines)</h2>
${lines.length === 0 ? "<p>No log lines yet.</p>" : `<div class="scroll"><table>
<thead><tr><th>Bakersfield time</th><th>Who</th><th>What</th><th>Target</th><th>Details</th></tr></thead>
<tbody>
${lines.map(row).join("\n")}
</tbody></table></div>`}
<p class="muted">Up to the 50 newest lines: what was touched, who touched it and when. Never what a record says.</p>
</section>`);

// The answer to one Approve or Reject tap: what the database actually did.
export function resultLine(r: DecisionResult): { changed: boolean; text: string } {
  switch (r.result) {
    case "approved":
      return { changed: true, text: `Proposal ${proposalLabel(r)} approved: event #${r.event_id} is now ${r.placement}.` };
    case "rejected":
      return { changed: true, text: `Proposal ${proposalLabel(r)} rejected: event #${r.event_id} stays off the list.` };
    case "already-approved":
      return { changed: false, text: `Proposal ${proposalLabel(r)} was already approved. Nothing changed. The repeat was logged.` };
    case "already-rejected":
      return { changed: false, text: `Proposal ${proposalLabel(r)} was already rejected. Nothing changed. The repeat was logged.` };
    default:
      return { changed: false, text: `Nothing changed: ${r.why ?? "the request was refused."}` };
  }
}

export const resultPage = (text: string, changed: boolean, discordNote: string) => page(200, "Event Sorter", `<h1>Event Sorter</h1>
<div class="done${changed ? "" : " no"}"><p>${escape(text)}</p>${discordNote ? `<p class="muted">${escape(discordNote)}</p>` : ""}</div>
<p><a href="/status">Back to the pending list</a></p>`);

export const badRequestPage = () => page(400, "Event Sorter", `<h1>Event Sorter</h1>
<p>That request wasn&#39;t understood. Nothing changed.</p>
<p><a href="/status">Back to the pending list</a></p>`);
