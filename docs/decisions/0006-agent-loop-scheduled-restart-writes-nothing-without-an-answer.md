# 0006: A scheduled restart of a waiting run writes nothing until there is an answer

Date: 2026-12-13

Supersedes the restart part of [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md). The rest of 0005 stands.

## Context

0005 had a run started on a `Stopped: waiting` round log take one round and, with no answer, stop again. The README suggests scheduling the start command about hourly. Each of those restarts posted a round comment and a new stop comment with its STATUS block, and sent the stop notification, so a goal left waiting over a weekend gained about 96 comments and up to 48 notifications, with nothing ending the schedule. Issue 53, from the third cold review of PR 46, asked for a restart that finds nothing to leave no trace, or a bounded schedule.

## Choice

- A scheduled restart says so in its prompt (`This is a scheduled restart.`). Before anything else it reads the round log's newest loop entry. Unless that is a `Stopped: waiting` stop comment, it stops. If it is, it makes the one list call from "Checking for answers". If that lists nothing, it stops.
- Those stops write nothing: no status change, no round comment, no stop comment, no STATUS block, no notification. The earlier stop comment stays the newest entry. The run pastes the entry and the check's result as command output, and the start condition for a scheduled restart stops on them.
- When the check lists a decision, the run starts as any other: it sets the goal back to working and its first round reads the answer.
- A run started any other way, such as by hand, keeps 0005's behaviour: one round, and with no answer it stops again with a stop comment.

## Reason

- Of the issue's three options, this is the one that needs no new setting or script. The check already exists and is the cheapest call each tracker guide names, and the round log already tells a stopped run from one still checking.
- A cap on restarts would still post a comment per run until it was reached, and would stop reading answers once it was.
- A schedule that ran the check outside the agent would need a script per tracker, and several trackers are reached only through the agent's tools.
- Marking the restart in its prompt keeps a start by hand, after the human changed something other than a decision, from being silenced.

## Trade-offs

- A scheduled restart reads only answered decisions. Anything else the human changes for the run, such as merging a PR or adding a task, needs a start by hand.
- The rule rests on the model. If it gets it wrong, a goal gains a comment per restart, as before. That is noise, not harm, so no harness script enforces it.
- Each scheduled restart is still a short agent session, so the human ends the schedule once the goal is done.

## What would reopen it

Scheduled restarts that post anyway, answers that sit unread longer than the schedule's gap, or a tracker that can call a script when a decision closes.
