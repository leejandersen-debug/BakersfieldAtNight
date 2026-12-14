import type { NextRequest } from "next/server";
import { postToDiscord } from "@/lib/discord";
import { OWNER_NAME, PRACTICE_RUN, RECIPIENT_NAME } from "@/lib/handoff";
import { log } from "@/lib/log";
import { fromThisSite, keyMatches, readForm, STATUS_COOKIE } from "@/lib/status-auth";
import { deliveriesInfo, logNotifyFailed, makeDelivery, markDeliverySent, type SentTo } from "@/lib/status-log";
import { badRequestPage, deliveryResultLine, lockedPage, PRIVATE_HEADERS, resultPage, unavailablePage } from "@/lib/status-page";

// The three delivery buttons on the status page. Same lock as Approve and Reject: a signed-in
// browser, posting from the status page itself.
//   make: gather everything approved since the last delivery (never anything marked test).
//   post: post the delivery's link to the recipient's channel (DELIVERY_WEBHOOK_URL), then log
//         delivery-sent, dry run, #maria-delivery (or local-outbox when no webhook is set locally).
//   mark: for a link sent by hand to Lee's own inbox: log delivery-sent, dry run, own-inbox.
// Every send is a dry run: nothing reaches a real person yet, and the log says so.

const MAX_ID = 9_007_199_254_740_991;

export async function POST(request: NextRequest) {
  if (!fromThisSite(request) || !keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();

  const form = await readForm(request);
  const actions = form?.getAll("action") ?? [];
  if (actions.length !== 1 || !["make", "make-test", "post", "mark"].includes(actions[0])) return badRequestPage();
  const action = actions[0] as "make" | "make-test" | "post" | "mark";

  try {
    if (action === "make" || action === "make-test") {
      const r = await makeDelivery(action === "make-test");
      log.info("status_delivery_made", { result: r.result, ...(r.result === "made" ? { delivery: r.delivery_id, count: r.count } : {}) });
      const { changed, text } = deliveryResultLine(r);
      return resultPage(text, changed, "");
    }

    const ids = form?.getAll("delivery") ?? [];
    if (ids.length !== 1 || !/^[1-9][0-9]{0,15}$/.test(ids[0]) || Number(ids[0]) > MAX_ID) return badRequestPage();
    const deliveryId = Number(ids[0]);

    if (action === "mark") {
      const r = await markDeliverySent(deliveryId, "own-inbox");
      log.info("status_delivery_marked", { delivery: deliveryId, result: r.result });
      return resultPage(r.result === "logged"
        ? `Delivery #${deliveryId} logged as sent (dry run) to your own inbox.`
        : `Nothing logged: ${r.why}`, r.result === "logged", "");
    }

    // post: find this delivery's link, post it, and log where it really went.
    const info = await deliveriesInfo();
    const d = info.deliveries.find((x) => Number(x.id) === deliveryId);
    if (!d) return resultPage(`Nothing posted: delivery #${deliveryId} isn't one of the newest ten.`, false, "");
    const host = request.headers.get("host");
    const proto = request.headers.get("x-forwarded-proto")?.split(",")[0].trim() || "http";
    const link = `${proto}://${host}/d/${d.token}`;
    let status: number | null = null;
    const posted = await postToDiscord(
      `**Bakersfield-At-Night: listings for ${RECIPIENT_NAME}** (${d.test ? "TEST delivery" : "delivery"} #${deliveryId}, ${d.listed} ${Number(d.listed) === 1 ? "listing" : "listings"}${PRACTICE_RUN ? ", practice run" : ""})\nPrepared by an AI worker and reviewed by ${OWNER_NAME} before it reached you.\n${link}`,
      {
        envVar: "DELIVERY_WEBHOOK_URL",
        onFailure: (f) => {
          status = typeof f.status === "number" ? f.status : null;
          log.warn("status_delivery_post_not_sent", { delivery: deliveryId, reason: f.reason, status });
        },
      },
    );
    if (!posted.ok) {
      try {
        await logNotifyFailed(status);
      } catch (err) {
        log.error("status_notify_failed_not_logged", { code: (err as { code?: string }).code ?? "unknown" });
      }
      return resultPage(`Nothing was sent: the post to #maria-delivery didn't go through (logged as notify-failed). Delivery #${deliveryId} is unchanged.`, false, "");
    }
    const sentTo: SentTo = posted.via === "discord" ? "#maria-delivery" : "local-outbox";
    const r = await markDeliverySent(deliveryId, sentTo);
    log.info("status_delivery_posted", { delivery: deliveryId, sent_to: sentTo, result: r.result });
    return resultPage(r.result === "logged"
      ? `Delivery #${deliveryId} posted to ${sentTo === "#maria-delivery" ? "#maria-delivery" : "the local outbox file"} and logged as sent (dry run).`
      : `Posted, but not logged: ${r.why}`, r.result === "logged", "");
  } catch (err) {
    log.error("status_delivery_failed", { action, code: (err as { code?: string }).code ?? "unknown" });
    return unavailablePage();
  }
}

// Nothing to show here: a signed-in browser goes back to the status page.
export async function GET(request: NextRequest) {
  if (!keyMatches(request.cookies.get(STATUS_COOKIE)?.value)) return lockedPage();
  return new Response(null, { status: 303, headers: { ...PRIVATE_HEADERS, Location: "/status" } });
}
