import type { NextRequest } from "next/server";
import { log } from "@/lib/log";
import { fromThisSite, keyFromForm, keyMatches, signInCookie, STATUS_COOKIE } from "@/lib/status-auth";
import { approvalsList, deliveriesInfo, killSwitch, lastRun, latestLogLines } from "@/lib/status-log";
import { lockedPage, logPage, PRIVATE_HEADERS, unavailablePage } from "@/lib/status-page";

// The private status page. It's a route handler, not a page, so it can return a real 401 and
// leaves out the site's layout and analytics. The key is checked before anything else happens.

export async function GET(request: NextRequest) {
  if (!keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();
  try {
    // A switch that can't be read still shows the page, with STOP offered (and the worker refused).
    const sw = killSwitch().catch((err) => {
      log.error("status_kill_switch_unreadable", { code: (err as { code?: string }).code ?? "unknown" });
      return null;
    });
    // Deliveries that can't be read leave the rest of the page working.
    const deliveries = deliveriesInfo().catch((err) => {
      log.error("status_deliveries_unreadable", { code: (err as { code?: string }).code ?? "unknown" });
      return null;
    });
    const [lines, approvals, lastRunAt] = await Promise.all([latestLogLines(), approvalsList(), lastRun()]);
    return logPage(lines, approvals, lastRunAt, await sw, await deliveries);
  } catch (err) {
    // Code only: driver messages can name the database host and role.
    log.error("status_log_unavailable", { code: (err as { code?: string }).code ?? "unknown" });
    return unavailablePage();
  }
}

// Sign in. The key comes in the form, never in the web address.
export async function POST(request: NextRequest) {
  if (!fromThisSite(request)) return lockedPage();
  const key = await keyFromForm(request);
  if (key === null || !keyMatches(key)) return lockedPage();
  return new Response(null, {
    status: 303,
    headers: { ...PRIVATE_HEADERS, Location: "/status", "Set-Cookie": signInCookie(key) },
  });
}
