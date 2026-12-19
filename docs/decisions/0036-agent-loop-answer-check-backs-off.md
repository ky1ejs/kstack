# 0036: The agent loop's check for answers backs off while it finds nothing

Date: 2026-12-18

Adds a backoff on top of the 5-minute decision check in [0011](0011-agent-loop-checks-for-answers-every-5-minutes.md); the default stays 5 minutes, and the rest of 0011 stands. Leaves the waiting check of [0012](0012-agent-loop-waits-for-answers-checking-every-10-minutes.md) and [0024](0024-agent-loop-stops-after-an-hour-waiting-on-the-human.md) as it is: every 10 minutes for 1 hour, then a stop with status waiting.

## Context

Issue 118: in a run on ky1ejs/pillar (2026-12-13 to 14) the human was asleep for about six hours with two to five decisions open, and the parent took a turn every 10 minutes the whole time, about 35 checks that found nothing. Each turn rereads the parent's context, several hundred thousand tokens by then, and each check wrote a status line to the session. The Orca guide's check added a few thousand tokens more each time.

0024 already ends the case where the run waits only on the human: it stops after an hour and a scheduled start picks answers up cheaply. What was left is the case where decisions stay open while authors, reviewers or CI are still at work: the check runs every 5 minutes for as long as that work lasts. Orca has since gained `get_decisions`, which reads up to 50 decisions by ID and returns only their status and answer, and GitHub Issues' check is a command-line read the parent could hand to a background command.

## Choice

- **Backoff.** While a subagent or CI is at work and checks keep finding nothing, the decision check runs at its interval for the first hour, then every 30 minutes for the next hour, then every 50 minutes. The hour counts from the newest of: a decision raised, an answer or cancel found, a message from the human in the session; any of them resets it. A round that starts sooner reads answers in its reconcile and counts as the check. Each step is the longer of the setting's interval and the step's own. A restart or compaction starts on the first step.
- **No new default and no new setting value to track.** `GOAL.template.md` keeps "every 5 minutes", so `validate.sh` and the past-defaults list are unchanged. A decision check written as `every N minutes, no backoff` keeps its interval for the whole run.
- **The backoff stops at the waiting check.** Once the run waits only on the human, 0024's every 10 minutes for 1 hour holds from the moment the wait began. Step 5's 10-minute timer round is unchanged.
- **An empty check writes nothing,** to the tracker as before and now to the session too: no status line and no copy of the result. The startup check keeps its one line saying nothing new was answered.
- **`harness/wait-answers.sh`.** Where a tracker guide names a command-line or HTTP read for the check, the parent runs `wait-answers.sh --seen '<last result>' -- <read>` in the background. It reads every minute and exits only when the result holds an entry the last one lacks (compared as JSON values where it can) or after 30 minutes, so an empty read costs no turn and needs no backoff. It logs an `answer_wait` event. The GitHub Issues guide says to use it. Orca's reads go only through its MCP server (its public API has no decision read, and its GraphQL API needs a person's sign-in token), so Orca relies on the backoff.
- **Orca's cheapest read** is one `get_decisions` call with the goal's unread display IDs, falling back to `get_decision` per ID on an Orca without it. `list_decisions` stays out of the check: its `answeredSince` filter lists only answered decisions, so a cancel would go unread. The parent keeps the result out of its context unless it changed.

## Reason

- **The open-decision case is where checks pile up now.** 0024 caps the waiting case at an hour; long CI and review stretches with a decision open have no cap, and most of their checks find nothing.
- **An answer still gets read quickly where it matters.** The first hour after a decision is raised, when an answer is most likely, keeps the 5-minute check, and any answer or message from the human puts it back there.
- **50 minutes, not 60,** keeps every gap between turns under the hour that many harnesses keep the parent's cache, as LOOP.md requires.
- **A background read is cheaper than any backoff** where the tracker allows one: the parent wakes only for a change.

## Trade-offs

- An answer given in the third hour of a long stretch of work may wait up to 50 minutes, against 5 before, where no round comes sooner. In practice step 5's timer round, subagent reports and CI waits wake the parent more often while work runs, and their reconcile reads the answer.
- The parent tracks the backoff step in its own context. A compaction or restart loses it and starts on the first step, which checks more often, not less.
- `wait-answers.sh` wakes the parent for any entry it hasn't seen, so a read whose entries change for reasons other than answers wakes the parent each time. The guides' reads print only decision IDs, states and, where the tracker has one, close times. An entry dropping out doesn't wake it, so the parent can keep one wait running across a round.
- An entry `--seen` already holds never wakes it, so a decision the loop reopens and the human closes again the same way would go unnoticed if the read printed the same entry. The GitHub Issues read prints `closedAt`, so each close is a new entry, and after a round reopens a decision the parent restarts the wait with `--seen` from a read made after the round's writes, which covers a read with no close time.
- A read that keeps failing ends `wait-answers.sh` with exit 2 after about 2 minutes. The parent doesn't start it again in that session and falls back to the sleep with the backoff, so a lasting error, such as an expired sign-in, can't wake it every 2 minutes.
- The README's turn cost per hour with a decision open now holds for the first hour only; later hours cost about 4 turns, then about 2.

## What would reopen it

An answer that sits unread for long because of the backoff, a harness that wakes the parent from the tracker, or an Orca read the loop can run from the command line.
