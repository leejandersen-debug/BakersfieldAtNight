# Live door

MCP over HTTP on Vercel, served at `/mcp`.

- `lib/door.mjs`: the token check first (lock one). The token maps to one account (lock two). The door has no abilities.
- `api/mcp.mjs` and `vercel.json`: Vercel routes every path to the function.
- `dev.mjs`: local run. `knocks.mjs`: the lock checks against any URL.
- Settings live only in Vercel's environment: `DATABASE_URL`, `DOOR_TOKEN`, `DOOR_ACCOUNT_ID`.
