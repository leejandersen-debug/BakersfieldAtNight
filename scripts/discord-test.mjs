// npm run discord:test              one test message through each posting function:
//                                   the door's (DISCORD_WEBHOOK_URL) and the app's (STATUS_DISCORD_WEBHOOK_URL)
// npm run discord:test -- --outbox  the same with both webhooks unset, so the messages go to
//                                   .discord-outbox.log instead of Discord
// npm run discord:test -- --broken  the same with an unreachable address, to see the failure log line
//
// Reads .env.development.local (the test webhooks, which post to #approvals-test).
// Never prints an address.

import { postToDiscord as doorPost } from "../mcp-door/live/lib/discord.mjs";
import { postToDiscord as appPost } from "../lib/discord.ts";

const mode = process.argv[2] ?? "";
if (!["", "--outbox", "--broken"].includes(mode)) {
  console.error("usage: npm run discord:test [-- --outbox | --broken]");
  process.exit(2);
}
const VARS = ["DISCORD_WEBHOOK_URL", "STATUS_DISCORD_WEBHOOK_URL"];
if (mode === "--outbox") for (const v of VARS) delete process.env[v];
if (mode === "--broken") for (const v of VARS) process.env[v] = "https://webhook.invalid/not-a-real-webhook";

const when = new Date().toLocaleString("en-US", { timeZone: "America/Los_Angeles" });
const results = [
  ["door", await doorPost(`Test from the door's posting function (${when}). Nothing to approve.`)],
  ["app ", await appPost(`Test from the status page's posting function (${when}). Nothing to approve.`)],
];
for (const [who, r] of results) console.log(who, r.ok ? `sent via ${r.via}` : `FAILED (${r.reason})`);
process.exit(results.every(([, r]) => r.ok) ? 0 : 1);
