# 0009: A start on a done run writes nothing

Date: 2026-12-13

Supersedes the part of [0006](0006-agent-loop-start-on-a-waiting-run-writes-nothing-without-an-answer.md) that has every start on a stop other than waiting go on as usual, and its trade-off on a schedule left on after such a stop. The rest of 0006 stands.

## Context

After 0006, a start whose round log's newest loop entry was a stop other than `Stopped: waiting` started as usual. With a schedule left on after a `done` stop, every firing posted a round comment and a new stop comment, with a notification, until someone ended the schedule: the noise issue 53 set out to remove. Issue 76, from the fourth cold review of PR 62, asked for a start on a done run to write nothing, and for the README and the records to say which stops end silently and why the others still take a round.

## Choice

- A start whose newest loop entry, pasted under its `STARTUP CHECK` heading, is `Stopped: done` stops there: it makes no check for answers and writes nothing, as a start on a waiting run with nothing new does. It says in the session that the run has stopped and that any schedule that starts the loop can be ended. The start condition gains a clause that ends the run on exactly that entry, read only from under the heading.
- `Take a round even with no new answer.` in the prompt takes a round on a done run too, for a person who added a task or changed a **Done when** check after it stopped. That start sets the goal item back to its working status before its first round (on GitHub Issues, reopens the issue), as a start after any other stop does.
- A start on a `failing`, `blocked` or `over budget` stop still takes a round, as 0006 had it.

## Reason

- A done run has nothing left to act on: every task merged or cancelled, no decision open, every **Done when** check passing. A round on it can only repeat the same stop.
- The other stops end on things only a round reads. A failing run goes on once a limit is lifted, a blocked one once main is fixed, a PR is merged or marked ready by hand or a gate setting changes, and an over-budget one once a start brings fresh turns or the limit is raised. Several of those leave no decision answered, so a check for answers can't tell whether anything changed, and a silent stop would leave the run stopped after the human fixed what it needed.
- The round log already tells a done run from the rest, so this needs no new setting or script, like 0006.

## Trade-offs

- A schedule left on after a failing, blocked or over-budget stop still posts a round comment and a stop comment, with a notification, at each firing until someone ends it. The stop comment for those stops says to end the schedule.
- A person who adds work to a done goal has to add `Take a round even with no new answer.` to the start, or the start ends without looking.
- The rule rests on the model. If it gets it wrong, a done goal gains a comment per start, as before. That is noise, not harm, so no harness script enforces it.

## What would reopen it

Starts on a done run that post anyway, a person who expected a start to pick up work added after done, or a stop other than done that can be told apart from one that needs a round without taking one.
