---
description: Start or resume an agent loop on a goal
argument-hint: "<goal: a sentence, a doc or a tracker item>"
---

Use the `agent-loop` skill and follow its `LOOP.md`.

The goal: $ARGUMENTS

Keep working until the latest STATUS block, pasted from command output, shows every task for this goal merged or cancelled by a decision (follow-ups included), no task or decision open, nothing in flight, every Done when check on the goal item passing, and main's CI green. Also stop when the run has stopped with status waiting and its stop comment says it no longer checks for answers, or after 200 turns.
