import type { NextRequest } from "next/server";
import { postToDiscord } from "@/lib/discord";
import { log } from "@/lib/log";
import {
  ANSWER_WORDS,
  type Answer,
  deliveryPage,
  isPreviewer,
  NOTE_MAX,
  notFoundPage,
  type Notice,
  readDelivery,
  recordAnswer,
  recordVisit,
  TOKEN_SHAPE,
  unavailableDeliveryPage,
} from "@/lib/delivery";
import { PRACTICE_RUN } from "@/lib/handoff";
import { isOwnerVisit, OWNER_VISIT_COOKIE, readForm } from "@/lib/status-auth";

// The recipient's page: /d/<token>. The link is the pass, so there is no sign-in. It opens one
// delivery and nothing else. A link that doesn't match exactly gets the same "not found".
// It's a route handler, not a page, so it leaves out the site's layout and analytics.
//
// GET shows the page and logs one fact, decided before the line is written: Lee's own view (the
// signed-in browser), a preview (a link previewer that names itself), or opened (anyone else).
// A browser prefetching logs nothing.
// POST is the two answer buttons: a door from outside. Only from this page itself, a small form,
// one answer per delivery (a later press is a replay), and it changes nothing but one answer row
// and one log line. A Fix this note stays in the database for Lee's status page: it never goes
// in a log, in Discord or to the worker.

const MAX_ANSWER_FORM_BYTES = 8192; // a 500-character note, percent-encoded, fits

// True only for a post from this page itself. The page's Referrer-Policy is no-referrer (so the
// token never leaks), and under that policy browsers send "Origin: null" on a form post. So a null
// Origin is accepted only when the browser itself says the post came from this same site
// (Sec-Fetch-Site, which no web page can set). Any other site, or a missing Origin, is refused.
function fromThisPage(request: NextRequest): boolean {
  const site = request.headers.get("sec-fetch-site");
  const origin = request.headers.get("origin");
  const host = request.headers.get("host");
  const proto = request.headers.get("x-forwarded-proto")?.split(",")[0].trim() || "http";
  if (!host || origin === null) return false;
  if (origin === `${proto}://${host}`) return site === null || site === "same-origin";
  return origin === "null" && site === "same-origin";
}

const isPrefetch = (request: NextRequest) =>
  /prefetch|prerender/i.test(`${request.headers.get("sec-purpose") ?? ""} ${request.headers.get("purpose") ?? ""}`);

export async function GET(request: NextRequest, { params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  if (!TOKEN_SHAPE.test(token)) return notFoundPage();
  let delivery;
  try {
    delivery = await readDelivery(token);
  } catch (err) {
    // Code only, and never the token.
    log.error("delivery_read_failed", { code: (err as { code?: string }).code ?? "unknown" });
    return unavailableDeliveryPage();
  }
  if (!delivery) return notFoundPage();

  if (!isPrefetch(request)) {
    const kind = isOwnerVisit(request.cookies.get(OWNER_VISIT_COOKIE)?.value)
      ? "owner"
      : isPreviewer(request.headers.get("user-agent")) ? "preview" : "opened";
    try {
      await recordVisit(token, kind);
    } catch (err) {
      // The page still shows; the missing line is the only loss.
      log.warn("delivery_visit_not_logged", { kind, code: (err as { code?: string }).code ?? "unknown" });
    }
  }
  return deliveryPage(delivery);
}

export async function POST(request: NextRequest, { params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  if (!TOKEN_SHAPE.test(token)) return notFoundPage();

  // Read the delivery first: a wrong link gets "not found" whatever was posted.
  let delivery;
  try {
    delivery = await readDelivery(token);
  } catch (err) {
    log.error("delivery_read_failed", { code: (err as { code?: string }).code ?? "unknown" });
    return unavailableDeliveryPage();
  }
  if (!delivery) return notFoundPage();

  const refuse = (notice: Notice) => {
    const res = deliveryPage(delivery, notice);
    return new Response(res.body, { status: 400, headers: res.headers });
  };
  if (!fromThisPage(request)) return refuse("not-accepted");
  const form = await readForm(request, MAX_ANSWER_FORM_BYTES);
  const answers = form?.getAll("answer") ?? [];
  const notes = form?.getAll("note") ?? [];
  if (!form || answers.length !== 1 || !(answers[0] in ANSWER_WORDS) || notes.length > 1) return refuse("not-accepted");
  const answer = answers[0] as Answer;
  const note = answer === "fix-this" ? (notes[0] ?? "").trim() || null : null;
  if (note !== null && [...note].length > NOTE_MAX) return refuse("note-too-long");

  let result;
  try {
    result = await recordAnswer(token, answer, note);
  } catch (err) {
    log.error("delivery_answer_failed", { code: (err as { code?: string }).code ?? "unknown" });
    return unavailableDeliveryPage();
  }
  if (result.result === "not-found") return notFoundPage();
  if (result.result === "refused") {
    return refuse(result.why === "note-too-long" ? "note-too-long" : result.why === "note-missing" ? "note-missing" : "not-accepted");
  }

  if (result.result === "answered") {
    // A message to Lee in #approvals: which delivery and which button. Never the note, never the link.
    const words = ANSWER_WORDS[result.answer];
    const tail = result.answer === "fix-this" ? " A note is waiting in your Fix this queue." : "";
    await postToDiscord(
      `**${delivery.test ? "TEST delivery" : "Delivery"} #${result.delivery_id} was answered: ${words}.**${tail} It changes nothing on its own.${PRACTICE_RUN ? " (Practice run.)" : ""}`,
      { onFailure: (f) => log.warn("delivery_answer_not_announced", { delivery: result.delivery_id, reason: f.reason }) },
    );
  }

  // Show the page again with the answer that's kept.
  let fresh = delivery;
  try {
    fresh = (await readDelivery(token)) ?? delivery;
  } catch {
    // The answer is saved; the page just can't show it yet.
  }
  return deliveryPage(fresh, result.result === "answered" ? "answered" : "replay");
}
