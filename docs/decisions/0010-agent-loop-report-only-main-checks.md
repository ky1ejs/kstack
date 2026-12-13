# 0010: Only checks a pull request could catch hold merges

Date: 2026-12-13

## Context

The merge gate treated every failed check on main's latest commit as a red main. Issue 95 came from a Pillar run: a TestFlight `upload` job that runs only after a merge failed on a store key's permissions, the gate refused every PR, and nine PRs waited for hours while the loop raised decisions it couldn't act on. No change to a PR could have fixed or caught that failure, so holding merges on it only stopped work. The only way out was a `- ignore-main-check:` line, which also hides the failure.

## Choice

- A failed check on main holds merges only if it is **gating**: main's ruleset or classic branch protection requires it on pull requests, it also ran on the PR being merged or on the PR whose merge made main's latest commit, or a `- gate-main-check:` line in `GOAL.md` names it. A check skipped on a PR didn't run there, so it doesn't count. `loop-status.sh` has no PR of its own, so it counts the checks of the merged PR and of every open PR on a loop branch.
- Every other failed check is **report-only**. The merge gate prints `main: report-only check failing: <name>` and doesn't refuse. `loop-status.sh` lists it apart and doesn't call main red.
- The loop raises one decision for a failing report-only check (kind do, with the job's error and what the human must fix), once per check, and blocks a **Done when** check that depends on it. No `main-fix` task starts.
- Where the required checks can't be read (no ruleset or protection names one, or the token can't read them), every failed check gates, as before, and the gate says so.
- `- ignore-main-check:` stays, for a check that says nothing at all and shouldn't even be reported.

## Reason

- A check the rules require on PRs, or one that ran on the PR, is one a PR could have caught. A red one on main means the code on main is broken, and merging more on top only makes the fix harder. A job that only runs after a merge tests the world outside the repo: keys, store accounts, deploy targets. A PR can't change that, so a red one says nothing about whether the next PR is safe.
- Reading the rules uses the same token and reads the gate already makes, and needs no new setting for the common case.
- Falling back to strict when the rules can't be read keeps the old behaviour wherever the gate can't tell the two apart, so no repo silently loses a gate it had.

## Trade-offs

- A deploy that a team wants fixed before anything else merges needs a `- gate-main-check:` line. Without it, the loop keeps merging while production lags.
- A check that runs on PRs only under some paths counts as gating only when it ran on the PR being merged or on the last merged PR, so a PR that didn't trigger it can merge over its failure on main. The check then shows as report-only, and the loop raises a decision for it.
- `loop-status.sh` and the gate can disagree when a check ran on one open loop PR but not on the one being merged: the status calls main red while the gate lets that PR merge.
- Matching is by check name, as elsewhere in the gate, so two jobs with the same name can't be told apart.

## What would reopen it

A post-merge job whose failure did mean main's code was broken and the loop merged past it, or a repo whose required checks the gate can't read although the token has the access the README asks for.
