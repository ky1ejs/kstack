# 0016: Files a repo copies from the engineering plugin name their source, and the AGENTS.md line names no tasks

Date: 2026-12-13

The printed diff command is superseded by [0029](0029-check-copies-prints-the-diff-it-counts.md): `check-copies.sh` prints the diff it counted instead.

## Context

The engineering plugin's rules reach a repo by reference, but two kinds of thing are copied in:

- the optional check scripts (`checks/` to `scripts/engineering/`), the review gate's workflows, script and tests, and the other templates under `templates/` (workflows, Dependabot, labeler, release notes, dead code configs);
- the line for the repo's `AGENTS.md`, which listed the tasks that should send a session to the rules.

Nothing tied a copy to its source, so a repo couldn't tell which files came from the plugin or whether they had fallen behind. The `AGENTS.md` line's list had already drifted: Pillar's copy lacks "or the repo's settings", and the skill now also covers writing a repo's agent guidance, which no copy of the line names. The human asked for an audit so that consuming repos don't keep stale rules that are hard to update.

## Choice

- Every check script and every template a repo copies carries a `Source:` line in its first five lines with its raw address on `main`. The JSON rulesets don't: they are applied through the API, not copied, and JSON can't hold a comment.
- `checks/check-copies.sh` finds every file in a repo with such a line, fetches its source and prints `current`, `differs` or `can't read`, with the command that shows the diff. It accepts only a plain address on kstack's `main` under `plugins/engineering/`, and prints the diff command with each word quoted, since it judges files someone else wrote. It reads action pins (`@<commit sha> # v…`) as equal, since the setup docs have every repo pin them and Dependabot moves them. It also compares the `Engineering rules:` line in each `AGENTS.md` and `CLAUDE.md` with the README's. It is for a person or a scheduled report, not a required check.
- The session hook and the Cursor rule add writing a repo's agent guidance to the work they name, as the skill's description does.
- The `AGENTS.md` line says "before any engineering work in this repo, or a pull request review" and leaves what each area covers to the skill's index, which the line already sends the session to.

## Reason

- Copies stay pinned on purpose, as a dependency is, but a pin you can't see is a pin you can't update. The `Source:` line and the script make the pin visible.
- A diff against `main` needs no version numbers in each file, which would change on every release and make every copy differ.
- A line that names kinds of work instead of a list can't fall behind the list.

## Trade-offs

- Most workflow and config copies are edited on purpose and always show as differing: `engineering-checks.yml` with its unused jobs deleted, `pr-events.yml` with another default branch, `labeler.yml` and `dependabot.yml` with the repo's own entries, `review-gate.cjs` with its merge method set. So the script's exit code stays 1 in most repos, and the printed diff is how a person tells an edit from an old copy. Recording the kstack commit a copy came from, and reporting only upstream changes since it, would ignore local edits; it is left until the noise costs more than the extra step at every copy.
- A hard-wrapped `Engineering rules:` line shows as differing, since only its first line is compared.
- `check-copies.sh` needs network access to GitHub.
- The broader `AGENTS.md` line sends a session to the index for engineering work the old list didn't name, which costs one short read.

## What would reopen it

A package manager or plugin mechanism that installs the checks into a repo with a version lock, or a repo that needs copies from a fork, where the `Source:` address would have to name the fork.
