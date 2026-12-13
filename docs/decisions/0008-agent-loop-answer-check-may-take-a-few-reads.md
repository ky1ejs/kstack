# 0008: The check for answers may take a few reads, made in one turn

Date: 2026-12-13

Supersedes the part of [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md) that makes the check one list call, and its turn count. The rest of 0005 stands, as 0006 left it.

Its turn count for an hour with a decision open while subagents work (about 12) assumes the 10-minute cadence. [0011](0011-agent-loop-checks-for-answers-every-5-minutes.md) halves the cadence, so that figure is now about 24. Its 8-hour wait (about 72 turns) assumes the 20-minute waiting check; [0012](0012-agent-loop-waits-for-answers-checking-every-10-minutes.md) halves it, so that figure is now about 96.

## Context

0005 made the check for answers one list call that each tracker guide names. PR 61 changed the Orca guide: Orca's `list_decisions` returns at most 200 decisions, newest first, with no way to read further, so an answer to an older decision could fall past the first 200 and never be read. The guide now reads each unread decision with its own `get_decision` call, made together in one turn. `LOOP.md` and 0005 still said the check was one list call. Issue 67, from the cold review of PR 61, asked for the shared wording to match.

## Choice

- The check is the cheapest read of the tracker that its guide names: one list call where the tool's list can be trusted to reach every unread decision, or a few reads where it can't, such as one per unread decision. It still reads no tasks, PRs or CI.
- Where a guide names several reads, the parent makes them together, in one turn, where its tools allow calls in parallel, so a check still costs one turn for its reads.

## Reason

- A list call that can miss an answer breaks the point of the check. A few direct reads of the decisions the loop raised can't miss one.
- What costs a run is turns, not calls. Reads made together in one turn cost the same turn as one list call, so 0005's turn count holds.

## Trade-offs

- Checks cost turns. A check is at least a wait and one turn for its reads, and a 20-minute wait is two 10-minute sleeps where the shell tool caps a command at 10 minutes, so an 8-hour wait is still about 72 turns, and each hour with a decision open while subagents work about 12 more.
- Where the agent's tools can't make calls in parallel, each read is a turn of its own, so a check costs one turn more per unread decision after the first. The turn limit has to cover that, or the cadences slow down.
- Each read adds its result to the parent's context. A typical goal has a handful of unread decisions at a time, so a check stays small.

## What would reopen it

A tracker whose guide needs more reads than fit in one turn, a turn limit hit mostly by checks that can't be made in parallel, or a list call on Orca that can read past its cap.
