# 0047: The hard stops hold in a clone under the run folder

Date: 2026-12-19

## Context

The hard stops find the run from the cwd the hook input names: the marker `<git-common-dir>/loop/active` of the repo that holds that cwd, or `AGENT_LOOP_RUN_DIR`. 0040 moved cold reviewers from a git worktree, which shares the loop repo's common dir, to a plain clone at `<run-dir>/work/<task>/review-<n>/repo`. That clone has its own `.git` and no marker, so a hook whose cwd was inside it found no run and allowed everything: a merge, an approval, and a push to main with `git -C <loop repo>` (issue 169, from the round-3 review of #160). No agent is known to send such a cwd today, since none is known to carry a reviewer's `cd` into the hook's cwd, but Cursor's persistent shell might.

Two fixes were open: have `al_find_run_dir` go up from a folder under a repo's `loop/` folder to that repo's marker, or have the loop start each reviewer with `AGENT_LOOP_RUN_DIR` set.

## Choice

- `al_find_run_dir` (`harness/lib.sh`), when the cwd's own repo has no marker, goes up the cwd's path one `loop/` folder at a time (`al_enclosing_loop_dir`). The first folder above a `loop/` that is its own repo's git common dir and holds `loop/active` gives the run. It also sets `AL_COMMON` to that common dir.
- `hard-stops.sh` takes the loop repo's common dir from `AL_COMMON`, so the run state it guards and the reviewer's branch and clone rules name the loop's repo, not the clone's, and lists the loop's working trees from that common dir.
- `LOOP.md` keeps the reviewer's clone under the run folder, never in a temp folder, and says why. `REVIEW.md` says the hooks find the run from a clone under `work/`, and not from one in a temp folder.

## Reason

- **An agent-neutral way to set `AGENT_LOOP_RUN_DIR` for a reviewer doesn't exist.** The hooks run in the agent's own process environment, set when the session starts. A subagent started by a tool call shares it, and an `export` in a shell command reaches only that shell. The variable covers a clone in a temp folder only for a session the human started with it.
- **The walk covers every loop reviewer.** `LOOP.md` names the scratch folder under the run folder, which defaults to `<git-common-dir>/loop/<goal-slug>/`, so every clone a loop reviewer makes is under a `loop/` folder of the repo that holds the marker.
- **Nothing outside a `loop/` path changes.** A cwd whose path holds no `loop/` folder costs no git call, and a work tree with a `loop/active` file of its own doesn't count, since the folder above `loop/` must be a git common dir.
- **The reviewer's own work in its clone goes on.** With the loop's common dir in `COMMON`, a branch write in the clone is not a write to the loop's repo, so the trial merge's `review-merge` branch stays allowed from inside the clone.

## Trade-offs

- A run folder outside its repo's git common dir isn't found from a clone inside it. Only `AGENT_LOOP_RUN_DIR` names such a folder, and then the variable applies from any folder.
- A clone in a temp folder, as a reviewer started outside a loop makes, still finds no run. Outside a loop there is none to find.
- Any repo under a marked repo's `loop/` folder gets that run's hard stops, not only a reviewer's clone. Nothing else is expected there: it is the run's scratch space.

## What would reopen it

An agent that lets a parent set a subagent's hook environment, or a run folder that intake puts outside the git common dir.
