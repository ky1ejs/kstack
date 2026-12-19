# 0006: A start on a waiting run writes nothing until there is an answer

Date: 2026-12-13

Supersedes the restart part of [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md). The rest of 0005 stands.

The part on starts after a stop other than waiting is superseded by [0009](0009-agent-loop-start-on-a-done-run-writes-nothing.md): a start on a `Stopped: done` entry also stops without writing anything, while a start on a `failing`, `blocked` or `over budget` stop still takes a round, because those stops end on things only a round reads.

Its definition of what is new is superseded in part by [0050](0050-agent-loop-start-skips-decisions-held-for-a-replan-item.md): a decision that the `Stopped: waiting` comment lists on its `Held for a replan item:` line is nothing new while it stays closed and unread, since it waits on its replan item, not on the loop. The rest of the definition stands.

## Context

0005 had a run started on a `Stopped: waiting` round log take one round and, with no answer, stop again. The README suggests starting the loop on a schedule, about hourly. Each of those starts posted a round comment and a new stop comment with its STATUS block, and sent the stop notification, so a goal left waiting over a weekend gained about 96 comments and up to 48 notifications, with nothing ending the schedule. Issue 53, from the third cold review of PR 46, asked for a restart that finds nothing to leave no trace, or a bounded schedule.

## Choice

- Every start, before anything else, reads the round log's newest loop entry (starting `Round` or `Stopped:`) and pastes it under a `STARTUP CHECK` heading. If it is `Stopped: waiting`, the start makes the check for answers its tracker guide gives and pastes the result there too.
- Something is new only when the check shows a decision closed, answered or cancelled, that isn't marked read. An open decision, such as one the stop was waiting on, and one already read are nothing new, because some trackers' checks show those every time.
- With nothing new, the start stops without writing anything: no status change, no round comment, no stop comment, no STATUS block, no notification. It says so in the session. The start condition gains a clause that ends the run on exactly that, read only from under the heading, so a check later in the run that finds nothing doesn't end it, and the earlier stop comment pasted there isn't taken for this run's stop.
- With something new, the run takes the goal up, and its first write is its round comment, posted as the round starts, so a crash after reading an answer still leaves a round comment newest.
- When the newest entry is anything else, the start goes on as before: a round comment means a run with work in flight, and the start carries it on as a restart.
- A start whose prompt says `Take a round even with no new answer.` skips the check, for a person who changed something other than a decision.
- A schedule must never start the loop while a run it started is still going, since a start on a round comment would be a second parent. The README says to run it under a lock that skips such a firing, and to end the schedule once the run stops for any other reason.

## Reason

- Of the issue's three options, this is the one that needs no new setting or script. The check already exists and is the cheapest call each tracker guide names, and the round log already tells a stopped run from one at work.
- The decision rests on the round log alone, which every restart, compaction and scheduler sees the same way. An earlier draft marked scheduled starts in their prompt, with the time each fired. That needed a time unique to each firing and fixed across restarts, which a scheduled task with a fixed prompt or a wrapper that rebuilds the prompt can't give, and a repeated time let two parents run on one goal.
- A cap on restarts would still post a comment per run until it was reached, and would stop reading answers once it was.
- A schedule that ran the check outside the agent would need a script per tracker, and several trackers are reached only through the agent's tools.
- A lock on the schedule is a standard tool on every platform the README names, and works for any tracker.

## Trade-offs

- A start by hand on a waiting run with no new answer also stops without writing. A person who changed something else, such as merging a PR or adding a task, adds `Take a round even with no new answer.` to the prompt.
- A schedule left on after the run stops for another reason takes it up each time, as a start by hand would. The stop comment for such a stop reminds the human to end the schedule.
- A parent that ended without a stop comment is now carried on by the next scheduled start, where 0005 left it for a start by hand. If it ended at the turn limit, each firing ends the same way until the limit is raised.
- The rule rests on the model. If it gets it wrong, a goal gains a comment per start, as before. That is noise, not harm, so no harness script enforces it.

## What would reopen it

Starts that post anyway while nobody answers, answers that sit unread longer than the schedule's gap, two parents found on one goal, or a tracker that can call a script when a decision closes.
