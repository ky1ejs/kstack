# 0038: Reviews test the merge with current main, and a review needed only because main moved doesn't count

Date: 2026-12-18

## Context

Decision 0007 lets the loop merge a PR that is behind main when its CI passed and it merges without conflicts. Issue 119 reports what that cost when three agent loops and the owner worked ky1ejs/pillar at once on 2026-12-13: main moved under open PRs faster than they finished a review round. PR 43 was reviewed "ok to merge", conflicted, was rebased, drew a blocking finding caused by the rebase, conflicted again and needed a fourth full review. PR 35 passed review on its head twice and failed both times on the merge with main, which GitHub showed as mergeable with green CI; only a reviewer who tested the merge caught it. Each rebase, CI and review loop cost 30 to 60 minutes, and three tasks reached the review-cycle limit only because of it, so the human was asked for "one more review" three times and said yes each time.

## Choice

- Decision 0007 stands: no up-to-date rule, merge on green, watch main.
- The cold reviewer tests the PR's head merged with the base branch's current tip by default, not the head alone, and says in its summary which commit it tested. It makes the merge with `git merge-tree --write-tree` and `git commit-tree`, which move no ref and touch no work tree, so the reviewer stays comment-only and the hard stops allow it; a real `git merge` stays refused. A conflict is reported in the summary, not as a finding, and the head is tested alone. A failure only on the merge result is a finding like any other.
- The merge gate prints a `main moved:` warning, never a refusal, when the branch is behind main and main changed files the PR touches after the PR's CI started. It reads the compare of the head with main and each of main's newer commits (up to 20; past that, every file main changed since the branch point counts). A failed read prints nothing.
- Before a PR's first review on its current changes, that warning sends it to a rebase-only author, once per review, so CI tests the merge before the review rather than after.
- The loop merges reviewed PRs before new work on their files: cleared PRs merge first in a round, and a ready task whose description names a cleared, unmerged PR's files waits while other ready tasks exist.
- A full review needed only because main moved (the review before it left no finding open, and every author since only resolved rebase conflicts) doesn't add to `review_cycle` and doesn't put the task at the limit. Two such reviews per task are free; from the third they count, so a PR main keeps overtaking still reaches the human.
- For several loops on one repo, each run's `GOAL.md` names the paths its goal owns with `- owns:` lines, and intake warns when two active runs claim the same paths. The lines lock nothing.

## Reason

- Two of the run's blocking findings existed only on the merge result, so testing the head alone missed them while the gate let the PR merge.
- The limit exists to bring the human in when review isn't converging. A review forced by main's movement says nothing about the PR's quality, and the human's answer was always yes.
- Rebasing before the review costs a CI run; rebasing after it costs a CI run and a full review.
- Keeping the warning advisory keeps decision 0007's trade: most PRs behind main still merge cleanly and pass.

## Trade-offs

- The reviewer runs tests on the merge result, and on the head too when the merge result fails, so a failing review costs more test time.
- The warning reads time stamps: it assumes CI ran on the host's merge of the PR with main as main stood when CI started (GitHub Actions' `pull_request` event). CI that runs only on the head is tested against none of main's newer commits, and the warning can miss those. Commits that landed between the CI event and its start can raise a warning CI did cover.
- The CI start time is the earliest check's `startedAt` on the head. A re-run job reports a new start but still tests the merge it first tested, so main's commits in between can be missed. A commit pushed straight to main carries its local committer date, which can predate CI's start, so it can be missed too.
- The gate also runs inside the hard-stop hook at every merge, so the compare and up to 20 commit reads add to that hook's time, well inside its timeout.
- The free reviews let a task take up to two more full reviews than the limit before the human hears of it.
- `- owns:` lines rest on the parent's reading of the decomposition, and other clones' runs are seen only when the human names them.

## What would reopen it

- Main going red from PRs whose reviewed merge result passed, which would point at a merge queue (as 0007 says).
- Tasks reaching the limit through main-moved reviews despite the two free ones.
- Rebase-only authors started for warnings that CI had in fact covered, often enough to cost more than the reviews they save.
