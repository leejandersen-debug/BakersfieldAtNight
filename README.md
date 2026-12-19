# Bakersfield-At-Night event sorter

An AI worker that suggests where each evening event goes on a local events site (highlight, regular listing or left off), for Maria, an events-editor persona I defined, on made-up sample events. It suggests; it never approves: every placement waits for my tap, and one switch stops it. By hand, 8 sample events took me 7 minutes 3 seconds (I timed it, standing in for her). At her made-up volume of up to 100 events a week, I project at most about 22 minutes a week back, if she works at my pace, on events as tidy as mine, and one small batch each way is typical. Case study, user guide and the code: links below.

Read more: [the case study](CASE-STUDY.md) · [the numbers note](NUMBERS-NOTE.md) · [the user guide](USER-GUIDE.md) · [the handoff note](docs/handoff/note-for-maria.md) · [the runbook](RUNBOOK.md)

Every event in this repo is made up and marked `sample` or `test`. No real person's data, ever.

## What it is

- **The app** (Next.js, on Vercel: this folder). It serves the status page `/status` (for Lee, signed in with a key: Logbook, Approve and Reject, the kill switch, deliveries) and the recipient's read-only delivery pages `/d/<link>`.
- **The door** (`mcp-door/live`, a separate Vercel project). The only way the worker reaches the data. Four abilities: `read_unsorted`, `read_flyer`, `propose` and `request_review`. It can't approve, apply, or delete. When the kill switch is on, it refuses every call.
- **The worker**: a Claude Code cloud scheduled task, "BANA-Sorter Cloud", daily at 12:37 PM Pacific plus an on-demand trigger. Its instructions are [worker/RULES.md](worker/RULES.md) and [worker/TASK.md](worker/TASK.md).
- **The database**: Postgres on Neon, two branches: `dev` (for this Mac) and `main` (live). Each part logs in with its own role, which can do only its own job. Schema changes are in `migrations/`.

## Run it on your machine

Against the `dev` branch only.

1. `npm install`
2. Copy `.env.example` to `.env.development.local` and fill it in with **dev** values (settings below). Check which database `DATABASE_URL` points at: the app uses that one, live or not.
3. `npm run migrate:dev` brings the dev database up to date. It refuses unless `NEON_BRANCH` is `dev`.
4. `npm run dev` starts the app at http://localhost:3005. `npm run status:key:local` copies the local status key to the clipboard (without showing it) for signing in at `/status`.
5. Needs Claude Code installed and signed in (the `claude` command). `npm run sort:dev:practice` checks the worker's setup without reading or saving anything. `npm run sort:dev -- N` is a real local run: it starts the door on 127.0.0.1:8787, runs the worker on the dev branch, saves at most N proposals (default 10), then stops the door.

Loading events: `npm run load:sample:dev -- <endpoint> <file>` (and `load:test:dev`, `load:flyers:dev`). **Loads are permanent: events and flyers can't be deleted or changed once loaded.** The endpoint you type must match the settings file. The same commands ending in `:main` write to the **live** database: each one needs Lee's approval.

`npm run typecheck` and `npm run build` check the code. There's no test suite.

## Where the logs are

- **The app's log**: the status page's Logbook (the newest 50 lines). One line per touch: when, who, what, which record, never what the record says.
- **The worker's runs**: the task's run history at claude.ai/code/routines → "BANA-Sorter Cloud" → History.

When the two disagree, count from the app's log. A finished run only means it started and ended.

## Keys and settings

All in `.env.development.local`, which git ignores; the live values are set on the two Vercel projects. [.env.example](.env.example) lists the names, with notes. Their values never go in this file, a commit, or a chat.

- Database: `DATABASE_URL`, `DATABASE_URL_UNPOOLED`, `NEON_BRANCH`
- The door: `DOOR_DATABASE_URL`, `DOOR_TOKEN`, `DOOR_ACCOUNT_ID`
- The status page: `STATUS_KEY`, `STATUS_DATABASE_URL`
- Delivery pages: `DELIVERY_DATABASE_URL`
- Discord: `DISCORD_WEBHOOK_URL` (review messages), `STATUS_DISCORD_WEBHOOK_URL` (approved and rejected), `DELIVERY_WEBHOOK_URL` (the recipient's channel), `ALERTS_WEBHOOK_URL` (alerts)
- Alerts: `ALERT_PROPOSALS_10MIN`, `ALERT_REFUSALS_10MIN`, `ALERT_STRANGERS_10MIN`, `ALERT_COOLDOWN_MINUTES`, `LAST_RUN_STALE_HOURS`
- Email (account sign-in): `RESEND_API_KEY`, `EMAIL_FROM`, `EMAIL_REPLY_TO`
- Other: `APP_URL`, `LOG_LEVEL`, `TEST_LOGIN` (local only)

## More

- [CASE-STUDY.md](CASE-STUDY.md): the problem, the architecture, the decisions, what broke, what I'd change.
- [RUNBOOK.md](RUNBOOK.md): stop, restart, alerts, who to call.
- [USER-GUIDE.md](USER-GUIDE.md): for the recipient.
- [docs/handoff/](docs/handoff/): the handoff note and the how-it-works sketch.
- [docs/](docs/README.md): scoping doc, autonomy justification, ops note, evidence.
- [DECISIONS.md](DECISIONS.md) and [WHAT-BROKE.md](WHAT-BROKE.md): why it's built this way, and what went wrong on the way.
