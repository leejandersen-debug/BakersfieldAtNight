import { attachDatabasePool } from "@vercel/functions";
import { Pool } from "pg";
import { withVerifyFull } from "@/lib/db";
import { log } from "@/lib/log";

export type LogLine = {
  id: number;
  at: string;
  actor: string;
  action: string;
  target: string;
  row_count: number | null;
  event_id: number | null;
  placement: string | null;
  flag?: string | null; // missing until migration ten has run
};

// The status page's own login (status_login). It never falls back to the app's DATABASE_URL.
const pool = process.env.STATUS_DATABASE_URL
  ? new Pool({
      connectionString: withVerifyFull(process.env.STATUS_DATABASE_URL),
      max: 2,
      connectionTimeoutMillis: 5000,
      query_timeout: 8000,
      application_name: "bakersfield-status",
    })
  : null;

if (pool) {
  attachDatabasePool(pool);
  // Without this, a dropped idle connection would stop the server.
  pool.on("error", (err) => log.warn("status_idle_client_error", { code: (err as { code?: string }).code ?? "unknown" }));
}

// The newest log lines, read as status_reader, which can run only this one function.
// Check the key before calling this.
export async function latestLogLines(): Promise<LogLine[]> {
  if (!pool) throw new Error("STATUS_DATABASE_URL is not set");
  const client = await pool.connect();
  const onError = () => {}; // a dropped connection also fails the query below
  client.on("error", onError);
  let failed = true;
  try {
    await client.query("begin read only");
    await client.query("set local statement_timeout = '5s'");
    await client.query("set local role status_reader");
    const { rows } = await client.query("select read_activity_log() as lines");
    await client.query("commit");
    failed = false;
    return rows[0].lines as LogLine[];
  } finally {
    client.release(failed); // true closes the connection, which undoes anything unfinished
    if (!failed) client.off("error", onError); // a closing connection keeps it, in case of a late error
  }
}
