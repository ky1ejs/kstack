# 0040: Cold reviewers review another commit in a plain clone, never a worktree

Date: 2026-12-19

Its clone command is superseded by [0049](0049-cold-reviewers-clone-with-git.md): a reviewer clones with `git clone --branch <head>` and falls back to `gh repo clone` where git has no credentials. The rest of 0040 stands, but for the hook refusing a reviewer every checkout and the worktree rule kept as it was: see [0057](0057-agent-loop-local-git-in-the-reviewers-clone.md).

## Context

`REVIEW.md` step 4 had a reviewer whose checkout sat at another commit add a detached worktree in a temp folder and remove it with `git worktree remove --force`. In an agent-loop run on ky1ejs/pillar (agent-loop 0.15.21, 2026-12-13 to 14), every cold reviewer that did this was refused the removal: `hard-stops.sh` refuses `git worktree remove` for a folder without the loop's worktree prefix. Each fell back to `rm -rf`, which left a stale worktree record in the parent's repo. Twice a reviewer's clone landed inside the parent's checkout, after a refused `mkdir` or `cd` left `gh repo clone` running in the wrong folder (issue 120, items 1 and 2).

Two fixes were open: let a reviewer remove a worktree it made under the run's `work/` folder, or have reviewers stop making worktrees.

## Choice

- A reviewer whose checkout isn't at the PR's head makes a plain clone, never a git worktree. The folder is the one whoever started it names (an agent loop names `<run-dir>/work/<task>/review-<n>/`), or else a new temp folder.
- It runs `mkdir -p <scratch dir>`, then `gh repo clone <owner>/<repo> <scratch dir>/repo -- --branch <head branch>`, as two commands with the folder named in full and passed to the clone, then checks `git -C <scratch dir>/repo rev-parse HEAD` against the head SHA it read, and removes the whole folder with `rm -rf` when it finishes.
- `fetch-pr.sh` prints `headRepo` (the head's `owner/repo`, null when the fork is gone), so a PR from a fork clones the fork. When it is null, the reviewer clones the base repo and fetches the head from `refs/pull/<number>/head`, which the host keeps after the fork is deleted, names it with a `review-head` branch and clones that beside it.
- `hard-stops.sh` keeps its worktree rule as it was, and its hint to a reviewer refused a checkout now points at the clone. For the reviewer it refuses a `git branch` that makes, moves or deletes a branch in the loop's repo or its worktrees (one that names its repo with `--git-dir`, `--work-tree`, `GIT_DIR=` or `GIT_WORK_TREE=` counts as the loop's repo), and a clone with no target folder or into a working tree of the repo (a relative target read from the `-C` folder), so the trial merge's `review-merge` branch and the clone stay in the scratch folder.

## Reason

- **The worktree rule protects the loop's own worktrees.** Widening it for reviewers would rest on reading which agent made which folder, which a text matcher does poorly. A clone touches nothing in the parent's repo, so there is nothing to clean up there.
- **The commands the hook already allows a reviewer cover it.** `gh repo clone` with `--branch` checks out the head without `git checkout` or `git switch`, which the hook refuses a reviewer.
- **Naming the folder in the clone command** keeps a refused `mkdir` or `cd` from sending the clone into the parent's checkout.

## Trade-offs

- A clone costs a full fetch per review, where a worktree shared the repo's objects.
- `--branch` checks out the branch's current head, so a push between the PR read and the clone puts the clone ahead of what was read. The `rev-parse` check catches it, and the reviewer reads the PR again.
- A PR whose fork was deleted takes a clone of the base repo and a fetch of `refs/pull/<number>/head`, one more step than a live fork. Where the host keeps no such ref, the `rev-parse` check fails and the reviewer reviews from the diff, as it does when it can't get the code.

## What would reopen it

A hook that can tell a reviewer's own worktree from the loop's reliably, or clones too slow for the repos the loop works in.
