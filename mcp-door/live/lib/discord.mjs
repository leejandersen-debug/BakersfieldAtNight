// Posts one plain-text message to a Discord channel through a webhook.
//
// The address comes only from the environment (DISCORD_WEBHOOK_URL by default) and is never
// logged, returned or written anywhere. A failed post leaves one log line with a status code or
// error name, never the address or the message.
//
// With no webhook set, and not running on Vercel, the message goes to .discord-outbox.log in the
// current folder instead (git-ignored), so the flow can be tested with Discord switched off.
// On Vercel a missing webhook is a failure, never a silent file.
//
// The app has its own copy of this in lib/discord.ts (the door deploys from this folder alone).
// Keep the two the same.

import { appendFileSync } from "node:fs";
import { join } from "node:path";

export const DISCORD_LIMIT = 2000; // Discord refuses longer messages
const TIMEOUT_MS = 5000;

const defaultFailure = (details) => console.error("[discord]", JSON.stringify(details));

// Returns { ok: true, via: "discord" | "file" } or { ok: false, reason }.
// Never throws.
export async function postToDiscord(text, { envVar = "DISCORD_WEBHOOK_URL", onFailure = defaultFailure } = {}) {
  const fail = (reason, extra = {}) => {
    onFailure({ event: "notify-failed", setting: envVar, reason, ...extra });
    return { ok: false, reason };
  };
  if (typeof text !== "string" || text.trim() === "") return fail("empty-message");
  if (text.length > DISCORD_LIMIT) return fail("too-long", { length: text.length });

  const url = process.env[envVar];
  if (!url) {
    if (process.env.VERCEL) return fail("not-set");
    try {
      appendFileSync(join(process.cwd(), ".discord-outbox.log"),
        `--- ${new Date().toISOString()} (${envVar} not set)\n${text}\n`);
      return { ok: true, via: "file" };
    } catch (e) {
      return fail("file-write-failed", { code: e?.code ?? "unknown" });
    }
  }

  try {
    const res = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      // No @everyone, @here, user or role pings, whatever the text says.
      body: JSON.stringify({ content: text, allowed_mentions: { parse: [] } }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!res.ok) return fail("http", { status: res.status });
    return { ok: true, via: "discord" };
  } catch (e) {
    // Only the error's name: a fetch error's message or cause can include the address.
    return fail("network", { error: e?.name ?? "Error" });
  }
}
