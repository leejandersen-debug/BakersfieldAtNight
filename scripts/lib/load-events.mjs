// Loads one batch of events and its log line together, or saves nothing.
//   npm run load:sample:dev -- <endpoint> <file> [batch date]
//   npm run load:test:dev -- <endpoint> <file> [batch date]
// The same commands ending in :main load to main. Each load needs approval: events can't be
// deleted, and their details can't be changed.
//
// - The command sets the mark. The file can't: source and any other extra field are refused.
// - <endpoint> is the first part of the Neon address (ep-…, without -pooler). It must match the
//   address in the settings file, so a load can't reach the wrong branch by accident.
// - <file> is a JSON list of 1 to 100 events, kept outside the repo.
// - The batch date is YYYY-MM-DD. If left out, it's today in Bakersfield.
// Shows counts and event positions only, never event text.
import { randomUUID } from "node:crypto";
import { readFileSync, realpathSync, statSync } from "node:fs";
import { dirname, relative, isAbsolute, sep } from "node:path";
import { fileURLToPath } from "node:url";
import pg from "pg";

const MAX_EVENTS = 100;
const MAX_BYTES = 1_000_000;
// Field: [longest allowed, required]
const TEXT = { name: [200, true], listing_text: [5000, true], venue: [200, false], audience: [200, false] };
const FIELDS = [...Object.keys(TEXT), "event_date", "start_time"];

export class Refused extends Error {}
const refuse = (why) => { throw new Refused(why); };

function isDate(v) {
  if (typeof v !== "string" || !/^20\d\d-\d\d-\d\d$/.test(v)) return false;
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}

function checkEvents(events) {
  if (!Array.isArray(events)) refuse("the file must be a list of events");
  if (events.length < 1 || events.length > MAX_EVENTS) refuse(`a load must have 1 to ${MAX_EVENTS} events; this has ${events.length}`);
  return events.map((e, i) => {
    const bad = (why) => refuse(`event ${i + 1}: ${why}`);
    if (typeof e !== "object" || e === null || Array.isArray(e)) bad("isn't an event");
    // The field name isn't shown, because it comes from the file.
    if (Object.keys(e).some((k) => !FIELDS.includes(k))) bad(`has a field that isn't allowed. Allowed: ${FIELDS.join(", ")}`);
    const out = {};
    for (const [field, [max, required]] of Object.entries(TEXT)) {
      const v = e[field] ?? null;
      if (v === null) {
        if (required) bad(`${field} is missing`);
      } else if (typeof v !== "string" || v.trim() === "") bad(`${field} must be text and not blank`);
      else if ([...v].length > max) bad(`${field} is longer than ${max} characters`);
      else if (v.includes("\0") || !v.isWellFormed()) bad(`${field} has characters that can't be saved`);
      out[field] = v;
    }
    out.event_date = e.event_date ?? null;
    if (out.event_date !== null && !isDate(out.event_date)) bad("event_date must be a real date, as YYYY-MM-DD");
    out.start_time = e.start_time ?? null;
    if (out.start_time !== null && !(typeof out.start_time === "string" && /^([01]\d|2[0-3]):[0-5]\d$/.test(out.start_time))) {
      bad("start_time must be HH:MM, from 00:00 to 23:59");
    }
    return out;
  });
}

function readEvents(file) {
  const repo = realpathSync(dirname(dirname(dirname(fileURLToPath(import.meta.url)))));
  let real;
  try { real = realpathSync(file); } catch { refuse("can't find that file"); }
  const rel = relative(repo, real);
  if (!(rel === ".." || rel.startsWith(".." + sep) || isAbsolute(rel))) refuse("event files must stay outside the repo");
  const info = statSync(real);
  if (!info.isFile()) refuse("that isn't a file");
  if (info.size > MAX_BYTES) refuse(`the file is larger than ${MAX_BYTES} bytes`);
  let parsed;
  // Parse errors quote the file, so they aren't shown.
  try { parsed = JSON.parse(readFileSync(real, "utf8")); } catch { refuse("the file isn't valid JSON"); }
  return checkEvents(parsed);
}

