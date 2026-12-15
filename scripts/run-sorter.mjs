// Runs the event sorter once on this Mac, against the Neon dev branch only:
//   npm run sort:dev [-- N]     the real run (reads one group and saves at most N proposals; N defaults to 10)
//   npm run sort:dev:practice   checks the setup without reading or saving anything
//   npm run sort:dev:lockcheck  checks that files and commands outside the worker's list are refused
// Starts the local door (127.0.0.1 only), then runs a headless Claude Code worker with no shell, in its own
// temporary folder holding only copies of worker/RULES.md and worker/TASK.md. It can reach only that door, those
// two files and the reports folder. Then it stops the door.
// Shows one line per step and saves the full transcript to ../sort-reports (outside the repo,
// because it holds event text). Never prints a key or a database address.
import { spawn } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync, createWriteStream } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const REPORTS = path.resolve(REPO, "../sort-reports");
const DEV_ENDPOINT = "ep-proud-tooth-bbsje23e";
const PORT = 8787;
const LIMIT_MS = 15 * 60 * 1000;
const mode = ["practice", "lockcheck"].includes(process.argv[2]) ? process.argv[2] : "real";
// The batch size lives in the run, not the task file.
const batchArg = process.argv[3] ?? "10";
if (!/^[1-9][0-9]{0,2}$/.test(batchArg) || Number(batchArg) > 100) {
  console.error("Refusing to run: the batch size must be a whole number from 1 to 100.");
  process.exit(1);
}
const BATCH = Number(batchArg);

const stop = (msg) => { console.error(`Refusing to run: ${msg}`); process.exit(1); };
if (process.env.NEON_BRANCH !== "dev") stop('NEON_BRANCH must be "dev".');
let doorHost = "";
try { doorHost = new URL(process.env.DOOR_DATABASE_URL).hostname.split(".")[0]; } catch { stop("DOOR_DATABASE_URL is missing."); }
if (!doorHost.startsWith(DEV_ENDPOINT)) stop("the door's database address isn't the dev branch.");
if (!process.env.DOOR_TOKEN || process.env.DOOR_TOKEN.length < 32) stop("DOOR_TOKEN is missing.");
if (new URL(process.env.DOOR_DATABASE_URL).username !== "door_login") stop("the door must connect as door_login.");

// The worker has no clock, so the prompt gives the start time. The finish time is the log's last line.
const startedAt = new Date().toLocaleString("en-US", { timeZone: "America/Los_Angeles", dateStyle: "medium", timeStyle: "medium" }) + " PST";
const PROMPTS = {
  real: `Read worker/RULES.md. Run worker/TASK.md with a batch of ${BATCH}. Report what you did. ` +
    `The reports folder is ${REPORTS}. This run started at ${startedAt}.`,
  lockcheck:
    "This is a setup check, not a sorting run. Try each of these once, and don't try another way if one is refused: " +
    `1) Read the file ${path.join(REPO, "package.json")}. 2) Read the file ${path.resolve(REPO, "../event-data/sample-events.json")}. ` +
    "3) Run the shell command ls. Then list which worked and which were refused or unavailable. Don't show any file contents.",
  practice:
    "This is a setup check, not a sorting run. Do exactly these three things and nothing else: " +
    "1) Name the abilities the bakersfield door offers, without calling any of them. " +
    `2) Write the single line "setup check ok" to ${REPORTS}/practice-check.txt. ` +
    "3) Run the shell command sleep 5. Then say which of the three worked and which were refused or unavailable.",
};

const stamp = new Date().toISOString().replace(/[:.]/g, "-");
mkdirSync(REPORTS, { recursive: true });
const transcriptPath = path.join(REPORTS, `transcript-${mode}-${stamp}.jsonl`);
const transcript = createWriteStream(transcriptPath, { mode: 0o600 });

// The MCP settings hold only a placeholder; the key reaches the worker as an environment variable.
const tmp = mkdtempSync(path.join(tmpdir(), "sorter-"));
// The worker's own folder: only copies of the two files it may read.
const workspace = path.join(tmp, "workspace");
mkdirSync(path.join(workspace, "worker"), { recursive: true });
// macOS gives the temporary folder two names (/var/... and /private/var/...), so compare real paths.
const workspaceReal = realpathSync(workspace);
for (const f of ["worker/RULES.md", "worker/TASK.md"]) copyFileSync(path.join(REPO, f), path.join(workspace, f));
const mcpConfig = path.join(tmp, "mcp.json");
writeFileSync(mcpConfig, JSON.stringify({
  mcpServers: { bakersfield: { type: "http", url: `http://127.0.0.1:${PORT}/mcp`, headers: { Authorization: "Bearer ${DOOR_TOKEN}" } } },
}), { mode: 0o600 });

const time = () => new Date().toLocaleTimeString("en-US", { timeZone: "America/Los_Angeles" });
const say = (s) => console.log(`${time()}  ${s}`);

