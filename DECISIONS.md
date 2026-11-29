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
