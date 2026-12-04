# Decisions

The binding guidance for this app's backend, kept from the app it was copied from.

## Stack decisions (2026-10-23)

**Database: Postgres.** Row-level security keeps each user's data private. Every schema change is a migration that we maintain.

**Language: TypeScript (Node).**

**Framework: Next.js.** Web pages and the API ship as one project with one deploy. The tradeoff is that the API follows Next.js routing and caching rules.

**Frontend: React via Next.js.**

**Hosting: Vercel.** Needs a connection pooler.

## Updates

**2026-10-23: Single Next.js app.** We tried Express + Vite and reverted it. The project is one Next.js 16 app (App Router) at the repo root. API routes go in `app/api/<resource>/route.ts`, and the pg pool is in `lib/db.ts`. Local dev uses `.env.development.local`, which points at the Neon dev branch.

**2026-10-24: Migrations and RLS in practice.** Migrations use node-pg-migrate with plain SQL files in `migrations/` (`npm run migrate:dev`, dev branch only, guarded by `NEON_BRANCH=dev`). Requests run as role `app_rw` through `withUser()` in `lib/db.ts`, so RLS applies, and `app.user_id` is set per transaction. `TEST_LOGIN=1` enables the test-user switcher locally only.

**2026-10-26: Production migrations need approval.** The hold on production schema deploys was lifted, but each production migration still needs approval before it runs.

**2026-11-29: Idle apps and databases.** The app and door run on Vercel Pro. A call can take longer after a quiet period. The database is on Neon. It was on the Free plan at setup; check the current plan. On Free, it sleeps after 5 minutes idle and wakes when something connects. We let it sleep. We don't send regular requests to keep it awake, because that could use up Free's 100 compute hours (CU-hours) a month. If they run out, the database stays off until the next billing period or an upgrade, and retries won't help.

The worker waits up to 30 seconds for each call. If the connection fails, the call times out, or it gets a 5xx error or the door's "The request failed." message, it retries up to 3 times, after 5, 15 and 30 seconds. It never retries a 401 or 403. If every try fails, it stops and reports the problem, and never makes up events. A retried read can add another log line. Calls that save proposals must be safe to retry. Check Neon usage each week, and if refused visits jump.

**2026-12-03: The worker has no shell and retries right away.** The worker is a headless Claude Code session (`npm run sort:dev`, on the dev branch only). It can use only the door's two abilities (`read_unsorted`, `propose`), read copies of `worker/RULES.md` and `worker/TASK.md` in its own temporary folder, and write its report to `Week 11/sort-reports/`, outside the repo. It has no shell: Claude Code allows read-only shell commands and reads of the working folder on its own, which would have let it reach files outside the door. Without a shell it can't wait between tries, so this replaces the waits above: a failed door call is retried right away, up to 3 more times. The door itself waits up to 10 seconds for a sleeping database, and a 401 or 403 is never retried. Proposals are safe to retry (`already-saved`); a retried read adds another log line. The other allowed way to run it is a supervised interactive Claude Code session in the repo, where the owner reads and approves each door call and stops anything the rules forbid.
