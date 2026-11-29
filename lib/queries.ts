import type { PoolClient } from "pg";

// Shared reads used by several pages. Every call runs inside withUser(), so RLS applies.

export type Profile = { id: string; username: string; display_name: string | null; is_admin: boolean };

export async function listProfiles(db: PoolClient): Promise<Profile[]> {
  // Explicit columns: the app role can't read profiles.email.
  return (await db.query("select id, username, display_name, is_admin from profiles order by username")).rows;
}
