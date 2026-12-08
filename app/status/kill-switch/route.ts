import type { NextRequest } from "next/server";
import { postToDiscord } from "@/lib/discord";
import { log } from "@/lib/log";
import { fromThisSite, keyMatches, readForm, STATUS_COOKIE } from "@/lib/status-auth";
import { logNotifyFailed, setKillSwitch } from "@/lib/status-log";
import { badRequestPage, killSwitchLine, lockedPage, PRIVATE_HEADERS, resultPage, unavailablePage } from "@/lib/status-page";

// One tap on the kill switch: STOP EVERYTHING (state=on) or Resume (state=off). Same lock as
// Approve and Reject: a signed-in browser, posting from the status page itself. The database waits
// for any worker call already inside it, flips the switch and logs it; this page reports what it did
// and posts one line to #approvals, so there's a record of each flip outside the database.

export async function POST(request: NextRequest) {
  if (!fromThisSite(request) || !keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();

  const states = (await readForm(request))?.getAll("state") ?? [];
  if (states.length !== 1 || (states[0] !== "on" && states[0] !== "off")) return badRequestPage();
  const on = states[0] === "on";

  let result;
  try {
    result = await setKillSwitch(on);
  } catch (err) {
    // Code only: driver messages can name the database host and role.
    log.error("status_kill_switch_failed", { code: (err as { code?: string }).code ?? "unknown", on });
    return unavailablePage();
  }
  log.info("status_kill_switch", { on, result: result.result });

  const { changed, text } = killSwitchLine(result);
  let discordNote = "";
  if (changed) {
    // Posted only after the database confirmed the flip. The switch works whether or not this sends.
    let status: number | null = null;
    const posted = await postToDiscord(on ? "Kill switch ON: worker stopped" : "Kill switch OFF: worker can run", {
      onFailure: (d) => {
        status = typeof d.status === "number" ? d.status : null;
        log.warn("status_kill_switch_post_not_sent", { reason: d.reason, status });
      },
    });
    if (posted.ok) {
      discordNote = posted.via === "discord" ? "Posted to Discord." : "Written to the local outbox file.";
    } else {
      discordNote = "The Discord line didn't send (logged). The switch is set anyway.";
      try {
        await logNotifyFailed(status);
      } catch (err) {
        log.error("status_notify_failed_not_logged", { code: (err as { code?: string }).code ?? "unknown" });
      }
    }
  }
  return resultPage(text, changed, discordNote);
}

// Nothing to show here: a signed-in browser goes back to the status page.
export async function GET(request: NextRequest) {
  if (!keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();
  return new Response(null, { status: 303, headers: { ...PRIVATE_HEADERS, Location: "/status" } });
}
