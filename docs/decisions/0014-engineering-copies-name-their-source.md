# 0014: Files a repo copies from the engineering plugin name their source, and the AGENTS.md line names no tasks

Date: 2026-12-13

## Context

The engineering plugin's rules reach a repo by reference, but three things are copied in:

- the optional check scripts (`checks/` to `scripts/engineering/`) and the review gate's script and tests (`templates/github/scripts/` to `.github/scripts/`);
- the line for the repo's `AGENTS.md`, which listed the tasks that should send a session to the rules.

Nothing tied a copy to its source, so a repo couldn't tell which files came from the plugin or whether they had fallen behind. The `AGENTS.md` line's list had already drifted: Pillar's copy lacks "or the repo's settings", and the skill now also covers writing a repo's agent guidance, which no copy of the line names. The human asked for an audit so that consuming repos don't keep stale rules that are hard to update.

## Choice

- Each check script, `review-gate.cjs` and `review-gate.test.cjs` carries a `Source:` line near its top with its raw address on `main`.
- `checks/check-copies.sh` finds every file in a repo with such a line, fetches its source and prints `current`, `differs` or `can't read`, with the command that shows the diff. It is for a person or a scheduled report, not a required check.
- `engineering-checks.yml` carries no `Source:` line, since every repo edits it.
- The `AGENTS.md` line says "before any engineering work in this repo, or a pull request review" and leaves what each area covers to the skill's index, which the line already sends the session to.

## Reason

- Copies stay pinned on purpose, as a dependency is, but a pin you can't see is a pin you can't update. The `Source:` line and the script make the pin visible.
- A diff against `main` needs no version numbers in each file, which would change on every release and make every copy differ.
- A line that names kinds of work instead of a list can't fall behind the list.

## Trade-offs

- A copy edited on purpose always shows as differing; the printed diff is how a person tells an edit from an old copy.
- `check-copies.sh` needs network access to GitHub.
- The broader `AGENTS.md` line sends a session to the index for engineering work the old list didn't name, which costs one short read.

## What would reopen it

A package manager or plugin mechanism that installs the checks into a repo with a version lock, or a repo that needs copies from a fork, where the `Source:` address would have to name the fork.
