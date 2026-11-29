// Small helpers for reading plain HTML form fields.

export function text(fd: FormData, key: string): string | null {
  const v = fd.get(key);
  return typeof v === "string" && v.trim() !== "" ? v.trim() : null;
}

export function int(fd: FormData, key: string): number | null {
  const v = text(fd, key);
  if (v === null) return null;
  const n = Number(v);
  if (!Number.isInteger(n)) throw new UserError(`${key} must be a whole number`);
  return n;
}

export function decimal(fd: FormData, key: string): number | null {
  const v = text(fd, key);
  if (v === null) return null;
  const n = Number(v);
  if (!Number.isFinite(n)) throw new UserError(`${key} must be a number`);
  return n;
}

export const checked = (fd: FormData, key: string) => fd.get(key) === "on";

export const all = (fd: FormData, key: string) =>
  fd.getAll(key).filter((v): v is string => typeof v === "string" && v !== "");

// An error whose message is safe to show the user as-is.
export class UserError extends Error {}
