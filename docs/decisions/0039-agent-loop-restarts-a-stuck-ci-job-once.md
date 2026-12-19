# 0039: The agent loop treats a CI job past three times its usual duration as stuck

Date: 2026-12-19

## Context

In an agent-loop run on ky1ejs/pillar (2026-12-13 to 14), a `test-ios` job ran for over an hour on a `main-fix` PR while main was red. Nothing in `LOOP.md` gave a CI job a limit: `wait-checks.sh` gives up after 30 minutes and is started again, so the loop kept waiting while every merge was held (issue 120, item 8).

## Choice

- A CI job still running past about three times its usual duration is stuck. Its usual duration comes from that job's recent finished runs on the repo host, such as the last five that passed on main.
- The parent, not an author, raises a decision asking the human to cancel the run and re-run the job once, naming the job, its run, how long it has run and its usual duration, and notes it in the task's comments (the round comment for a job on main). The hard stops leave cancelling a run to the human, and the host re-runs only a finished run, so the re-run rule for a failing check can't restart a job that is still running.
- A job that sticks again after its re-run counts as failing, so the task goes to an author.

## Reason

- **A multiple of the job's own history** fits every repo, where a fixed number of minutes would be too short for an iOS build and too long for a lint.
- **Three times** leaves room for a slow runner or a cold cache, which often doubles a run, while catching a hang well inside the hour that holds a red main.
- **Once** matches the re-run rule for a flaky check, so a job that hangs every time reaches an author rather than looping.

## Trade-offs

- A job with too few recent runs to judge has no usual duration; the parent waits as before until it has one.
- A real slowdown, such as a larger test suite, looks stuck the first time and costs one re-run.
- Each stuck job costs the human a decision. Letting the loop cancel runs would save it, but a run ID doesn't say which workflow it belongs to, so the hard stops would let the loop cancel a deploy as easily as a test.

## What would reopen it

The repo host gaining a per-job timeout the loop can set, a hard stop that can tell a loop PR's test run from other runs, or runs where three times proves too tight or too loose.
