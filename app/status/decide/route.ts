import type { NextRequest } from "next/server";
import { postToDiscord } from "@/lib/discord";
import { log } from "@/lib/log";
import { fromThisSite, keyMatches, readForm, STATUS_COOKIE } from "@/lib/status-auth";
import { decide, logNotifyFailed, type Decision } from "@/lib/status-log";
import { badRequestPage, lockedPage, PRIVATE_HEADERS, resultLine, resultPage, unavailablePage } from "@/lib/status-page";

// One Approve or Reject tap. Only a signed-in browser, posting from the status page itself, gets
// past the first line. The database decides what happens and says so; this page only reports it.
// A repeat tap (or a reload) changes nothing, and the page says that.

const MAX_ID = 9_007_199_254_740_991;

export async function POST(request: NextRequest) {
  if (!fromThisSite(request) || !keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();

  const form = await readForm(request);
  const decisions = form?.getAll("decision") ?? [];
  const proposals = form?.getAll("proposal") ?? [];
  if (decisions.length !== 1 || proposals.length !== 1) return badRequestPage();
  const decision = decisions[0];
  if (decision !== "approve" && decision !== "reject") return badRequestPage();
  if (!/^[1-9][0-9]{0,15}$/.test(proposals[0]) || Number(proposals[0]) > MAX_ID) return badRequestPage();
  const proposalId = Number(proposals[0]);

  let result;
  try {
    result = await decide(decision as Decision, proposalId);
  } catch (err) {
    // Code only: driver messages can name the database host and role.
    log.error("status_decide_failed", { code: (err as { code?: string }).code ?? "unknown" });
    return unavailablePage();
  }
  log.info("status_decided", { decision, proposal: proposalId, result: result.result });

  const { changed, text } = resultLine(result);
  let discordNote = "";
  if (changed) {
    // The confirmation goes to #approvals only after the database confirmed the change.
    let status: number | null = null;
    const posted = await postToDiscord(text, {
      onFailure: (d) => {
        status = typeof d.status === "number" ? d.status : null;
        log.warn("status_confirmation_not_sent", { reason: d.reason, status });
      },
    });
    if (posted.ok) {
      discordNote = posted.via === "discord" ? "Confirmation posted to Discord." : "Confirmation written to the local outbox file.";
    } else {
      discordNote = "The Discord confirmation didn't send (logged). The decision stands.";
      try {
        await logNotifyFailed(status);
      } catch (err) {
        log.error("status_notify_failed_not_logged", { code: (err as { code?: string }).code ?? "unknown" });
      }
    }
  }
  return resultPage(text, changed, discordNote);
}

// Nothing to show here: a signed-in browser goes back to the list.
export async function GET(request: NextRequest) {
  if (!keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();
  return new Response(null, { status: 303, headers: { ...PRIVATE_HEADERS, Location: "/status" } });
}
