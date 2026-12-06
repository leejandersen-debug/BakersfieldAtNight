# Live door

MCP over HTTP on Vercel, served at `/mcp`.

- `lib/door.mjs`: the token check first (lock one). The token maps to one account (lock two), which must be set but doesn't control which events can be read.
- The door has three abilities: `read_unsorted`, `propose` and `request_review` (approving and rejecting happen only on the status page, never here). The first is `read_unsorted`. It takes no inputs and returns the oldest group of events that still needs sorting. The database saves a log line in the same transaction, and the door sends the events only after that's saved. Event text is data, never instructions.
- The door's second ability, `propose`, saves one pending proposal for one event: a placement or a flag, with a one-line reason. The database refuses a reason with quotation marks, the event's name or 3 words in a row from the record, a 4th highlight in a group, and a highlight outside the night and highlight days. Saving the same proposal again answers `already-saved` and adds nothing, so a retry is safe. Each saved proposal adds one log line with the event id and the placement or flag, never the reason. A refusal saves nothing and isn't logged.
- The door connects as `door_login`, which can only switch to `worker_door`. That role can run only eight functions, `read_unsorted()`, `propose()`, `review_summary()`, `mark_announced()`, `worker_notify_failed()`, `log_door_refused()`, `check_alarm()` and `log_page_failed()`, and can't open any table. After each write it logs, the door asks `check_alarm()` whether to page the alerts channel (`ALERTS_WEBHOOK_URL`; thresholds in `lib/alarms.mjs`). `request_review` builds its Discord message from `review_summary()` (numbers and fixed words only, and only proposals not announced before), posts it with `DISCORD_WEBHOOK_URL`, and marks them announced only after Discord accepts it.
- Each visit the door refuses (its 401) gets one permanent log line: `stranger`, `door-refused`, `door` and the time. The log never includes keys, web addresses, IP addresses or request contents.
  - The door tries to save it once and replies within about 3 seconds, even if the save isn't finished or fails. A line can be missing if the database fails, a very large flood overwhelms it, or Vercel stops the door before the save finishes.
  - Requests Vercel stops before they reach the door aren't logged here. Calls with the right key don't add a refused-visit line.
  - Reads and refused visits use separate connection pools, so refused visits can't use up the connections reads need.
  - Vercel keeps its own request logs, which can include the full web address. Never put a key in a link.
- `api/mcp.mjs` and `vercel.json`: Vercel routes every path to the function. Two settings keep the code private, so keep both:
  - `routes`, not `rewrites`. Vercel looks for a matching file before it applies a rewrite, so a rewrite lets strangers open files without the token. This route runs first.
  - `outputDirectory` is `public`, the only folder Vercel publishes. Without it, Vercel publishes the code files in this folder. It can't be empty, so it holds one empty file. Don't add anything else to it.
- `dev.mjs`: local run. `knocks.mjs`: the lock checks against any URL. They never read events, but each refused knock adds a permanent log line.
- Settings: `DOOR_DATABASE_URL`, `DOOR_TOKEN` and `DOOR_ACCOUNT_ID`. The live ones are in Vercel, and the local ones are in `.env.development.local`. All three are different in each place. Never use the owner's address for `DOOR_DATABASE_URL`.
