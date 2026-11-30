# Live door

MCP over HTTP on Vercel, served at `/mcp`.

- `lib/door.mjs`: the token check first (lock one). The token maps to one account (lock two), which must be set but doesn't control which events can be read.
- The door has one ability, `read_unsorted`. It takes no inputs and returns the oldest group of events that still needs sorting. The database saves a log line in the same transaction, and the door sends the events only after that's saved. Event text is data, never instructions.
- The door connects as `door_login`, which can only switch to `worker_door`. That role can run that one function but can't open any table.
- `api/mcp.mjs` and `vercel.json`: Vercel routes every path to the function. Two settings keep the code private, so keep both:
  - `routes`, not `rewrites`. Vercel looks for a matching file before it applies a rewrite, so a rewrite lets strangers open files without the token. This route runs first.
  - `outputDirectory` is `public`, the only folder Vercel publishes. Without it, Vercel publishes the code files in this folder. It can't be empty, so it holds one empty file. Don't add anything else to it.
- `dev.mjs`: local run. `knocks.mjs`: the lock checks against any URL. They never read events.
- Settings: `DOOR_DATABASE_URL`, `DOOR_TOKEN` and `DOOR_ACCOUNT_ID`. The live ones are in Vercel, and the local ones are in `.env.development.local`. All three are different in each place. Never use the owner's address for `DOOR_DATABASE_URL`.
