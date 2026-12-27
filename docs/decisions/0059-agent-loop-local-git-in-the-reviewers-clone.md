# 0059: cold reviewers may use local git in their own clone, and a worktree inside a loop worktree can be removed

Date: 2026-12-26

## Context

Two hook rules left agents with work they couldn't finish (issue 226, from an agent-loop run on ky1ejs/pillar):

- 0040 gave a cold reviewer a plain clone, but `hard-stops.sh` still refused it `git checkout`, `reset` and `commit` everywhere, that clone included. A reviewer that wanted to show a new test failing on the old source built the commit with `read-tree`, `write-tree` and `commit-tree` instead, which the hook doesn't refuse.
- An author made a worktree in a git-ignored folder inside its own `loop-` worktree. `git worktree add` passed, and `git worktree remove` was refused because the folder lacks the prefix. It asked the parent to run the refused command.

## Choice

- The hard stops let the cold reviewer run `checkout`, `switch`, `restore`, `reset`, `commit` and `stash` in its own clone: `git -C <full path>`, where git itself says the work tree is under `<run-dir>/work/` and holds its own `.git` folder. Everything else stays refused: a push from anywhere, a relative or built path, a `cd` instead of `-C`, a linked worktree, `--git-dir`, `--work-tree` and the variables like them, a clone whose `core.worktree` points elsewhere, a clone that isn't there yet, and one outside the run's `work/` folder.
- `git worktree remove` passes for a worktree of the loop's repo that sits inside one of the loop's own (prefixed) worktrees. The cold reviewer, which makes no worktrees, stays refused.
- `LOOP.md` says a refused command ends there: the agent runs the command the refusal names, if any, or else stops and reports it. `REVIEW.md` gives the cold reviewer the same rule, since it doesn't read `LOOP.md`: it may also leave the check out and say so in its summary.

## Reason

- **The clone holds nothing of the loop's.** Local commands change only its own files and refs, and its `origin` is reached only by a push, which stays refused.
- **Asking git where the work tree is** follows links, `..` and `core.worktree` as the command itself will, where folding the path as text wouldn't.
- **Refusing the plumbing too was the other way to close the gap.** It would have broken the trial merge (`merge-tree`, `commit-tree`) and left no way to do the check.
- **Refusing `git worktree add` without the prefix** would stop a harmless step, and the removal can be checked exactly against `git worktree list`.

## Trade-offs

- The hook can't tell one reviewer's clone from another's, or from any other clone under `work/`, which is the run's scratch space.
- The check reads the clone as it is before the command runs, so a command that swaps the folder for a link, or empties it, and then checks out in it gets past. The one form refused is removing or moving the clone's `.git` in the same command, after which git would find the loop's repo above it. The hook is best-effort (0054), and the loop's branches on the host are still out of reach.
- A reviewer with a clone in a temp folder, against `LOOP.md`, is still refused.

## What would reopen it

A run that keeps reviewers' clones outside `<run-dir>/work/`.
