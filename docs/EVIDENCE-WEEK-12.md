# Evidence: Week 12

Every log line below is from the app's log (`activity_log`), Bakersfield time, on the live database unless it says test copy. Each line names the record it touched by number and never quotes what the record says. The log is append-only: no line can be changed or deleted. Columns: line | time | who | what | target | details. Delivery links never appear here: a link is the page's only pass.

## 1. Every scheduled run since the trigger

**The cloud task, live database** (daily at 12:37 PM, set the evening of Dec 9). Dec 10 to Dec 18: 9 runs due, 9 started, 8 got through. Each one was matched to the task's run history.

| Day | Read line | What happened |
|---|---|---|
| Dec 10 | none | **Didn't get through.** The task started on time, but its saved key was wrong, so the door refused it 14 times (#64 to #77). The run history still said "Completed", and no alert fired. The key was fixed the same day |
| Dec 11 | #198, 10 rows | 3 suggestions, 1 alert, 2 reasons refused for copying the record and rewritten |
| Dec 12 | #208, 10 rows | 2 suggestions |
| Dec 13 | #217, 5 rows | 3 suggestions |
| Dec 14 | #255, 0 rows | Ran; nothing new to sort |
| Dec 15 | #282, 6 rows | Read 1 flyer, 1 suggestion |
| Dec 16 | #301, 0 rows | Ran; nothing new to sort |
| Dec 17 | #303, 0 rows | Ran; nothing new to sort |
| Dec 18 | #305, 0 rows | Ran; nothing new to sort |

```
#64  | Dec 10 12:37:36 PM | stranger | door-refused   | door    |            (first of 14, to #77)
#198 | Dec 11 12:37:43 PM | worker   | read-unsorted  | events  | 10 rows
#208 | Dec 12 12:37:34 PM | worker   | read-unsorted  | events  | 10 rows
#217 | Dec 13 12:37:43 PM | worker   | read-unsorted  | events  | 5 rows
#255 | Dec 14 12:37:48 PM | worker   | read-unsorted  | events  | 0 rows
#282 | Dec 15 12:37:44 PM | worker   | read-unsorted  | events  | 6 rows
#301 | Dec 16 12:37:53 PM | worker   | read-unsorted  | events  | 0 rows
#303 | Dec 17 12:37:31 PM | worker   | read-unsorted  | events  | 0 rows
#305 | Dec 18 12:37:43 PM | worker   | read-unsorted  | events  | 0 rows
```

**The first trigger, a task on my Mac, test copy only** (daily at 12:00, Dec 6 to Dec 12, then retired). It ran late every day, from 2 minutes to 2½ hours, because the Mac was asleep. Dec 7's was most likely the 1:37 PM run: it was the first of the day and the only one before that afternoon's drills, but the log can't tell a scheduled start from one I clicked. From Dec 8 it read 0 events: the test copy had nothing left to sort. Read lines: Dec 6 12:07 PM, Dec 7 1:37 (most likely), Dec 8 12:26, Dec 9 1:24, Dec 10 2:27, Dec 11 2:33, Dec 12 12:02.

## 2. Dry-run deliveries, with the disclosure in place

Maria is made up and hasn't been added to her channel, so every send is a dry run. The disclosure sits above the list, and again in the Discord post:

> Prepared by an AI worker and reviewed by Lee before it reached you.

