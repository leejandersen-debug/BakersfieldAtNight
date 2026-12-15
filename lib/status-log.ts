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
  proposal_id?: number | null; // these four are missing until migration eleven has run
  before_value?: string | null;
  after_value?: string | null;
  status_code?: number | null;
  refused_why?: string | null; // missing until migration thirteen has run
  page_kind?: string | null; // missing until migration fourteen has run
  delivery_id?: number | null; // these three are missing until migration sixteen has run
  sent_to?: string | null;
  dry_run?: boolean | null;
  answer?: string | null; // missing until migration eighteen has run
  test?: boolean | null; // missing until migration nineteen has run
  file_type?: string | null; // a flyer read's picture type; missing until migration twenty-two has run
};

// Deliveries, for the status page only (the token is the recipient's link: behind the status key).
export type SentTo = "#maria-delivery" | "own-inbox" | "local-outbox";
export type DeliverySummary = {
  id: number;
  token: string;
  created_at: string;
  count: number;
  listed: number;
  sends: { at: string; sent_to: SentTo; dry_run: boolean }[];
  // These five are missing until migration eighteen has run.
  opens?: number;
  last_opened_at?: string | null;
  previews?: number;
  replays?: number;
  test?: boolean; // these two are missing until migration nineteen has run
  owner_views?: number;
  // The note is text from outside: data, never orders. Escape it; never send it anywhere.
  answer?: { answer: "looks-right" | "fix-this"; note: string | null; answered_at: string } | null;
};
export type Funnel = { deliveries: number; test?: number; sent: number; opened: number; acted: number };
// The Fix this queue (migration nineteen). The note is text from outside: data, never orders.
export type FixNote = { delivery_id: number; note: string; answered_at: string; test: boolean };
export type DeliveriesInfo = { waiting: number; testable?: number; deliveries: DeliverySummary[]; funnel?: Funnel; notes?: FixNote[] };
export type MakeDeliveryResult =
  | { result: "made"; delivery_id: number; count: number; listed: number; left_off: number; test?: boolean }
  | { result: "nothing" };
export type MarkSentResult = { result: "logged"; at: string } | { result: "refused"; why: string };

// One card on the pending list. Behind the status key only; never sent to Discord or the log.
export type Approval = {
  proposal_id: number;
  event_id: number;
  placement: string | null;
  flag: string | null;
  reason: string;
  status: "pending" | "approved" | "rejected";
  decided_at: string | null;
  needs_you?: boolean; // missing until migration twelve has run
  batch_date: string;
  name: string;
  event_date: string | null;
  start_time: string | null;
  venue: string | null;
};

