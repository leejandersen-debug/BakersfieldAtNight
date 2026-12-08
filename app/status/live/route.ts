import type { NextRequest } from "next/server";
import { log } from "@/lib/log";
import { keyMatches, STATUS_COOKIE } from "@/lib/status-auth";
import { liveSnapshot } from "@/lib/status-log";
import { liveUpdate, PRIVATE_HEADERS } from "@/lib/status-page";

// What the signed-in status page asks for every half second: log lines newer than ?after=<id>, the
// switch and last-run lines, and how many proposals are waiting. Same lock as the page (the key
// cookie), read-only, and only for this site's own page: a request another site's page makes is
// refused before anything is read. Changes nothing and writes no log line.

const MAX_ID = 9_007_199_254_740_991;
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...PRIVATE_HEADERS, "Content-Type": "application/json" } });

export async function GET(request: NextRequest) {
  const site = request.headers.get("sec-fetch-site");
  if (site !== null && site !== "same-origin") return json(401, { error: "unauthorized" });
  if (!keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return json(401, { error: "unauthorized" });

  const raw = request.nextUrl.searchParams.get("after") ?? "0";
  if (!/^(0|[1-9][0-9]{0,15})$/.test(raw) || Number(raw) > MAX_ID) return json(400, { error: "bad request" });
  const after = Number(raw);

  try {
    // One read, one round trip. If any part fails, the page says live updates are paused.
    const snap = await liveSnapshot();
    return json(200, liveUpdate(snap.lines, after, Number(snap.pending), snap.last_run, snap.switch));
  } catch (err) {
    // Code only: driver messages can name the database host and role.
    log.error("status_live_unavailable", { code: (err as { code?: string }).code ?? "unknown" });
    return json(503, { error: "unavailable" });
  }
}