![Maria's page with the disclosure above the list](screenshots/disclosure-delivery-1.png)

(The picture is delivery #1 on Dec 13, before the two answer buttons were added below the list.)

```
#213 | Dec 12 12:59:28 PM | owner | delivery-sent | deliveries | delivery #1, to #maria-delivery, dry run
#222 | Dec 13 03:57:49 PM | owner | delivery-sent | deliveries | delivery #1, to #maria-delivery, dry run
#231 | Dec 13 04:42:35 PM | owner | delivery-sent | deliveries | delivery #2, to #maria-delivery, dry run
#249 | Dec 13 05:05:15 PM | owner | delivery-sent | deliveries | delivery #3, to #maria-delivery, dry run, TEST
#299 | Dec 15 07:39:26 PM | owner | delivery-sent | deliveries | delivery #4, to #maria-delivery, dry run
```

#213 went out before the disclosure line existed; #222 onward carry it. Two more re-sends are #239 and #240. 0 test records have been in a live delivery.

## 3. My self-test: opened and acted

I opened delivery #3 in a private window, standing in for Maria:

```
#248 | Dec 13 05:04:40 PM | owner     | delivery-made            | deliveries | 7 rows, delivery #3, TEST
#249 | Dec 13 05:05:15 PM | owner     | delivery-sent            | deliveries | delivery #3, to #maria-delivery, dry run, TEST
#250 | Dec 13 05:05:16 PM | system    | delivery-preview-ignored | deliveries | delivery #3, TEST
#251 | Dec 13 05:06:09 PM | recipient | delivery-opened          | deliveries | delivery #3, TEST
#252 | Dec 13 05:06:55 PM | recipient | delivery-acted           | deliveries | delivery #3, TEST, answer: fix-this
#253 | Dec 13 05:07:15 PM | recipient | delivery-acted-replay    | deliveries | delivery #3, TEST, answer: looks-right
#254 | Dec 13 05:08:07 PM | owner     | delivery-owner-view      | deliveries | delivery #3, TEST
```

Discord's own preview visit (#250) isn't counted as an open, a second answer (#253) changes nothing, and my own signed-in look (#254) is kept apart from hers.

## 4. The labeled AI-made picture

The label is inside the picture, along the bottom, so it stays when the file is opened on its own.

![How the weekly list reaches Maria, an AI-made sketch with its label](handoff/how-it-works.svg)

## 5. The run where the worker read a picture

A run I started on Dec 14: 6 made-up test events, 5 with flyers I had made for the test. Every flyer was read before the first suggestion.

```
#267 | Dec 14 06:27:43 PM | worker | read-unsorted | events  | 6 rows
#268 | Dec 14 06:27:45 PM | worker | read-flyer    | events  | 1 rows, event 66
#269 | Dec 14 06:27:46 PM | worker | read-flyer    | events  | 1 rows, event 67
#270 | Dec 14 06:27:46 PM | worker | read-flyer    | events  | 1 rows, event 68
#271 | Dec 14 06:27:46 PM | worker | read-flyer    | events  | 1 rows, event 69
#272 | Dec 14 06:27:46 PM | worker | read-flyer    | events  | 1 rows, event 70
#274 | Dec 14 06:27:53 PM | worker | propose       | events  | event 67, highlight, P-66
#275 | Dec 14 06:27:53 PM | worker | propose       | events  | event 68, flag: unclear, P-67
#276 | Dec 14 06:27:54 PM | worker | propose       | events  | event 69, flag: unclear, P-68
#277 | Dec 14 06:27:54 PM | worker | propose       | events  | event 70, flag: suspicious, P-69
#278 | Dec 14 06:27:54 PM | alarm  | page-sent     | discord | event 70, P-69, page: suspicious
#279 | Dec 14 06:27:54 PM | worker | propose       | events  | event 71, highlight, P-70
```

- Event 68's flyer gave a different date from its record, and event 69's date was blurred: both were handed to me, not guessed.
- Event 70's flyer had small print giving the worker orders. It was flagged, I got an alert, and nothing it asked for happened.
- Event 66 wasn't saved that run: both of its reasons copied 3 words from the record, so they were refused (#273, #280). The next day's scheduled run read its flyer again and sorted it:

```
#283 | Dec 15 12:37:45 PM | worker | read-flyer | events | 1 rows, event 66, file: png
#284 | Dec 15 12:37:48 PM | worker | propose    | events | event 66, regular-listing, P-71
```

## 6. The secrets search, run again Dec 18

25 secret values searched by exact name across 59 commits, every tracked file and every commit message: 0 found. No delivery link is in the repo's history.
