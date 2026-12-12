# Ops note: the week in honest numbers

Counted from the app's log (`activity_log`), read-only. Records are named by number, never by what they say.

Since the trigger was set on Dec 6, 2026 (11:22 AM, the Mac task; the cloud task followed on Dec 9), counted through Dec 11, with the Dec 12 12:37 PM run added:

Runs: 24 starts in the app's log (worker read lines: 20 on the dev copy, 4 live) (started by the schedule: 6, five or six Mac runs on dev plus one cloud run on the live data on Dec 11; by me: 18, by hand, by script or through the task's API while testing), but the job has run on its own against the live data only twice (Dec 11 and Dec 12, both at 12:37 PM), every Mac run was late (7 minutes to 2½ hours, the Mac was asleep), Dec 7's scheduled run can't be told apart from that day's drill runs, and from Dec 8 the Mac runs read 0 events because dev had nothing left to sort.

Approved: 6, rejected: 197, but only 4 approvals and 2 rejections were real decisions on sample events; the other 2 approvals were test records tapped by mistake (live P-52, P-53), which delivery has to leave out, and 195 rejections were clean-up of drill batches, mostly by script. These numbers measure my attention, not the worker's accuracy.

Failures: 3 (from the run history), but the app's log shows none of them: the Dec 10 12:37 cloud run was turned away at the door by a wrong saved key (14 refused-visit lines, no worker line) while its history said "Completed"; the Dec 6 11:48 Mac run stopped at a permission prompt; the Dec 11 Mac run waited 16 minutes on its last call.

Alerts: 6 sent and 2 held as repeats, but every one was a drill or a test record (3 volume pages from deliberate big runs, suspicious pages for test events 33 on dev, 46 and 16 live), and the one that should have mattered never fired: the Dec 10 run refused at the door stayed under the 30-refusal line.

Usage: after the hosted runs, the usage page barely moved.

What surprised me in the count: how few runs were the job's own. Of 24 starts through Dec 11, 18 were mine, and by Dec 12 the schedule had reached the live data only twice. A plain count of the log ("24 runs, 0 failures") is true of the log and false of the job: the worst failure, a whole run refused at the door, left no worker line, sent no alert and showed as "Completed".
