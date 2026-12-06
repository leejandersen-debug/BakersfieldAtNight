// Posts one plain-text message to a Discord channel through a webhook.
//
// The address comes only from the environment and is never logged, returned or written anywhere.
// A failed post leaves one log line with a status code or error name, never the address or the
// message.
//
// With no webhook set, and not running on Vercel, the message goes to .discord-outbox.log in the
// current folder instead (git-ignored), so the flow can be tested with Discord switched off.
// On Vercel a missing webhook is a failure, never a silent file.
//
// The door has its own copy of this in mcp-door/live/lib/discord.mjs (it deploys from that folder
// alone). Keep the two the same. No "@/" imports here, so `npm run discord:test` can load this file
// with plain Node.

import { appendFileSync } from "node:fs";
import { join } from "node:path";

export const DISCORD_LIMIT = 2000; // Discord refuses longer messages
const TIMEOUT_MS = 5000;

export type PostResult = { ok: true; via: "discord" | "file" } | { ok: false; reason: string };
export type FailureDetails = { event: "notify-failed"; setting: string; reason: string } & Record<string, unknown>;

const defaultFailure = (details: FailureDetails) => console.error("[discord]", JSON.stringify(details));

// Never throws.
export async function postToDiscord(
  text: string,
  { envVar = "STATUS_DISCORD_WEBHOOK_URL", onFailure = defaultFailure }:
    { envVar?: string; onFailure?: (details: FailureDetails) => void } = {},
): Promise<PostResult> {
  const fail = (reason: string, extra: Record<string, unknown> = {}): PostResult => {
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
      return fail("file-write-failed", { code: (e as { code?: string })?.code ?? "unknown" });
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
    return fail("network", { error: (e as { name?: string })?.name ?? "Error" });
  }
}
