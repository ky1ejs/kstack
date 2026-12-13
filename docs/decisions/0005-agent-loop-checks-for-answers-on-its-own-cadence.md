# 0005: The agent loop checks for answered decisions on its own cadence

Date: 2026-12-13

The restart part of this record is superseded by [0006](0006-agent-loop-start-on-a-waiting-run-writes-nothing-without-an-answer.md).

The part that makes the check one list call, and its turn count, is superseded by [0008](0008-agent-loop-answer-check-may-take-a-few-reads.md): a tracker guide may name a few reads instead, made in one turn.

The 10-minute cadence while a decision is open is superseded by [0011](0011-agent-loop-checks-for-answers-every-5-minutes.md): the default is now 5 minutes. The 20-minute check while the run waits only on the human is superseded by [0012](0012-agent-loop-waits-for-answers-checking-every-10-minutes.md): the default is now every 10 minutes for 8 hours.

## Context

The loop read answered decisions only in a round's reconcile, and a round started when a subagent reported back. An author or a full cold review can take 30 to 45 minutes, so an answer given in the tracker sat unread until then, and the human ended up telling the session "I made decisions" to get them read. A run with nothing in flight stopped with status waiting and never looked again. Issue 44 asked for a separate cadence.

## Choice

- While any of the goal's decisions is open, the parent checks for answers every 10 minutes, whether or not a subagent or CI is running, sharing a wake with step 5's 10-minute timer round where they fall together. Finding a decision it isn't already applying starts a round; finding none writes nothing.
- The check is one list call that each tracker guide names: the goal's closed decisions not yet marked read. It reads no tasks, PRs or CI.
- While the run waits only on the human, the parent keeps checking every 20 minutes for 8 hours before it stops with status waiting. The stop comment says answers are read only once the loop is started again. Every stop comment opens with `Stopped: <reason>`. A run started when the round log's newest loop entry (starting `Round` or `Stopped:`) is `Stopped: waiting` stops again after one round if no answer came, instead of starting a new wait, so a scheduled restart never stacks waits. The round log is the test because every tracker has one, and only Orca and Asana give the goal item a waiting status. Both cadences are settings.
- How to wait between checks is per harness: a tracker webhook, a timer, a background `sleep` that wakes the parent, or a plain `sleep` split to fit the shell tool's timeout, in that order. Without any of them the parent checks only when it gets control back, and says so.
- Where the harness reports the turns left and fewer than 30 remain, the parent checks only at rounds and ends a wait early. Most don't report it, so the start command's turn limit has to cover the wait.

## Reason

- The human answers in the tracker, so the tracker is where the loop has to look, without the human prodding the session.
- A list call costs a fraction of a round, so checking every few minutes costs little context, and a round runs only when there is something to read.
- Recording an answer needs no free slot, and a round already leaves alone any task whose subagent is still at work, so starting one mid-flight is safe.
- Eight hours covers a working day of answers without a run burning its turn limit waiting over a weekend.

## Trade-offs

- Checks cost turns. A check is at least a wait and a list call, and a 20-minute wait is two 10-minute sleeps where the shell tool caps a command at 10 minutes, so an 8-hour wait is about 72 turns, and each hour with a decision open while subagents work about 12 more. Long runs need a higher turn limit than the default 200, or slower cadences.
- After the wait runs out, an answer still needs someone or something to start the loop again. The README suggests a scheduled start command.
- Polling is slower than a webhook. Webhooks are preferred where a tracker can send them, with the slow check kept as a fallback.
- Whether a `claude -p` session stays alive while only a background command waits is unverified, so print mode uses a foreground `sleep`.

## What would reopen it

Runs that still sit on answered decisions for more than a few minutes, a turn limit hit mostly by waiting checks, or a harness that gives the parent a cheaper way to be woken by the tracker.
