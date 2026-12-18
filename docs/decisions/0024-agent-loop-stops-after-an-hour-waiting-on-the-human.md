# 0024: The agent loop stops after an hour of waiting on the human

Date: 2026-12-18

Supersedes the 8-hour length of the waiting check in [0012](0012-agent-loop-waits-for-answers-checking-every-10-minutes.md). Its 10-minute interval stands, and so does the rest of 0012. Also supersedes the one-hour limit on the CI wait in [0023](0023-agent-loop-authors-stop-at-a-pushed-pr.md); the rest of 0023 stands.

## Context

Once nothing but the human's answers is left, the parent kept checking every 10 minutes for 8 hours before it stopped with status waiting. Each check rereads the parent's context, which is at its largest late in a run: about 800k tokens in the costliest of eight runs analysed (Dec 10 to 14, 2026), against about 85k for a fresh session reading the same answers. Many harnesses keep the parent's cached context for about an hour, so a gap of an hour or more between turns reads it all again at full price. Issue 134 put the idle waiting at about $60 across those runs.

A run stopped with status waiting already picks up answers cheaply: every start reads the round log first, and with nothing new it stops without writing anything ([0006](0006-agent-loop-start-on-a-waiting-run-writes-nothing-without-an-answer.md)), and the README shows how to run the start command on a schedule about hourly.

## Choice

- While the run waits only on the human, the parent checks every 10 minutes for 1 hour by default, then stops with status waiting. `GOAL.template.md`, LOOP.md and the README say so, and `scripts/validate.sh` checks that they agree, as before.
- 0011's rule for stored defaults covers this too: a waiting check of every 10 minutes for 8 hours, marked as a default or taken from an unsourced `.loop/settings.md` value, now follows the 1-hour default. LOOP.md's list of past defaults holds it, and `validate.sh` reads that list as minutes-and-hours pairs.
- While the session stays up, every gap between the parent's turns stays under an hour. A waiting-check interval of an hour or more counts as a slow check that can't run, so the run stops with status waiting at once. LOOP.md, the template and the README say so where they say a human's number stays.
- `harness/wait-checks.sh` gives up after 30 minutes by default, not an hour, so a parent woken only by a CI wait isn't idle for the cache's whole lifetime. A wait that runs out is started again at the end of the round, as before.
- The README says the wait is short on purpose, and to schedule the start command rather than lengthen the wait.

## Reason

- **A restart is cheaper than a late check.** Each check late in a run costs a large context; a fresh start that finds nothing new costs a small one and writes nothing.
- **Answers still get read.** A scheduled start reads them within one gap of the schedule, and a start by hand reads them at once.
- **Gaps under an hour keep the parent's cache warm,** so the checks it does make stay cheap.

## Trade-offs

- Without a schedule, an answer given more than an hour after the wait began is read only when someone starts the loop again. Under 0012 the run would have read it within 10 minutes for 8 hours.
- A human who wants the longer wait sets the waiting check in `GOAL.md`, and pays for each check at the size the context has reached.

## What would reopen it

A harness that keeps the parent's cache for many hours, or one that wakes the parent from the tracker, so a long wait no longer rereads a large context per check.
