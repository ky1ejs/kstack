# 0006: A scheduled restart of a waiting run writes nothing until there is an answer

Date: 2026-12-13

Supersedes the restart part of [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md). The rest of 0005 stands.

## Context

0005 had a run started on a `Stopped: waiting` round log take one round and, with no answer, stop again. The README suggests scheduling the start command about hourly. Each of those restarts posted a round comment and a new stop comment with its STATUS block, and sent the stop notification, so a goal left waiting over a weekend gained about 96 comments and up to 48 notifications, with nothing ending the schedule. Issue 53, from the third cold review of PR 46, asked for a restart that finds nothing to leave no trace, or a bounded schedule.

## Choice

- A scheduled restart says so in its prompt, with the time the schedule fired it (`This is a scheduled restart, started <date and time>.`). On every startup, before anything else, it reads the round log's newest loop entry. If that is a round comment naming its own start time, it already took the goal up and is being restarted: it carries on. Otherwise, unless that entry is a `Stopped: waiting` stop comment, it stops. If it is, it makes the one list call from "Checking for answers". If that lists nothing, it stops.
- Those stops write nothing: no status change, no round comment, no stop comment, no STATUS block, no notification. The earlier stop comment stays the newest entry. The run pastes the entry and the check's result under a `SCHEDULED RESTART CHECK` heading, and the start condition for a scheduled restart stops only on what is under that heading, so an empty check later in the run, or the earlier stop comment it pasted, doesn't end it.
- When the check lists a decision, the run takes the goal up. Its first write is its first round comment, posted as that round starts, and every round comment it posts names its start time. A harness restart or compaction of that parent, with the same prompt, then finds its own comment and carries on with its work in flight, while the next scheduled restart, with a different start time, finds a round comment that isn't its own and stops.
- A run started any other way, such as by hand, keeps 0005's behaviour: one round, and with no answer it stops again with a stop comment.

## Reason

- Of the issue's three options, this is the one that needs no new setting or script. The check already exists and is the cheapest call each tracker guide names, and the round log already tells a stopped run from one still checking.
- A cap on restarts would still post a comment per run until it was reached, and would stop reading answers once it was.
- A schedule that ran the check outside the agent would need a script per tracker, and several trackers are reached only through the agent's tools.
- Marking the restart in its prompt keeps a start by hand, after the human changed something other than a decision, from being silenced.
- The prompt is the only thing that tells a scheduled restart apart, and the harness restarts a parent with the same prompt, so the mark alone would hold for the whole run. The start time in the mark, echoed in the run's round comments, limits the silent stop to the run's opening, before it has written anything, without a new file or setting.

## Trade-offs

- A scheduled restart reads only answered decisions. Anything else the human changes for the run, such as merging a PR or adding a task, needs a start by hand.
- The rule rests on the model. If it gets it wrong, a goal gains a comment per restart, as before. That is noise, not harm, so no harness script enforces it.
- Each scheduled restart is still a short agent session, so the human ends the schedule once the goal is done.

## What would reopen it

Scheduled restarts that post anyway, answers that sit unread longer than the schedule's gap, or a tracker that can call a script when a decision closes.
