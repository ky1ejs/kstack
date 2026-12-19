# 0011: The agent loop checks for answers every 5 minutes while a decision is open

Date: 2026-12-13

Supersedes the 10-minute cadence in [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md). The rest of 0005 stands, as 0006, 0008 and 0009 left it.

Its unchanged 20-minute waiting check is superseded by [0012](0012-agent-loop-waits-for-answers-checking-every-10-minutes.md): the default is now every 10 minutes for 8 hours.

[0036](0036-agent-loop-answer-check-backs-off.md) adds a backoff on top of its 5-minute check: after an hour of checks that find nothing while other work runs, the check slows to every 30 and then every 50 minutes. The 5-minute default stands.

## Context

0005 had the parent check for answered decisions every 10 minutes while any of the goal's decisions is open. An answer could then sit unread for up to 10 minutes, and the human said they didn't want the loop to wait that long.

## Choice

- While any of the goal's decisions is open, the parent checks for answers every 5 minutes by default. `GOAL.md`'s decision-check setting still overrides it.
- Step 5's timer round stays at least every 10 minutes while a subagent or CI is running. Every other check falls due with it, and that round's reconcile is the check.
- The slower check while the run waits only on the human stays at every 20 minutes for 8 hours.
- A cadence stored as a default follows the plugin's current default when the loop reads it. Intake now writes sources into `.loop/settings.md` too, and a later goal copies a repo field's source as `[settings: <source>]`, so a default stays marked through the settings file. A value marked `[default]` or `[settings: default]` follows the current default.
- For repos set up before this change, a cadence taken from `.loop/settings.md` with no source there counts as a default when it equals one the plugin has had (every 10 or 5 minutes; every 20 minutes for 8 hours). So later goals in those repos get 5 minutes without editing their settings. A number the human gave stays, unless it is exactly an old default and the settings file doesn't say who chose it.
- `scripts/validate.sh` checks that `LOOP.md`, `DECISIONS.md` and the plugin README state the same defaults as `GOAL.template.md`, along with the README's example sleep and its turn cost per hour, so those can't drift from the defaults.

## Reason

- An answer is acted on within 5 minutes instead of 10, so the human waits half as long for the loop to pick it up.
- A stored default is a copy of the plugin's choice, not the human's. Treating it as an override would leave every repo that ran the loop before this change on 10 minutes, with nothing to refresh it.
- A 5-minute wait fits in one command under a 10-minute shell timeout, so each check is still one wait and one turn for its reads.

## Trade-offs

- A human who set the decision check to exactly 10 minutes in a settings file written before sources were kept gets 5 minutes. They can set it again with its source.

- Twice the checks while a decision is open: each hour with a decision open while subagents work now costs about 24 turns, not 12. A 200-turn limit covers about 8 hours of that with nothing else, so long runs with open decisions need a higher turn limit, or a slower decision-check setting in `GOAL.md`.
- The 8-hour slow wait is unchanged at about 72 turns.

## What would reopen it

A turn limit hit mostly by checks while subagents work, a harness that can wake the parent from the tracker so it doesn't poll, or a wish for the slow wait to check more often too.
