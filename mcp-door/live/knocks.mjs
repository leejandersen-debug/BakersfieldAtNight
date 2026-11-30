// The lock checks: node --env-file=<file with DOOR_TOKEN> mcp-door/live/knocks.mjs <door url>
// Prints each request's status and full body. Never prints the token.
// Each refused knock (1 to 3) adds one permanent log line.
const url = process.argv[2];
const token = process.env.DOOR_TOKEN;
if (!url || !token) { console.error("usage: DOOR_TOKEN=... node knocks.mjs <url>"); process.exit(2); }

const rpc = (method, params) => JSON.stringify({ jsonrpc: "2.0", id: 1, method, params });

const mine = `Bearer ${token}`;
async function knock(label, { auth, body }) {
  const headers = { "content-type": "application/json", accept: "application/json, text/event-stream" };
  if (auth) headers.authorization = auth;
  const shownAuth = auth === undefined ? "(none)" : auth === mine ? "Bearer <door token>" : auth;
  console.log(`\n=== ${label}\nREQUEST  POST ${url}\n  Authorization: ${shownAuth}\n  ${body}`);
  const res = await fetch(url, { method: "POST", headers, body });
  const text = await res.text();
  const shown = ["content-type", "www-authenticate", "server", "x-powered-by"].map((h) => res.headers.get(h) && `${h}: ${res.headers.get(h)}`).filter(Boolean);
  console.log(`RESPONSE HTTP ${res.status}  ${shown.join("  |  ")}\n${text}`);
}

await knock("Knock 1: stranger, nothing attached, asks for the menu", { body: rpc("tools/list") });
await knock("Knock 2: stranger, a made-up token", { auth: "Bearer not-the-token-0000000000000000000000000000", body: rpc("tools/list") });
await knock("Knock 3: stranger, nothing attached, tries to read the events", { body: rpc("tools/call", { name: "read_unsorted", arguments: {} }) });
await knock("Knock 4: my token, the menu (what abilities exist?)", { auth: mine, body: rpc("tools/list") });
