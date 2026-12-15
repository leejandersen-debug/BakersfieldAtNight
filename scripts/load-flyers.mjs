// Loads flyers (pictures) onto events marked test, all together with one log line, or saves nothing.
//   npm run load:flyers:dev -- <endpoint> <manifest>
//   npm run load:flyers:main -- <endpoint> <manifest>
// Each load needs approval: flyers can't be deleted or changed.
//
// - <endpoint> is the first part of the Neon address (ep-…, without -pooler), as in load-events.
// - <manifest> is a JSON list of {"event_id": n, "file": "<path>"}, kept outside the repo. Each file
//   is a path relative to the manifest, also outside the repo. Pictures never go in the repo.
// - Only events marked test, with no flyer yet. The file type comes from the file's first bytes,
//   never its name; the database checks it again. At most 2 MB each, at most 20 per load.
// Shows event ids and file types only, never a file name or anything in a picture.
import { readFileSync, realpathSync, statSync } from "node:fs";
import { dirname, relative, isAbsolute, sep, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import pg from "pg";
import { databaseAddress, Refused } from "./lib/load-events.mjs";

const MAX_FLYERS = 20;
const MAX_PICTURE = 2 * 1024 * 1024;
const refuse = (why) => { throw new Refused(why); };
const repo = realpathSync(dirname(dirname(fileURLToPath(import.meta.url))));

function outsideRepo(file, what) {
  let real;
  try { real = realpathSync(file); } catch { refuse(`can't find ${what}`); }
  const rel = relative(repo, real);
  if (!(rel === ".." || rel.startsWith(".." + sep) || isAbsolute(rel))) refuse(`${what} must stay outside the repo`);
  if (!statSync(real).isFile()) refuse(`${what} isn't a file`);
  return real;
}

function fileType(bytes) {
  const starts = (hex, at = 0) => bytes.subarray(at, at + hex.length / 2).toString("hex") === hex;
  if (starts("89504e470d0a1a0a")) return "png";
  if (starts("ffd8ff")) return "jpeg";
  if (starts("47494638")) return "gif";
  if (starts("52494646") && starts("57454250", 8)) return "webp";
  return null;
}

function readManifest(file) {
  const real = outsideRepo(file, "the manifest");
  let list;
  try { list = JSON.parse(readFileSync(real, "utf8")); } catch { refuse("the manifest isn't valid JSON"); }
  if (!Array.isArray(list) || list.length < 1 || list.length > MAX_FLYERS) refuse(`the manifest must list 1 to ${MAX_FLYERS} flyers`);
  const seen = new Set();
  return list.map((f, i) => {
    const bad = (why) => refuse(`flyer ${i + 1}: ${why}`);
    if (typeof f !== "object" || f === null || Array.isArray(f)) bad("isn't an entry");
    if (Object.keys(f).some((k) => k !== "event_id" && k !== "file")) bad("allowed fields are event_id and file");
    if (!Number.isSafeInteger(f.event_id) || f.event_id < 1) bad("event_id must be a positive whole number");
    if (seen.has(f.event_id)) bad("that event is listed twice");
    seen.add(f.event_id);
    if (typeof f.file !== "string" || f.file === "") bad("file is missing");
    const path = outsideRepo(resolve(dirname(real), f.file), `flyer ${i + 1}'s file`);
    if (statSync(path).size > MAX_PICTURE) bad("the picture is larger than 2 MB");
    const bytes = readFileSync(path);
    const type = fileType(bytes);
    if (!type) bad("isn't a PNG, JPEG, GIF or WebP picture");
    return { event_id: f.event_id, type, bytes };
  });
}

const [branch, endpoint, manifest, ...extra] = process.argv.slice(2);
let client;
let committing = false;
try {
  if (!endpoint || !manifest || extra.length) refuse("usage: npm run load:flyers:<dev|main> -- <endpoint> <manifest>");
  const address = databaseAddress(branch, endpoint);
  const flyers = readManifest(manifest);

  client = new pg.Client({ connectionString: address, connectionTimeoutMillis: 30000, query_timeout: 60000 });
  client.on("error", () => {}); // a dropped connection also fails the query below
  await client.connect();
  await client.query("begin");
  await client.query("set local statement_timeout = '30s'");
  for (const f of flyers) {
    const { rows } = await client.query(
      "select source, exists (select 1 from flyers where event_id = $1) as has from events where id = $1 for share",
      [f.event_id]);
    if (!rows.length) refuse(`there is no event ${f.event_id}`);
    if (rows[0].source !== "test") refuse(`event ${f.event_id} isn't marked test`);
    if (rows[0].has) refuse(`event ${f.event_id} already has a flyer`);
    await client.query("insert into flyers (event_id, file_type, picture) values ($1, $2, $3)", [f.event_id, f.type, f.bytes]);
  }
  await client.query(
    "insert into activity_log (actor, action, target, row_count) values ('owner', 'load-flyers', 'events', $1)",
    [flyers.length]);
  committing = true;
  const done = await client.query("commit");
  committing = false;
  if (done.command !== "COMMIT") refuse("the database didn't save it");
  console.log(`Loaded ${flyers.length} flyers on ${branch} (${flyers.map((f) => `event ${f.event_id}: ${f.type}`).join(", ")}), with one log line.`);
} catch (err) {
  process.exitCode = 1;
  if (err instanceof Refused) console.error(`Nothing was loaded: ${err.message}.`);
  else if (committing) console.error("Not sure whether this saved: the connection failed while saving. Check the database before trying again.");
  else console.error(`Nothing was loaded: database or connection error (${err?.code ?? "no code"}).`);
} finally {
  await client?.end().catch(() => {});
}
