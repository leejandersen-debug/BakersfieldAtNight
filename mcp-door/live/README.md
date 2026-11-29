# Live door

MCP over HTTP on Vercel, served at `/mcp`.

- `lib/door.mjs`: the token check first (lock one). The token maps to one account (lock two). The door has no abilities.
- `api/mcp.mjs` and `vercel.json`: Vercel routes every path to the function. Two settings keep the code private, so keep both:
  - `routes`, not `rewrites`. Vercel looks for a matching file before it applies a rewrite, so a rewrite lets strangers open files without the token. This route runs first.
  - `outputDirectory` is `public`, the only folder Vercel publishes. Without it, Vercel publishes the code files in this folder. It can't be empty, so it holds one empty file. Don't add anything else to it.
- `dev.mjs`: local run. `knocks.mjs`: the lock checks against any URL.
- Settings live only in Vercel's environment: `DATABASE_URL`, `DOOR_TOKEN`, `DOOR_ACCOUNT_ID`.
