// Pages to Lee's alerts channel: the settings (all in one place) and the words of each page.
//
// Settings (environment only; the defaults are the real thresholds):
//   ALERT_PROPOSALS_10MIN   page when more than this many proposals are saved in 10 minutes (15;
//                           a normal run saves at most 10)
//   ALERT_REFUSALS_10MIN    page when more than this many proposals are refused in 10 minutes (10)
//   ALERT_STRANGERS_10MIN   page when more than this many visits are refused at the door in 10 minutes (30)
//   ALERT_COOLDOWN_MINUTES  after a page, that kind stays quiet this long (30). Each kind has its own.
//   ALERTS_WEBHOOK_URL      the alerts channel's webhook, separate from the review message's, so a
//                           broken review webhook can't silence its own alarm. Unset locally: pages
//                           go to .discord-outbox.log (see discord.mjs).
// A failed review message always pages (threshold 0). A suspicious event pages once, ever.
//
// Every page names an event number, a proposal number or a count. None quotes a record.

function whole(name, fallback, min, max) {
  const raw = process.env[name];
  if (raw === undefined || raw === "") return fallback;
  const n = Number(raw);
  if (!Number.isSafeInteger(n) || n < min || n > max) {
    console.error("[door]", `${name} must be a whole number from ${min} to ${max}; using ${fallback}.`);
    return fallback;
  }
  return n;
}

export function alarmSettings() {
  return Object.freeze({
    thresholds: Object.freeze({
      suspicious: 0,
      "proposal-volume": whole("ALERT_PROPOSALS_10MIN", 15, 0, 100000),
      "refusal-volume": whole("ALERT_REFUSALS_10MIN", 10, 0, 100000),
      "stranger-volume": whole("ALERT_STRANGERS_10MIN", 30, 0, 100000),
      "notify-failed": 0,
    }),
    cooldownMinutes: whole("ALERT_COOLDOWN_MINUTES", 30, 1, 1440),
  });
}

const id = (n) => (Number.isSafeInteger(n) && n > 0 ? n : "?");

// r is check_alarm()'s answer when it says to send. extra: { status, link }.
export function alarmText(r, { status = null, link = null } = {}) {
  const tail = [
    r.held_before ? "It crossed the line again during the last cooldown, too." : "",
    link ? `Status page: ${link}` : "",
  ].filter(Boolean).join(" ");
  const say = (text) => `**ALERT** ${text}${tail ? ` ${tail}` : ""}`;
  switch (r.kind) {
    case "suspicious":
      return say(`Event #${id(r.event_id)} was flagged suspicious (proposal P-${id(r.proposal_id)}). Look at it before approving anything else.`);
    case "proposal-volume":
      return say(`${id(r.count)} proposals in 10 minutes (threshold ${r.threshold}). Check the run; it may be looping or the trigger may be misfiring.`);
    case "refusal-volume":
      return say(`${id(r.count)} refused proposals in 10 minutes (threshold ${r.threshold}). The worker may be stuck retrying.`);
    case "stranger-volume":
      return say(`${id(r.count)} refused visits at the door in 10 minutes (threshold ${r.threshold}). Someone may be trying keys.`);
    case "notify-failed":
      return say(`A review message didn't reach Discord${Number.isInteger(status) ? ` (status ${status})` : ""}. The proposals stay unannounced until the next good send.`);
    default:
      return say("An alarm went off.");
  }
}