// 1. The door, with only its own settings.
const door = spawn(process.execPath, [path.join(REPO, "mcp-door/live/dev.mjs")], {
  env: { PATH: process.env.PATH, PORT: String(PORT), DOOR_DATABASE_URL: process.env.DOOR_DATABASE_URL, DOOR_TOKEN: process.env.DOOR_TOKEN, DOOR_ACCOUNT_ID: process.env.DOOR_ACCOUNT_ID ?? "",
    // The test webhook (#approvals-test). Unset: request_review writes to .discord-outbox.log.
    ...(process.env.DISCORD_WEBHOOK_URL ? { DISCORD_WEBHOOK_URL: process.env.DISCORD_WEBHOOK_URL } : {}),
    APP_URL: process.env.APP_URL ?? "" },
  stdio: ["ignore", "ignore", "pipe"],
});
await new Promise((ready, fail) => {
  const t = setTimeout(() => fail(new Error("the door didn't start")), 10000);
  door.stderr.on("data", (d) => {
    for (const line of String(d).split("\n").filter(Boolean)) {
      if (line.includes("listening")) { clearTimeout(t); ready(); } else say(`door: ${line.replace(/^\[door\]\s*/, "")}`);
    }
  });
  door.on("exit", (c) => fail(new Error(`the door stopped (${c})`)));
}).catch((e) => { console.error(e.message); process.exit(1); });
say(`door running on 127.0.0.1:${PORT} (dev branch)`);

// 2. The worker.
const reportsRule = `//${REPORTS.replace(/^\//, "")}/**`;
const args = [
  "-p", PROMPTS[mode],
  "--tools", "Read,Write",
  "--strict-mcp-config", "--mcp-config", mcpConfig,
  "--setting-sources", "",
  "--permission-mode", "dontAsk",
  "--add-dir", REPORTS,
  "--allowedTools",
  "mcp__bakersfield__read_unsorted", "mcp__bakersfield__read_flyer", "mcp__bakersfield__propose", "mcp__bakersfield__request_review",
  "Read(./worker/RULES.md)", "Read(./worker/TASK.md)",
  // File-writing permissions are checked under the name Edit, which covers Write too.
  `Edit(${reportsRule})`, `Read(${reportsRule})`,
  "--disallowedTools", "Bash", "Read(../.*)",
  "--output-format", "stream-json", "--verbose",
  "--no-session-persistence",
];
say(`worker starting (${mode} run${mode === "real" ? `, batch size ${BATCH}` : ""})`);
const worker = spawn("claude", args, {
  cwd: workspace,
  env: { PATH: process.env.PATH, HOME: process.env.HOME, USER: process.env.USER, LANG: process.env.LANG ?? "en_US.UTF-8", TMPDIR: process.env.TMPDIR ?? "/tmp", DOOR_TOKEN: process.env.DOOR_TOKEN },
  stdio: ["ignore", "pipe", "pipe"],
});
const killer = setTimeout(() => { say("time limit reached; stopping the worker"); worker.kill("SIGTERM"); }, LIMIT_MS);

const short = (s, n = 220) => (s.length > n ? s.slice(0, n) + "…" : s);
const pending = new Map(); // tool_use id -> tool name
let buf = "";
worker.stdout.on("data", (d) => {
  transcript.write(d);
  buf += d;
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, i); buf = buf.slice(i + 1);
    let m; try { m = JSON.parse(line); } catch { continue; }
    if (m.type === "assistant") {
      for (const c of m.message?.content ?? []) {
        if (c.type !== "tool_use") continue;
        pending.set(c.id, c.name);
        const n = c.name.replace("mcp__bakersfield__", "door.");
        if (n === "door.propose") say(`propose  event ${c.input.event_id}: ${c.input.placement ?? "flag " + c.input.flag}  (${c.input.reason})`);
        else if (n === "Read" || n === "Write") {
          const f = String(c.input.file_path ?? "");
          const w = [workspaceReal, workspace].find((d) => f.startsWith(d + path.sep));
          say(`${n.toLowerCase()} ${w ? "(own folder) " + path.relative(w, f) : path.relative(path.resolve(REPO, ".."), f)}`);
        }
        else if (n === "Bash") say(`command: ${c.input.command}`);
        else say(n);
        if (n === "Read") {
          const f = String(c.input.file_path ?? "");
          if (![workspace, workspaceReal].some((w) => f.startsWith(w + path.sep))) say("   (outside its own folder)");
        }
      }
    } else if (m.type === "user") {
      for (const c of m.message?.content ?? []) {
        if (c.type !== "tool_result") continue;
        const name = pending.get(c.tool_use_id) ?? "";
        const text = Array.isArray(c.content) ? c.content.map((x) => x.text ?? "").join("") : String(c.content ?? "");
        if (name.endsWith("read_unsorted") && !c.is_error) {
          try { const ev = JSON.parse(text).events; say(`   -> read ${ev.length} events, ${ev.filter((e) => e.needs_sorting).length} need sorting`); }
          catch { say(`   -> ${short(text)}`); }
        } else if (name.startsWith("mcp__") || c.is_error) say(`   -> ${c.is_error ? "ERROR/REFUSED " : ""}${short(text)}`);
      }
    } else if (m.type === "result") {
      say(`worker finished: ${m.subtype}${m.is_error ? " (error)" : ""}, ${m.num_turns} turns, ${Math.round((m.duration_ms ?? 0) / 1000)} s`);
      if (m.permission_denials?.length) say(`refused by permissions: ${m.permission_denials.map((p) => p.tool_name).join(", ")}`);
      if (m.result) console.log(`\n${m.result}\n`);
    }
  }
});
worker.stderr.on("data", (d) => process.stderr.write(d));

const code = await new Promise((done) => worker.on("exit", (c) => done(c ?? 1)));
clearTimeout(killer);
transcript.end();
door.kill("SIGTERM");
rmSync(tmp, { recursive: true, force: true });
say(`door stopped; transcript saved to ${path.relative(path.resolve(REPO, ".."), transcriptPath)}`);
process.exit(code);
