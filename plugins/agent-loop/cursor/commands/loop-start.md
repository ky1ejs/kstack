---
description: Start or resume an agent loop on a goal
---

Use the `agent-loop` skill and follow its `LOOP.md`.

The goal is the text given with this command: a sentence, a doc or a tracker item. If none was given, ask for it before anything else.

Keep working until the latest STATUS block, pasted from command output, shows every task for this goal merged or cancelled by a decision (follow-ups included), no task or decision open, nothing in flight, every Done when check on the goal item passing, and main's CI green. Also stop when the run has stopped with status waiting and its stop comment says it no longer checks for answers, or has stopped with status restart and printed that stop comment in this session, or when your STARTUP CHECK (`LOOP.md`, "Starting a run") shows a `Stopped: done` entry, or a `Stopped: waiting` entry and then a check for answers with nothing new (a stop comment pasted there is an earlier run's, not this run's stop), or after 200 turns.