export function databaseAddress(branch, endpoint) {
  let address;
  if (branch === "dev") {
    if (process.env.NEON_BRANCH !== "dev") refuse("NEON_BRANCH must be dev");
    address = process.env.DATABASE_URL_UNPOOLED;
  } else if (branch === "main") {
    if (process.env.NEON_BRANCH) refuse("NEON_BRANCH must not be set when loading to main");
    address = process.env.MAIN_OWNER_DIRECT_URL;
  } else refuse("the branch must be dev or main");
  let url;
  try { url = new URL(address); } catch { refuse(`no usable database address for ${branch}`); }
  if (url.hostname.split(".")[0] !== endpoint) refuse("that endpoint doesn't match the address in the settings file");
  if (endpoint.endsWith("-pooler")) refuse("use the direct endpoint, without -pooler");
  if (["require", "prefer", "verify-ca"].includes(url.searchParams.get("sslmode") ?? "")) url.searchParams.set("sslmode", "verify-full");
  return url.toString();
}

// The same events in any order give the same value, whatever their batch date or mark.
const FINGERPRINT = `md5(string_agg(h, '' order by h))`;
const HASHES = `select batch_id,
  md5(jsonb_build_array(name, listing_text, event_date, start_time, venue, audience)::text) as h from events`;

async function save(client, source, batchDate, events) {
  const batch = randomUUID();
  await client.query("begin");
  await client.query("set local statement_timeout = '30s'");
  // One load at a time, so two copies can't both pass the repeat check.
  await client.query("select pg_advisory_xact_lock(hashtext('load-events'))");
  for (const e of events) {
    await client.query(
      `insert into events (batch_id, batch_date, source, name, listing_text, event_date, start_time, venue, audience)
       values ($1, $2, $3, $4, $5, $6, $7, $8, $9)`,
      [batch, batchDate, source, e.name, e.listing_text, e.event_date, e.start_time, e.venue, e.audience],
    );
  }
  const repeat = await client.query(
    `with prints as (select batch_id, ${FINGERPRINT} as print from (${HASHES}) x group by batch_id)
     select 1 from prints where batch_id <> $1 and print = (select print from prints where batch_id = $1) limit 1`,
    [batch],
  );
  if (repeat.rowCount) refuse("these exact events are already loaded");
  await client.query(
    "insert into activity_log (actor, action, target, row_count) values ('owner', 'load-events', 'events', $1)",
    [events.length],
  );
}

export async function loadEvents(source) {
  let client;
  let committing = false;
  try {
    const [branch, endpoint, file, batchDate, ...extra] = process.argv.slice(2);
    if (!endpoint || !file || extra.length) refuse("usage: npm run load:<sample|test>:<dev|main> -- <endpoint> <file> [YYYY-MM-DD]");
    const date = batchDate ?? new Intl.DateTimeFormat("en-CA", {
      timeZone: "America/Los_Angeles", year: "numeric", month: "2-digit", day: "2-digit",
    }).format(new Date());
    if (!isDate(date)) refuse("the batch date must be a real date, as YYYY-MM-DD");
    const address = databaseAddress(branch, endpoint);
    const events = readEvents(file);

    client = new pg.Client({ connectionString: address, connectionTimeoutMillis: 30000, query_timeout: 60000 });
    client.on("error", () => {}); // a dropped connection also fails the query below
    await client.connect();
    await save(client, source, date, events);
    committing = true;
    const done = await client.query("commit");
    committing = false;
    if (done.command !== "COMMIT") refuse("the database didn't save it");
    console.log(`Loaded ${events.length} ${source} events on ${branch}, batch date ${date}, with one log line.`);
  } catch (err) {
    process.exitCode = 1;
    if (err instanceof Refused) console.error(`Nothing was loaded: ${err.message}.`);
    else if (committing) console.error("Not sure whether this saved: the connection failed while saving. Check the database before trying again.");
    // Only the code: full messages can include event text or the database address.
    else console.error(`Nothing was loaded: database or connection error (${err?.code ?? "no code"}).`);
  } finally {
    await client?.end().catch(() => {}); // also undoes anything unfinished
  }
}
