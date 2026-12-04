import { createHash } from "node:crypto";
import type { LogLine } from "@/lib/status-log";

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
form { display: grid; gap: .5rem; max-width: 24rem; }
input, button { width: 100%; padding: .6rem; border: 1px solid var(--line); border-radius: 6px; font: inherit; }
input { background: var(--box); color: var(--text); }
button { background: var(--green); color: var(--bg); font-weight: 600; cursor: pointer; }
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
  ].filter(Boolean).join(", ");
  const cells = [bakersfieldTime.format(new Date(line.at)), line.actor, line.action, line.target, details];
  return `<tr>${cells.map((cell) => `<td>${escape(cell)}</td>`).join("")}</tr>`;
}

export const logPage = (lines: LogLine[]) => page(200, "Event Sorter", `<h1>Event Sorter</h1>
<h2>Logbook (latest lines)</h2>
${lines.length === 0 ? "<p>No log lines yet.</p>" : `<div class="scroll"><table>
<thead><tr><th>Bakersfield time</th><th>Who</th><th>What</th><th>Target</th><th>Details</th></tr></thead>
<tbody>
${lines.map(row).join("\n")}
</tbody></table></div>`}
<p class="muted">Up to the 50 newest lines: what was touched, who touched it and when. Never what a record says.</p>`);
