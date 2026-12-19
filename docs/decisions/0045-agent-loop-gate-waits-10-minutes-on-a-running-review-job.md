# 0045: The merge gate waits 10 minutes from the review on a queued or running loop-review job too

Date: 2026-12-19

Supersedes the part of [0026](0026-delta-checks-confirm-small-blocking-fixes.md) that has the merge gate wait while the `loop-review` job is running, with no limit. The rest of 0026 stands.

## Context

Decision 0026 had the merge gate read a failing `loop-review` status beside a review that clears the PR as the review's mirror. While the status was older than the review and the review was under 10 minutes old, or the `loop-review-verdict` job was running, the gate said to wait. The running case had no limit, so a job stuck in the queue, through a runner outage or a check run the host leaves queued, held the task in "Mergeability not known yet" for good, and the loop ran the gate every minute without raising anything (issue 143).

## Choice

- A queued or running `loop-review-verdict` job is a wait for the same 10 minutes from the review's `submitted_at` as a status older than the review.
- Past that, a status older than the review with its job still queued or running gets its own reason: the job is still queued or running more than 10 minutes after the review, and the human re-runs or cancels it and checks the repo's runners, or checks the repo's workflow against `templates/ci/loop-review.yml`. Like the other `loop-review` reasons, it doesn't end "Run the gate again in a minute.", so the loop raises a decision (`LOOP.md` step 5, "Held by the gate for another reason").
- A status set after the review keeps 0026's reason, an older copy of the workflow, whether or not a run is still going: that status shows the job ran on the review.

## Reason

- **One limit for every wait on the job.** Ten minutes is how long 0026 already gives a status to catch up with a review, and a queued job needs no longer to start on a working runner.
- **The gate doesn't know a run's age.** Each review event starts a new run and cancels the one before, so a run can be a minute old while the review is an hour old. The reason says only what the gate knows: the run is going now, more than 10 minutes after the review.
- **A status set after the review** proves the job ran on it, so a failing status then points to the workflow, not the runners.

## Trade-offs

- A job that is only slow, such as one queued behind other work on a busy runner for more than 10 minutes, now raises a decision the human may find already settled.

## What would reopen it

Runs where the 10 minutes proves too short for a queued job on a working runner, or a gate that reads the run's own start time.
