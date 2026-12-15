# How-it-works sketch: the brief and every follow-up

The sketch: [how-it-works.svg](how-it-works.svg). It's for Maria, the events editor, to look at before she reads the handoff note (which will sit in this folder).

AI-made: drawn by Claude (Claude Code, as SVG code) from the brief below, checked by Lee against how the job really runs. Made 2026-12-14 in four drafts. The prompts are kept here word for word. Claude drafted the brief from the job's facts; Lee approved it and each follow-up before it was drawn.

## Prompt 1: the brief

Lee asked Claude Code to draw the sketch as an SVG, then approved this brief with "draw it":

> **Brief: "How your weekly list reaches you" (for Maria)**
> - **Reader:** Maria, events editor. She's never seen the app and looks at this before the handoff note. Plain words, no tech terms (no "door", "MCP", "migration" or "database").
> - **Shape:** one left-to-right flow (stacks on a phone), five steps, each a box with an icon-free short title and one line:
>   1. **Sunday: Lee loads the week's list.** Made-up practice events, plus any flyers.
>   2. **The AI worker suggests.** It reads each event and its flyer, then suggests where it goes or flags it for Lee. It can't approve, publish or change anything.
>   3. **Lee checks every suggestion.** Only what Lee approves goes on.
>   4. **You get a link in #maria-delivery.** A read-only page with the approved list.
>   5. **You answer: Looks right, or Fix this.** Your answer goes to Lee and changes nothing on its own.
> - **After the flow, a separate box:** "You publish on the website yourself."
> - **One return arrow from step 5 to Lee**, labeled "your answer".
> - **Must not show:** the worker touching the website, flyers going to Maria, Maria's answer changing the list, or anything that looks like an official city service.
> - **Label in the corner:** "AI-made sketch (Claude), checked by Lee, Dec 2026. Practice run: Maria isn't in the channel yet."
> - **Size and look:** about 900×420, plain colors, large readable text, no fonts that need downloading.
> - **Where it lives:** `docs/` in the repo, next to the handoff note once that exists (Day 3).

**Draft 1** followed the brief. Checked against the job: one fact was off (step 4, "Get a link", read as if the delivery were automatic; Lee makes it and posts it) and step 2's bold line touched its box's edge.

## Fix 1 (Claude's own check, before Lee saw it)

> Box 4: "Get a link" becomes "Get a link from Lee… Lee sends it to #maria-delivery". Make the boxes taller so step 2's last line has room. Keep everything else the same.

**Draft 2.** Lee checked it: accurate. Then, read against the lesson's brief parts (who, must show, leave out, style), it failed the style line: the brief said "stacks on a phone" but the drawing was one 960-pixel row, so on a 375-pixel phone the text shrank to about 5 pixels.

## Follow-up 2 (approved by Lee: "yes to both")

> Make it portrait, about 420 pixels wide: the five steps stacked top to bottom with arrows down, the 'answer goes back to Lee' arrow up the side, and 'you publish' at the bottom. Text at least 15 pixels. Optionally 'flags it' → 'sets it aside for Lee' and 'read-only page' → 'a page you can read but not change'. Keep everything else the same.

**Draft 3.** Lee checked it: accurate. Then, checked against the reference build's three misses, two things were unsaid: that Maria answers once for the whole list (not once per event), and what Fix this does.

## Follow-up 3 (approved by Lee: "Go ahead, make draft 4")

> - Step 5: "Answer once for the whole list: Looks right, or Fix this with a short note saying what's wrong."
> - The note under step 5: "Your answer goes to Lee, who reads every Fix this note. It changes nothing on its own."
> - Keep everything else the same.

**Draft 4** is the sketch here. Lee read it through once more and checked it: accurate. Each fact against the running job:

| The sketch says | How the job really runs |
|---|---|
| Lee loads the week's list every Sunday, made-up practice events plus any flyers | The made-up weekly schedule; flyers load beside their events |
| The AI worker reads each event and its flyer, suggests where it goes or sets it aside; can't approve, publish or change anything | The worker's door has four abilities (read events, read a flyer, propose, ask for review) and none that writes |
| Lee checks every suggestion; only what Lee approves goes on | Approve and Reject happen only on Lee's status page; a set-aside event can't be approved as it stands |
| Lee posts a link in #maria-delivery to a page Maria can read but not change, with the approved list | Lee makes the delivery and posts it; the page has no way to change anything; flyers never reach it |
| Answer once for the whole list: Looks right, or Fix this with a short note | One answer per delivery; a later press is recorded and changes nothing; Fix this needs words |
| Your answer goes to Lee, who reads every Fix this note; it changes nothing on its own | Notes go to the Fix this queue on Lee's status page, nowhere else |
| Then you publish on the website yourself | Maria publishes outside the app |

Drafts 1–3 are kept outside the repo (`Week 11/handoff-sketch/`).
