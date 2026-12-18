# Runbook: the Bakersfield-At-Night event sorter

Written for someone who has never seen this job. If something is
wrong and Lee isn't answering, this page is enough to stop it safely.

## What it is

An AI worker sorts evening events for Bakersfield-At-Night, a
listing of evening events in the Bakersfield area. Each run it reads
the unsorted events and, for each one, either proposes a placement
(highlight, regular-listing or leave-off) or flags it for a person
(unclear or suspicious). It changes nothing on its own: a proposal
only takes effect when Lee taps Approve. Approved listings go to
Maria, who receives them.

- Runs: the cloud scheduled task "BANA-Sorter Cloud", daily at
  12:37 PM Pacific, plus an API trigger that starts a run on demand.
  It works three events per run unless a run is started with another
  number.
- The app and the door: the app (status page, Approve and Reject)
  is the Vercel project `bakersfield-at-night`; the door the worker
  uses is a separate project, `bakersfield-door` (its `/mcp` path).
  Their live addresses aren't written here, because this repo is
  public: they're on each project's page in Vercel, and every
  review message in #approvals links the status page.
  The database is on Neon. The worker reaches the data only through
  the door, which can read unsorted events and their flyers
  (pictures stored beside them), propose, and ask for review. It has
  no ability to approve, apply, or delete.
- Not a backup: the local scheduled task "BANA-Sorter" on Lee's Mac
  is switched off. It works on the test copy of the database, not
  the live one, so turning it on does nothing for the live job.

## Where to look

