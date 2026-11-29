"use server";

import { cookies, headers } from "next/headers";
import { redirect } from "next/navigation";
import type { PoolClient } from "pg";
import { withUser } from "@/lib/db";
import { text, UserError } from "@/lib/forms";
import { log } from "@/lib/log";
import { currentUserId, TEST_USER_COOKIE, testLoginEnabled } from "@/lib/session";

// Form actions. An action wrapped in act() runs as the signed-in user (so RLS applies), then
// redirects back to the page it came from with ?ok=… or ?error=… for the page to show.

function backTo(fd: FormData) {
  const back = text(fd, "back");
  return back && back.startsWith("/") && !back.startsWith("//") ? back : "/";
}

function withMessage(path: string, kind: "ok" | "error", message: string) {
  const url = new URL(path, "http://local");
  url.searchParams.delete("ok");
  url.searchParams.delete("error");
  url.searchParams.set(kind, message);
  return url.pathname + url.search;
}

// Postgres errors we expect and whose messages are safe to show.
const SHOWN_CODES = new Set(["P0001", "P0002", "28000", "42501", "23503", "23514", "22023"]);

// Every action that fails inside act() leaves a log line, including the ones the user simply sees as a message:
// action_rejected (expected: what was shown, our own wording or a safe database message) or
// action_failed (unexpected). Without these, a failed form left nothing in the logs.
function describe(action: string, err: unknown): string {
  const code = (err as { code?: string }).code;
  let shown: string | null = null;
  if (err instanceof UserError) shown = err.message;
  else if (code && SHOWN_CODES.has(code)) shown = (err as Error).message;
  else if (code === "23505") shown = "That already exists.";
  else if (code === "22P02" || code === "22007") shown = "One of the values isn't valid.";
  else if (code === "42P01") shown = "The database schema isn't applied in this environment.";
  if (shown !== null) {
    log.warn("action_rejected", { action, code: code ?? "user_error", shown });
    return shown;
  }
  log.error("action_failed", { action, code, message: (err as Error).message });
  return "Something went wrong. It has been logged as action_failed.";
}

async function act(fd: FormData, action: string, fn: (db: PoolClient, me: string) => Promise<string>) {
  let target: string;
  try {
    const me = await currentUserId();
    if (!me) throw new UserError("Sign in first (top right).");
    const message = await withUser(me, (db) => fn(db, me));
    target = withMessage(backTo(fd), "ok", message);
  } catch (err) {
    target = withMessage(backTo(fd), "error", describe(action, err));
  }
  redirect(target); // outside try: redirect() works by throwing
}

function required<T>(value: T | null, label: string): T {
  if (value === null) throw new UserError(`${label} is required.`);
  return value;
}

// ── Test login ──────────────────────────────────────────────

export async function switchUser(fd: FormData) {
  if (testLoginEnabled()) {
    const store = await cookies();
    const user = text(fd, "user");
    if (user) store.set(TEST_USER_COOKIE, user, { httpOnly: true, sameSite: "lax", path: "/" });
    else store.delete(TEST_USER_COOKIE);
  }
  // Stay on the page the switcher was used from (the layout doesn't know its own path).
  let back = "/";
  try {
    const ref = new URL((await headers()).get("referer") ?? "");
    back = withMessage(ref.pathname + ref.search, "ok", "Switched user.");
  } catch {}
  redirect(back);
}
