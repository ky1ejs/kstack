# 0013: The agent loop reports settings drift instead of reading the repo's settings live

Date: 2026-12-13

## Context

At intake the parent copies `.loop/settings.md` into the run's `GOAL.md`, and from then on the hook refuses any write to `GOAL.md` or the `loop/active` marker. The harness reads only `GOAL.md`. So:

- a `deny` line, gate workflow or other harness setting merged to `.loop/settings.md` later never reaches a running goal, and nothing says so;
- a line written with its default value, marked `[default]`, keeps that value when a newer plugin changes the default (Pillar's settings had four);
- the marker stays after a done stop, so the old run's rules hold in every session in the clone, and a new goal's start reconciles the old run instead of starting intake.

The human asked for an audit so that consuming repos don't keep stale or orphaned loop rules that are hard to override or update.

## Choice

- The harness keeps reading only the locked `GOAL.md`.
- `loop-status.sh` prints a `run settings` section in every STATUS block: the run folder, the marker, each harness key where `GOAL.md` and `.loop/settings.md` on main differ (a missing line counts as the default), whether main's line is looser or stricter as the merge gate and hook read it, each `[default]` line in either file, whether it pins today's default or holds one that has since changed, and every commit to `.loop/settings.md` on main since the run started (the marker's time), each with its PR and whether that PR's branch is a loop branch. None of it counts against done.
- The loop raises one decision for drift that isn't this goal's own override, with the edit to `GOAL.md`. The human makes the edit. The decision recommends copying a stricter line, and recommends keeping `GOAL.md`'s line against a looser one or a changed name, saying first whether a loop branch's PR made the change.
- Intake leaves out harness lines whose value is the default, in `GOAL.md` and `.loop/settings.md`.
- Every hook refusal names the marker and the run folder it points at, and gives the command that removes it, so a session outside the loop sees why it is refused. The done stop comment gives the same command, and the agent-loop skill tells a new goal's start to ask for a done run's marker to be removed before intake.

## Reason

- Reading `.loop/settings.md` from main live would let a loop PR that changes it loosen the hook for the run that wrote it. Where a bot approves the loop's PRs and the loop merges on green, as in Pillar, nothing but the hook stands between a loop PR and its own deny list.
- Reading it from the working tree is worse: any author's edit would apply before review.
- A report costs one API read per STATUS block, and the human stays the only one who changes a running goal's rules.
- A missing line already falls back to the harness default, so leaving default lines out is what lets new defaults reach the next goal.

## Trade-offs

- A settings fix still needs the human to edit `GOAL.md` for the running goal. The decision says exactly what to change.
- An intended per-goal override shows as `differs` in every STATUS block. The loop raises it only once.
- Nothing guards `.loop/settings.md` itself, so a loop PR can still change it. The report names every commit since the run started and marks a loosening, but the human's judgement is the guard.
- Removing the marker stays a manual step, since the run can't be allowed to turn its own hard stops off.

## What would reopen it

A signed or human-only source for settings that a loop PR can't change, such as repo variables only admins can write, or a harness that can tell intake from later and so let the parent refresh `GOAL.md` from a reviewed, human-merged change.
