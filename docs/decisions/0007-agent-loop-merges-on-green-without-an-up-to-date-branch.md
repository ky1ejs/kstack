# 0007: The agent loop merges on green without requiring an up-to-date branch

Date: 2026-12-13

## Context

The merge gate refused any PR whose branch was behind main. With several reviewed PRs ready, each merge put the rest behind, and each then needed a rebase, a full CI run and often a fresh review before it could merge, one at a time, even when nothing conflicted. Issue 73 asked for a setting to turn the rule off, defaulting to on. Kyle then decided the rule should be off by default: it slows development a lot, and it only pays off at a scale where a merge queue is the better answer. Until then, merge on green and watch main, and if main breaks, open a new task and PR.

## Choice

- By default the merge gate takes a PR that is behind main when CI passed on its head commit, its review covers its current changes, and the repo host reports it merges without conflicts (`mergeable: MERGEABLE`). A conflicting PR is refused with the rebase message. If the host hasn't worked out mergeability yet, the gate reads it twice more, a few seconds apart, then refuses and asks to be run again in a minute.
- `- require-up-to-date: yes` in `GOAL.md` turns the old rule back on: the branch must have every commit on main. Only a plain `yes` does; anything else counts as no.
- Main is watched as before. A red main holds every other merge and starts a `main-fix` task ("Watching main" in LOOP.md).
- Ready PRs merge one after another without waiting for main's CI on the merge before.
- `branch-rules.sh` and the ruleset template follow the setting. By default a ruleset that requires up-to-date branches is reported as a gap, since the host would refuse merges the gate allows, and `--print-ruleset` prints `strict_required_status_checks_policy: false`. This matches the engineering plugin's GitHub rule against requiring up-to-date branches.

## Reason

- Rebasing every ready PR after each merge costs a CI run and often a review per PR, and serialises merges that don't touch each other. Most PRs that are behind main still merge cleanly and pass on the merged result.
- A break that only shows once two PRs meet is rare, and main's CI catches it. Fixing it with a new task costs less than rebasing every PR to prevent it.
- The repo host's mergeable check still stops the PRs that can't merge as they are.

## Trade-offs

- Two PRs that each pass alone can break main together. Main goes red until a `main-fix` task lands, and every other merge waits for that.
- Because a merge doesn't wait for main's CI on the merge before it, several merges can land on an untested main, so it can be less clear which one broke it.
- A ruleset that still requires up-to-date branches makes the host refuse merges the gate allows. Intake reports that as a gap. Until it's fixed, the gate refuses a behind branch that the host reports as behind (issue 81), and while the host hasn't reported a merge state yet; LOOP.md step 9 says to rebase and raise a decision.

## What would reopen it

Main going red often enough from PRs that passed alone that the loop spends more on `main-fix` tasks than rebases would cost. The answer then is a merge queue, which the loop doesn't support yet, rather than turning the up-to-date rule back on.
