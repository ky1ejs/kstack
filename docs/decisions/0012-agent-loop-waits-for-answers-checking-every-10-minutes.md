# 0012: The agent loop checks every 10 minutes while it waits only on the human

Date: 2026-12-13

Supersedes the 20-minute waiting check in [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md), which [0011](0011-agent-loop-checks-for-answers-every-5-minutes.md) left unchanged. The rest of 0005 and 0011 stands.

Its 8-hour length is superseded by [0024](0024-agent-loop-stops-after-an-hour-waiting-on-the-human.md): the waiting check now runs for 1 hour. Its 10-minute interval stands.

## Context

Once nothing but the human's answers is left, the parent keeps checking at a slower rate for 8 hours before it stops with status waiting. 0005 set that rate to every 20 minutes, so an answer could sit unread for up to 20 minutes. After 0011 cut the decision check to 5 minutes, the human asked for the waiting check to move to 10.

## Choice

- While the run waits only on the human, the parent checks every 10 minutes for 8 hours by default, not every 20. `GOAL.md`'s waiting-check setting still overrides it.
- 0011's rule for stored defaults covers this cadence too. A waiting check marked `[default]` or `[settings: default]` follows the new default, and one taken from `.loop/settings.md` with no source counts as a default when it equals one the plugin has had: every 20 or 10 minutes for 8 hours.
- `scripts/validate.sh` also checks the README's turn cost for the 8-hour wait against the template's default, so it can't drift.

## Reason

- An answer is acted on within 10 minutes instead of 20 while the run waits only on the human.
- A 10-minute wait fits in one command under a 10-minute shell timeout, so each check is one wait and one turn for its reads. The 20-minute wait needed two sleeps per check.

## Trade-offs

- The 8-hour wait costs about 96 turns, not 72: 48 checks of a wait and a read, against 24 checks of two sleeps and a read. With the default 200-turn limit that leaves about 100 turns for the work, so runs that may wait a full day need a higher limit, or a slower waiting-check setting.
- A human who set the waiting check to exactly 20 minutes for 8 hours in a settings file written before sources were kept gets 10. They can set it again with its source.

## What would reopen it

A run that hits its turn limit during the 8-hour wait, or a harness that can wake the parent from the tracker so it doesn't poll.