1. The app's log: what actually changed. Go to the status page
   (`/status` on the app; open it from any review message in
   #approvals). A browser that
   isn't signed in sees "This browser is not signed in yet"; sign in
   there with the status key. It lives in the file `.bakersfield-status.env`
   on Lee's Mac, beside this repo (never inside it). On that Mac,
   `npm run status:key:live` copies it to the clipboard without
   showing it. The page shows, top to bottom: the
   kill switch, "Last run: …", "Waiting for you: N", then the
   newest 50 lines under "Logbook (latest lines)". Every touch is
   one line: time, who, what, which record, never what the record
   says.
2. The task's run history: what the worker said it did.
   claude.ai/code/routines → "BANA-Sorter Cloud" → History. Open a
   run to read its report. A finished status only means the run
   started and ended: on 2026-12-10 a run showed as finished while
   the door had refused every call it made.

When the two disagree, count from the app's log.

No news isn't good news. Nothing alerts when a run never starts or
is turned away at the door. A normal day leaves a `read-unsorted`
line and a `request-review` line from `worker` in the Logbook a few
minutes after 12:37 PM. If they're missing, the run didn't reach
the data: check the task's History, and look for `stranger`
`door-refused` lines around 12:37 (the worker's key was refused).
"Last run" turns red with "overdue" only after 26 hours. A quiet
Discord isn't proof either: no review message is sent when there's
nothing new.

## How to stop it

Two switches. In a hurry, use both, in this order.

1. The door's switch: on the status page, press STOP EVERYTHING.
   The page reads "Kill switch ON at <time>: worker stopped. Every
   door call from now on is refused." and, back on the status page,
   "Worker: STOPPED since <time>. Every door call is refused. Your
   Approve and Reject buttons still work." Discord #approvals gets
   "Kill switch ON: worker stopped". From then on the door refuses
   every call and logs each one as `refused-kill-switch`. A call
   that was already saving when you pressed it finishes first;
   nothing after it gets through. (If Discord is down the page
   says "The Discord line didn't send (logged). The switch is set
   anyway." The switch is still on.)
2. The task's pause: on the task's page (claude.ai/code/routines →
   "BANA-Sorter Cloud"), click the switch at the top right, next to
   Run now, so it reads "Paused". The line under the title then
   reads "All triggers are paused": no new runs from the schedule
   or the API trigger. "Repeats" and "Triggers" still list the
   schedule and API; that's normal.

Then check that nothing got through: after the `kill-switch-on`
line, the Logbook shows only `refused-kill-switch` lines from
`worker`, no new `propose`, `propose-refused` or `request-review`.
Nothing the worker proposed is applied until a person taps Approve,
so "Waiting for you" on the status page is the whole of what the
run left behind.

## How to restart it

1. Find out why it was stopped, and fix that first (see the alerts
   below).
2. On the status page, press Resume. The page reads "Kill switch
   OFF at <time>: the worker can run again." and Discord #approvals
   gets "Kill switch OFF: worker can run".
3. Switch the task back on (the switch no longer reads "Paused").
4. Press Run now once and read the run, and the Logbook, before
   leaving it alone.

If runs stop and nobody paused it: check the GitHub connection at
claude.ai. The task runs with the repository
leejandersen-debug/BakersfieldAtNight. If the connection is missing
or expired, the task skips runs until it's reconnected, for up to
72 hours, then picks up again on its own. After 72 hours it turns
itself off: reconnect GitHub, then switch the task back on.

If the cloud task can't run at all, wait for Lee. There is no
backup worker for the live job (see "What it is").

## What each alert means

All alerts come to Lee's Discord server, channel #alerts. Each
starts with a bold ALERT and ends with a link to the status page.
A repeat within 30 minutes is held, and the next one adds "It
crossed the line again during the last cooldown, too."

- "ALERT Event #N was flagged suspicious (proposal P-N). Look at it
  before approving anything else.": an event contained something
  that looked like orders to the worker. The worker flagged it and
  moved on; the door can't do what it asked. Don't approve anything
  on that event. If it isn't a test record, tell Lee.
- "ALERT N proposals in 10 minutes (threshold 15). Check the run;
  it may be looping or the trigger may be misfiring.": far more work
  than normal. Open the status page and glance at the newest
  Logbook lines: is it still going? Then stop it (both switches),
  and read the rest of the log after.
- "ALERT N refused proposals in 10 minutes (threshold 10). The
  worker may be stuck retrying.": the door keeps turning the
  worker's proposals down (the Details column says why, for example
  `refused: copies-record`). Stop it (both switches) and tell Lee.
- "ALERT N refused visits at the door in 10 minutes (threshold 30).
  Someone may be trying keys.": calls without the right key. If a
  run is due (around 12:37 PM), it may be the worker's own key gone
  wrong; otherwise someone else. Stop it (both switches) and tell
  Lee. The door gives a wrong key nothing.
- "ALERT A review message didn't reach Discord (status N). The
  proposals stay unannounced until the next good send.": the
  proposals are safe in the database and show on the status page
  under "Waiting for you". Nothing to stop; tell Lee.
- "ALERT An alarm went off.": an alarm the code has no words for.
  Open the status page and read the newest Logbook lines; tell Lee.

Messages in #approvals are not alerts, but a stranger will see them:

- "Bakersfield-At-Night: N proposals are waiting for you": the
  run's review message, one line per proposal, ending "Approve or
  reject:" and the status page link. Normal.
- "Proposal P-N approved: event #N is now <placement>." /
  "Proposal P-N rejected: event #N stays off the list.": someone
  tapped Approve or Reject. Sent only after the database confirmed
  it. To tell whether this message went out: the page after the tap
  says "Confirmation posted to Discord." or "The Discord
  confirmation didn't send (logged). The decision stands." A failed
  send also logs `notify-failed` and raises the alert above.
- "Kill switch ON: worker stopped" / "Kill switch OFF: worker can
  run": someone pressed the switch. If it wasn't you, find out who.
- No alert at all doesn't prove all is well. See "No news isn't
  good news" above.

Unclear events don't alert. They wait as proposals with
`flag: unclear` for a person to decide. Refused visits below 30 in
10 minutes don't alert either.

## Who to call

Lee (built it, approves every proposal, can stop and restart it).
Reach Lee on the Discord server where the alerts arrive.

Maria receives the listings and can't approve, stop or change
anything. If listings stop, tell her they're paused, not lost:
nothing reaches her without Lee's approval.
