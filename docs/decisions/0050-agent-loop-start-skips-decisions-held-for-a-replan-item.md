# 0050: A start on a waiting run counts a decision held for a replan item as nothing new

Date: 2026-12-19

Supersedes the part of [0006](0006-agent-loop-start-on-a-waiting-run-writes-nothing-without-an-answer.md) that defines what is new: a decision closed, answered or cancelled, that isn't marked read. The rest of 0006 stands.

## Context

Since PR 182, reconcile skips an answered decision linked as blocking an open replan item until the item closes, and the check for answers keeps that decision's ID, so a check that finds only kept IDs found nothing new. The kept IDs live in the parent's context, and a fresh start has none.

Take replan item R, blocked by D1, answered, and by D2, still open, with nothing else running. The run waits only on the human and stops with `Stopped: waiting`. Under 0006, every start after that counts D1 as new, since it is closed and has no `loop-read`. So each start posts a round comment, sets the goal item back to working, takes a round that skips D1 again and reads no answer, and posts a new `Stopped: waiting` comment, until D2 is answered. The start condition's stop clause counts D1 as new too. That breaks 0006's promise that a goal left waiting gains no comments while nobody answers. Issue 186, from the cold review of PR 182, asked for the fix below.

## Choice

- A `Stopped: waiting` stop comment lists the decisions the newest round's reconcile skipped because they block an open replan item, the IDs the run keeps for that, on a line of its own: `Held for a replan item: <ID>, <ID>`, each by the ID the check for answers shows for it. It lists only decisions still closed and unread at the stop, and only those whose replan item is blocked by nothing still open but decisions the human hasn't closed. It leaves off the decisions of a replan item that an open task also blocks, and leaves the line out when none is left.
- The startup check counts a decision on that line as nothing new while the check shows it still closed and unread, even one reopened and closed again since the stop.
- The line is read only from the stop comment pasted under the `STARTUP CHECK` heading. The start command's stop clause, in `LOOP.md` "Starting a run", the plugin README and the interactive start commands, says the same, so the start and the condition that ends the session judge the same text.
- The README tells people who scheduled the start command to copy it into the schedule again after updating the plugin, since a schedule keeps the prompt it was given.

## Reason

- The stop comment is already what every start reads first and pastes, so the held IDs need no new store, setting or script. A round already knows them: it is the one that skipped them.
- A listed decision can't be acted on until its replan item closes, and the item can't move on until another of its open decisions is answered, since nothing else still blocks it. That other answer is new by the old rule, so the start still takes the run up as soon as there is something to do.
- A replan item can also be blocked by an open task (`LOOP.md` step 2), and a task can move on with no answer, such as when a person merges its PR by hand or closes it. Only a round sees that, by finding nothing open still blocking the item and starting a planning agent on it. Listing such an item's decisions would leave every start silent and the item never worked, so they stay off the line, and every start takes a round, as under 0006.
- A held decision closed again after the stop, such as by a person who changed their answer, needs no round either: reconcile would still skip it while its replan item waits on the other decision, and the planning work that answer starts reads the decision as it then stands. So the rule needs no close time, which several trackers' checks don't show.
- Reading the line only from under the heading keeps 0006's rule that the decision rests on the round log alone, which every restart, compaction and scheduler sees the same way.

## Trade-offs

- The first start after updating the plugin still finds a stop comment written without the line, so it takes one round, which writes a stop comment with the line. Later starts are quiet.
- A schedule that keeps a prompt from before this change has the old stop clause, which counts a held decision as new and can keep the session going past the startup check, so it still posts a round comment and a stop comment at every firing until the other decision is answered. The README says to copy the start command again.
- A replan item that an open task also blocks keeps 0006's behaviour: while it waits, every start posts a round comment and a stop comment, until the task moves on or the item's open decisions are answered. That is the cost of a start noticing the task move on without an answer.
- A replan item closed by hand while the run is stopped leaves its held decisions unread until another answer comes in or a start takes a round. A person who does that adds `Take a round even with no new answer.` to the start, as for any other change that isn't an answer.
- The rule rests on the model, as 0006's does. If it gets it wrong, a goal gains a round comment and a stop comment per start, as before. That is noise, not harm, so no harness script enforces it.

## What would reopen it

Starts that still post while only held decisions are closed and unread, a held decision whose new answer waited longer than the schedule's gap, or a tracker whose check can't show which decisions the stop comment held.
