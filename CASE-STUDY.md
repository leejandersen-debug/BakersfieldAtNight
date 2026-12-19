# The Bakersfield-At-Night event sorter: a case study

By Lee. Built for Maria, a made-up events editor, on made-up sample events.

## 1. The problem

Maria edits the listings for Bakersfield-At-Night, a site of evening events in the Bakersfield area. It's her second job. Every Sunday night she sorts the week's list, up to 100 events, into highlight, regular listing or leave off, and picks the three highlights. In her words: "Half my Sunday goes to figuring out which listings are the same event, or aren't real at all."

Standing in for her, I timed the chore by hand: 8 sample events took me 7 minutes 3 seconds, and I still highlighted a members-only event.

That time is measured, and it's mine: one sitting, timed by me, not Maria, on made-up events that are cleaner than real ones, and only 8 of them. Her two to three hours a week are part of the made-up brief, not something I measured. What the sorter would save her is a projection: at most about 22 minutes a week, at up to 100 events, if she works at my pace (I'm not Maria), on events as tidy as mine (hers won't be), and if one batch of 8 each way is typical (it's a small sample). The times behind it are in the [numbers note](NUMBERS-NOTE.md). The goal wasn't to take Maria out of it. It was to do the sorting and leave the deciding with a person.

## 2. The architecture

![How the weekly list reaches Maria: Lee loads the events, the AI worker suggests, Lee checks every suggestion, Maria gets a link and answers](docs/handoff/how-it-works.svg)

- **Trigger:** a Claude Code cloud scheduled task starts the worker daily at 12:37 PM Pacific, plus an API trigger for a run on demand. The local task on my Mac is switched off; it only ever worked on the test copy of the database.
- **Worker:** Claude, following a rules file and a task file that live in the repo (`worker/`). Locally it has no shell, only its own empty folder; in the cloud it's told to write no files and run no commands.
- **Door:** an MCP server, a separate small project, and the worker's only way to the data. Four abilities: read unsorted events, read an event's flyer, propose a placement or flag, and ask me for review. It has no ability to approve, apply or delete.
- **App and database:** a Next.js app on Vercel with Postgres on Neon (a `dev` branch and the live `main`). Each part logs in with its own database role that can do only its own job. A status page behind a key shows a log where every touch is one line: when, who, what, which record, never what the record says.
- **Approval:** each run's new proposals ping me in Discord. Nothing applies until I tap Approve on the status page; a second tap is logged as a replay and changes nothing.
- **Delivery:** about once a week, approved events reach Maria as a link to a read-only page with two answers, Looks right and Fix this. An answer changes nothing in the data; a Fix this note lands only in my queue.
- **Watching:** alerts in Discord for each suspicious event, more than 15 proposals in 10 minutes, more than 10 refused proposals, more than 30 refused visits at the door, and a review message that didn't send. A kill switch on the status page makes the door refuse every call.

## 3. The decisions

- **The worker proposes; only I approve.** Any placement reaches Maria, and one unchecked leave-off silently hides a real event. Event 23 asked for its own highlight in its listing text; the approval step is my check on that. The price: taps every day, and proposals wait when I'm away. The case against: let it apply leave-offs and regular listings alone and approve only highlights, which would save most of the taps. At up to 100 events a week, the taps cost minutes, so mine still wins. Speed is the other reason: on Dec 10 the hosted worker saved 40 proposals in 3 seconds, too fast for any STOP button, so the approval gate is what protects the list.
- **Some abilities don't exist.** Approve, edit, delete and send to Maria aren't in the door at all. A rule saying "don't" can be ignored; a missing ability can't be used. The price: anything like that I do by hand.
- **Doubtful events get flagged, not guessed.** Missing details, possible duplicates, a flyer that disagrees with its record or can't be read: unclear. Text in a listing or on a flyer that gives orders: suspicious. The price: more for me to look at.
- **The log names records and never quotes them**, and the database refuses a saved reason that copies 3 words in a row from its listing. The price: when I trace a problem, I open the record myself, and an honest reason is sometimes refused.
- **The recipient's link is the pass.** No sign-in for Maria: one long random link opens one delivery and takes one answer. The price: anyone holding the link sees that list, so it never goes in a log line, a README or a screenshot.

## 4. What broke

- **The worker could still read my keys (2026-12-03).** A worker limited to three `sleep` commands could still read any file in the repo and run any read-only shell command, which could have reached the `.env` files. How I know: I saw it in my lockdown check (`npm run sort:dev:lockcheck`) before any real run; it isn't a log line. Fix, in setup: the worker lost its shell and got its own empty folder. "Through the door, nothing else" was only words until then.
- **A run failed where nothing could see it (2026-12-10).** The first hosted run was turned away at the door 14 times by a wrong saved key. How I know: the app's log shows 14 `door-refused` lines at 12:37 PM (#64–#77) and no worker line that hour, while the task's history said "Completed". No alert fired: 14 was under the limit of 30. Fix: the key was re-added. The lasting change is a habit: I read both logs, and my runbook says no news isn't good news.
- **The buttons refused every real press (2026-12-13).** Maria's page sends no referrer, so her link never leaks, and under that policy browsers send `Origin: null` on a form post, which my guard treated as another site. How I know: I saw it in the live test on the real site (commit e50554f), not in the log. Fix, in code: a null Origin is accepted only when the browser itself says the post came from the same site.
- **The guard refused an honest reason (2026-12-14).** Both of the worker's reasons for event 66 said "at 8 PM", 3 words in a row from its listing, so the database refused them. How I know: two `propose-refused` lines for event 66, reason `copies-record` (#273, #280), and nothing saved for it that run. The next day's run sorted it. Nothing needed changing in the guard: it worked as designed. What's left is a rules line, telling the worker to say times its own way.

Every break, dated, is in [WHAT-BROKE.md](WHAT-BROKE.md).

## 5. What I'd change

- **Earn the schedule's trust.** Through Dec 11 the log shows 24 run starts, and 18 were mine, by hand or by script while testing. By Dec 12 the schedule had reached the live data on its own only twice. Before leaving it alone, I'd want a long run of scheduled starts in the log.
- **Page me on a refused run.** Nothing alerts when a run is turned away at the door below 30 refused visits, or when a run never starts; "Last run" only turns red after 26 hours.
- **Say how much is still waiting.** Maria's page says other events "may still be waiting", with no number. Storing the count when a delivery is made would let it say how many.
- **Let Maria correct a wrong tap.** Only her first answer counts, and until she's in the channel she has no other way to reach me.
- **Real events.** Everything here is a made-up sample list. Version 2 would gather real Bakersfield events from permitted sources, with its own rules for real records.

---

*How it was built.* Claude drafted it from the repo's own documents, and every line was checked against its source: the scoping doc for the problem, the runbook and code for the architecture, the autonomy justification for the decisions, `WHAT-BROKE.md` and the app's log for what broke, the ops note and the fix list for what I'd change. What it leaves out on purpose: the full sorting rules, every alert's wording, the stop and restart steps. Those live in the [runbook](RUNBOOK.md), the [user guide](USER-GUIDE.md) and `worker/`.
