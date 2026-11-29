// The live door: MCP over HTTP (stateless, JSON responses), behind two locks.
//
// Lock one: every request must carry "Authorization: Bearer <DOOR_TOKEN>". Anything else gets
//   401 {"error":"unauthorized"} and nothing more: no tool list, no service name, no detail.
// Lock two: the token maps to exactly one account (DOOR_ACCOUNT_ID). Database reads
//   run as that account (asAccount). No input can name another account.
//
// Settings (environment only, never committed):
//   DATABASE_URL     Neon connection string (pooled on Vercel)
//   DOOR_TOKEN       the long random credential callers must present (at least 32 characters)
//   DOOR_ACCOUNT_ID  the profile id the token maps to
//
// Read-only: every query runs in BEGIN READ ONLY, as role app_rw (so row-level security applies),
// with app.user_id set to the door's account.

import { createHash, timingSafeEqual } from "node:crypto";
import pg from "pg";

// No abilities yet: the menu is empty.
const TOOLS = [];

// ---------------------------------------------------------------------------
// Settings and database
// ---------------------------------------------------------------------------
const log = (...a) => console.error("[door]", ...a);
const sha256 = (s) => createHash("sha256").update(s, "utf8").digest();

const TOKEN = process.env.DOOR_TOKEN ?? "";
const ACCOUNT = process.env.DOOR_ACCOUNT_ID ?? "";
const TOKEN_HASH = TOKEN.length >= 32 ? sha256(TOKEN) : null;
if (!TOKEN_HASH) log("DOOR_TOKEN is missing or shorter than 32 characters; every request will be refused.");
if (!ACCOUNT) log("DOOR_ACCOUNT_ID is missing; every request will be refused.");

function withVerifyFull(connectionString) {
  try {
    const url = new URL(connectionString);
    if (["require", "prefer", "verify-ca"].includes(url.searchParams.get("sslmode") ?? "")) url.searchParams.set("sslmode", "verify-full");
    return url.toString();
  } catch {
    return connectionString; // never let a parse error print the password
  }
}

let pool = null;
export function getPool() {
  if (!pool && process.env.DATABASE_URL) {
    pool = new pg.Pool({
      connectionString: withVerifyFull(process.env.DATABASE_URL),
      max: 3,
      idleTimeoutMillis: 30000,
      allowExitOnIdle: true,
      statement_timeout: 10000,
      options: "-c default_transaction_read_only=on",
      application_name: "bakersfield-door",
    });
    pool.on("error", (err) => log("idle client error:", err.message));
  }
  return pool;
}

async function asAccount(sql, params) {
  const db = getPool();
  if (!db) throw new Error("DATABASE_URL is not set");
  const client = await db.connect();
  try {
    await client.query("begin read only");
    await client.query("set local role app_rw");
    await client.query("select set_config('app.user_id', $1, true)", [ACCOUNT]);
    const { rows } = await client.query(sql, params);
    await client.query("commit");
    return rows;
  } catch (err) {
    await client.query("rollback").catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

// No prototype, so a call to an inherited name like "toString" is an unknown tool.
const HANDLERS = Object.create(null);

// ---------------------------------------------------------------------------
// MCP JSON-RPC
// ---------------------------------------------------------------------------
const ok = (id, result) => ({ jsonrpc: "2.0", id, result });
const err = (id, code, message) => ({ jsonrpc: "2.0", id, error: { code, message } });

async function handleMessage(msg) {
  const { id, method, params } = msg ?? {};
  const isNotification = id === undefined || id === null;
  switch (method) {
    case "initialize":
      return ok(id, {
        protocolVersion: params?.protocolVersion || "2025-06-18",
        capabilities: { tools: {} },
        serverInfo: { name: "bakersfield-door", version: "1.0.0" },
      });
    case "ping":
      return ok(id, {});
    case "tools/list":
      return ok(id, { tools: TOOLS });
    case "tools/call": {
      const handler = HANDLERS[params?.name];
      if (!handler) return err(id, -32602, `Unknown tool: ${params?.name}`);
      try {
        const result = await handler(params.arguments || {});
        return ok(id, { content: [{ type: "text", text: JSON.stringify(result, null, 2) }], structuredContent: result });
      } catch (e) {
        // Input mistakes are safe to explain; database errors are logged, not returned.
        const safe = e?.message && !e.code ? e.message : "The request failed.";
        if (e?.code) log("query error:", e.code, e.message);
        return ok(id, { content: [{ type: "text", text: `Error: ${safe}` }], isError: true });
      }
    }
    default:
      return isNotification ? null : err(id, -32601, `Method not found: ${method}`);
  }
}

// ---------------------------------------------------------------------------
// HTTP: lock one first, then the protocol.
// ---------------------------------------------------------------------------
const json = (status, body) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

function authorized(request) {
  if (!TOKEN_HASH || !ACCOUNT) return false;
  const header = request.headers.get("authorization") ?? "";
  const m = /^Bearer (.+)$/.exec(header);
  if (!m) return false;
  return timingSafeEqual(sha256(m[1]), TOKEN_HASH);
}

export async function handleRequest(request) {
  if (!authorized(request)) return json(401, { error: "unauthorized" });

  if (request.method !== "POST") return new Response(null, { status: 405, headers: { allow: "POST" } });

  let msg;
  try {
    msg = await request.json();
  } catch {
    return json(400, err(null, -32700, "Parse error"));
  }
  if (Array.isArray(msg)) return json(400, err(null, -32600, "Batch requests are not supported"));

  const reply = await handleMessage(msg);
  if (reply === null) return new Response(null, { status: 202 });
  return json(200, reply);
}
