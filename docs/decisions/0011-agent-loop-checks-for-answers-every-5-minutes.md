# 0011: The agent loop checks for answers every 5 minutes while a decision is open

Date: 2026-12-13

Supersedes the 10-minute cadence in [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md). The rest of 0005 stands, as 0006, 0008 and 0009 left it.

## Context

0005 had the parent check for answered decisions every 10 minutes while any of the goal's decisions is open. An answer could then sit unread for up to 10 minutes, and the human said they didn't want the loop to wait that long.

## Choice

- While any of the goal's decisions is open, the parent checks for answers every 5 minutes by default. `GOAL.md`'s decision-check setting still overrides it.
- Step 5's timer round stays at least every 10 minutes while a subagent or CI is running. Every other check falls due with it, and that round's reconcile is the check.
- The slower check while the run waits only on the human stays at every 20 minutes for 8 hours.
- A cadence that intake stored with the source `default`, in `GOAL.md` or `.loop/settings.md`, follows the plugin's current default when the loop reads it. Repos where intake already wrote `every 10 minutes [default]` get 5 minutes without editing their settings. A number the human gave stays.
- `scripts/validate.sh` checks that `LOOP.md`, `DECISIONS.md` and the plugin README state the same defaults as `GOAL.template.md`, along with the README's example sleep and its turn cost per hour, so those can't drift from the defaults.

## Reason

- An answer is acted on within 5 minutes instead of 10, so the human waits half as long for the loop to pick it up.
- A stored default is a copy of the plugin's choice, not the human's. Treating it as an override would leave every repo that ran the loop before this change on 10 minutes, with nothing to refresh it.
- A 5-minute wait fits in one command under a 10-minute shell timeout, so each check is still one wait and one turn for its reads.

## Trade-offs

- Twice the checks while a decision is open: each hour with a decision open while subagents work now costs about 24 turns, not 12. A 200-turn limit covers about 8 hours of that with nothing else, so long runs with open decisions need a higher turn limit, or a slower decision-check setting in `GOAL.md`.
- The 8-hour slow wait is unchanged at about 72 turns.

## What would reopen it

A turn limit hit mostly by checks while subagents work, a harness that can wake the parent from the tracker so it doesn't poll, or a wish for the slow wait to check more often too.
