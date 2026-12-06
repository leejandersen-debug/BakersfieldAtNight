import { createHash, timingSafeEqual } from "node:crypto";

// The status page's lock. It has nothing to do with accounts, administrators or test login.
// STATUS_KEY is the only way in. The cookie holds that key, so it's checked on every request and
// changing the key signs out every browser. Never log the key, the cookie or the form.

export const STATUS_COOKIE = "status_key";
const COOKIE_DAYS = 30;
const MAX_FORM_BYTES = 2048;

// Only characters that are safe in a cookie. Anything else, or a short key, keeps the page locked.
const VALID_KEY = /^[A-Za-z0-9_-]{32,200}$/;

const sha256 = (s: string) => createHash("sha256").update(s, "utf8").digest();

export function keyMatches(given: string | null | undefined): boolean {
  const key = process.env.STATUS_KEY ?? "";
  if (!given || !VALID_KEY.test(key)) return false;
  return timingSafeEqual(sha256(given), sha256(key)); // same length and time for any input
}

// True only for a request sent from this site's own page. Browsers always send Origin with a
// form POST, so a missing one is refused too. Use this for every button as well as sign-in.
export function fromThisSite(request: Request): boolean {
  const site = request.headers.get("sec-fetch-site");
  if (site !== null && site !== "same-origin") return false;
  const host = request.headers.get("host");
  const proto = request.headers.get("x-forwarded-proto")?.split(",")[0].trim() || "http";
  return !!host && request.headers.get("origin") === `${proto}://${host}`;
}

// A small form's fields, or null. Reads at most MAX_FORM_BYTES.
export async function readForm(request: Request): Promise<URLSearchParams | null> {
  const type = request.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  if (type !== "application/x-www-form-urlencoded" || !request.body) return null;
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_FORM_BYTES) {
        await reader.cancel();
        return null;
      }
      chunks.push(value);
    }
  } catch {
    return null; // the connection dropped
  }
  return new URLSearchParams(Buffer.concat(chunks).toString("utf8"));
}

// The key from the sign-in form, or null.
export async function keyFromForm(request: Request): Promise<string | null> {
  const keys = (await readForm(request))?.getAll("key") ?? [];
  return keys.length === 1 ? keys[0].trim() : null;
}

// Written by hand: NextResponse's cookie helper repeats the value in a second header.
// Call it only after keyMatches(key), which means the key is safe to put in a cookie.
export function signInCookie(key: string): string {
  const secure = process.env.NODE_ENV === "production" ? "; Secure" : ""; // local development uses http
  return `${STATUS_COOKIE}=${key}; Path=/status; Max-Age=${COOKIE_DAYS * 24 * 60 * 60}; HttpOnly; SameSite=Strict${secure}`;
}