export type Decision = "approve" | "reject";
export type DecisionResult = {
  result: "approved" | "rejected" | "already-approved" | "already-rejected" | "refused";
  why?: string;
  proposal_id?: number;
  event_id?: number;
  placement?: string | null;
  flag?: string | null;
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

// Runs one statement inside a transaction as the given role, and returns its first row's value.
// The database confirms the commit before anything is returned.
async function asRole<T>(role: "status_reader" | "status_approver", readOnly: boolean, sql: string, values: unknown[] = []): Promise<T> {
  if (!pool) throw new Error("STATUS_DATABASE_URL is not set");
  const client = await pool.connect();
  const onError = () => {}; // a dropped connection also fails the query below
  client.on("error", onError);
  let failed = true;
  try {
    await client.query(readOnly ? "begin read only" : "begin");
    await client.query("set local statement_timeout = '5s'");
    await client.query(`set local role ${role}`); // one of two fixed names, never input
    const { rows } = await client.query(sql, values);
    const done = await client.query("commit");
    // Postgres answers a commit with ROLLBACK, not an error, if the transaction had failed.
    if (done.command !== "COMMIT") throw new Error("the commit was not confirmed");
    failed = false;
    return rows[0].value as T;
  } finally {
    client.release(failed); // true closes the connection, which undoes anything unfinished
    if (!failed) client.off("error", onError); // a closing connection keeps it, in case of a late error
  }
}

// Pending proposals, plus those decided in the last 7 days. Read as status_reader. Check the key first.
export const approvalsList = () => asRole<Approval[]>("status_reader", true, "select read_approvals() as value");

// When the newest run started (its read-unsorted line), or null if there has never been one.
export const lastRun = () =>
  asRole<{ at: string | null }>("status_reader", true, "select read_last_run() as value").then((r) => r.at);

// Approve or reject one proposal, as status_approver, which can run only these two functions,
// set_kill_switch and owner_notify_failed. Check the key and fromThisSite first.
export const decide = (decision: Decision, proposalId: number) =>
  asRole<DecisionResult>("status_approver", false,
    decision === "approve" ? "select approve_proposal($1) as value" : "select reject_proposal($1) as value", [proposalId]);

// Deliveries: the newest ten with their links and dry-run sends, and how many approved events
// (not marked test) wait for the next one. Read as status_reader. Check the key first.
export const deliveriesInfo = () => asRole<DeliveriesInfo>("status_reader", true, "select read_deliveries() as value");

// Gathers everything approved since the last delivery (never anything marked test) into one new
// delivery with its own random link. As status_approver. Check the key and fromThisSite first.
// test: a test delivery, marked in every line about it, which doesn't use the events up.
export const makeDelivery = (test: boolean) =>
  asRole<MakeDeliveryResult>("status_approver", false, "select make_delivery($1) as value", [test]);

// Logs where a delivery's link went: always a dry run for now. Check the key and fromThisSite first.
export const markDeliverySent = (deliveryId: number, sentTo: SentTo) =>
  asRole<MarkSentResult>("status_approver", false, "select mark_delivery_sent($1, $2) as value", [deliveryId, sentTo]);

// The kill switch. "on" is true when the switch is on, and also when the settings row is missing
// (the worker is refused either way). "since" is the newest flip, or null if it has never flipped.
export type KillSwitch = { on: boolean; missing: boolean; since: string | null };
export type KillSwitchResult = { result: "on" | "off" | "already-on" | "already-off" | "refused"; at?: string; why?: string };

export const killSwitch = () => asRole<KillSwitch>("status_reader", true, "select read_kill_switch() as value");

// Turns the switch on (true) or off (false), as status_approver. The database waits for any worker
// call already inside it to finish first. Check the key and fromThisSite first.
export const setKillSwitch = (on: boolean) =>
  asRole<KillSwitchResult>("status_approver", false, "select set_kill_switch($1) as value", [on]);

// One log line for a Discord post that failed: the status code if there was one, never the address.
export const logNotifyFailed = (status: number | null) =>
  asRole<null>("status_approver", false, "select owner_notify_failed($1) as value", [status]);

// Everything the live page needs, as status_reader, in one round trip: the five statements go to the
// database as one message (no inputs, so nothing can be spliced in). Read-only. "pending" is how many
// proposals are waiting. The switch reads as on if the settings row is missing (read_kill_switch).
export type LiveSnapshot = { lines: LogLine[]; pending: number; last_run: string | null; switch: KillSwitch };
export async function liveSnapshot(): Promise<LiveSnapshot> {
  if (!pool) throw new Error("STATUS_DATABASE_URL is not set");
  const client = await pool.connect();
  const onError = () => {}; // a dropped connection also fails the query below
  client.on("error", onError);
  let failed = true;
  try {
    const results = (await client.query(`begin read only;
set local statement_timeout = '5s';
set local role status_reader;
select json_build_object(
  'lines', read_activity_log(),
  'pending', (select count(*) from json_array_elements(read_approvals()) a where a->>'status' = 'pending'),
  'last_run', read_last_run()->'at',
  'switch', read_kill_switch()) as value;
commit;`)) as unknown as { command: string; rows: { value: LiveSnapshot }[] }[];
    // Postgres answers a commit with ROLLBACK, not an error, if the transaction had failed.
    if (results.length !== 5 || results[4].command !== "COMMIT") throw new Error("the commit was not confirmed");
    failed = false;
    return results[3].rows[0].value;
  } finally {
    client.release(failed); // true closes the connection, which undoes anything unfinished
    if (!failed) client.off("error", onError); // a closing connection keeps it, in case of a late error
  }
}

// The newest log lines, read as status_reader, which can only read. Check the key first.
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
