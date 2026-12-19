# NNNN: The agent loop treats a CI job past three times its usual duration as stuck

Date: 2026-12-19

## Context

In an agent-loop run on ky1ejs/pillar (2026-12-13 to 14), a `test-ios` job ran for over an hour on a `main-fix` PR while main was red. Nothing in `LOOP.md` gave a CI job a limit: `wait-checks.sh` gives up after 30 minutes and is started again, so the loop kept waiting while every merge was held (issue 120, item 8).

## Choice

- A CI job still running past about three times its usual duration is stuck. Its usual duration comes from that job's recent finished runs on the repo host, such as the last five that passed on main.
- The parent cancels the run and starts the job again once, by the re-run rule for a failing check, where the token can, and notes it in the task's comments (the round comment for a job on main) with the job, how long it ran and its usual duration. Where the token can't, that rule's decision covers it.
- A job that sticks again after its re-run counts as failing, so the task goes to an author.

## Reason

- **A multiple of the job's own history** fits every repo, where a fixed number of minutes would be too short for an iOS build and too long for a lint.
- **Three times** leaves room for a slow runner or a cold cache, which often doubles a run, while catching a hang well inside the hour that holds a red main.
- **Once** matches the re-run rule for a flaky check, so a job that hangs every time reaches an author rather than looping.

## Trade-offs

- A job with too few recent runs to judge has no usual duration; the parent waits as before until it has one.
- A real slowdown, such as a larger test suite, looks stuck the first time and costs one re-run.

## What would reopen it

The repo host gaining a per-job timeout the loop can set, or runs where three times proves too tight or too loose.
