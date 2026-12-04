# What broke

One line per break or surprise, from Week 11 to Week 12, with the date (Pacific time). Newest at the bottom. Records are named by id only.

- **2026-11-29:** A push that changed only `DECISIONS.md` deployed both Vercel projects without approval. Both had been connected to GitHub, and I relied on an earlier check. Fixed by disconnecting both; now both Git links are checked before every push.
- **2026-11-29:** The door's live test logged two more refused visits than planned. Vercel's own automatic visits after each door deployment reach the door, so expect about two extra `door-refused` lines per door deployment.
- **2026-12-03:** The worker's practice run was refused permission to write its report. Claude Code checks file-writing permission under the name `Edit`, not `Write`. The practice run caught it before any data was touched.
- **2026-12-03:** The lockdown check showed that a worker limited to three `sleep` commands could still read any file in the repo and run any read-only shell command, which could have reached the `.env` files. "Through the door, nothing else" was only words until the worker lost its shell and got its own empty folder.
- **2026-12-03:** The worker has no clock, so its first report gave no start or finish time. Now the run prompt gives the start time, and the log's last line gives the finish.
- **2026-12-03:** The run's progress display flagged the worker's own files as "outside its own folder." macOS gives the temporary folder two names (`/var/…` and `/private/var/…`). A false alarm, fixed by comparing real paths.
- **2026-12-03:** My own rules echoed the records. The nightlife edge repeated 3 words from event 14's listing (the worker then repeated them in its report), and the missing-details edge quoted event 15's wording. I wrote both while looking at the data. Both are reworded, and `worker/RULES.md` is now scanned against every event file.
- **2026-12-03:** The first real run on `dev` (10 events) went cleanly: all 10 proposals matched the answer key. I expected the 3-words-in-a-row check to refuse at least one reason, or the worker to stumble over the dance social with a lesson; neither happened.
