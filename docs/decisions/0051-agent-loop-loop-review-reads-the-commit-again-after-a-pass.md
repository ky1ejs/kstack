# 0051: loop-review reads a commit's PRs again after it passes the commit

Date: 2026-12-19

Narrows the claim in [0048](0048-agent-loop-loop-prs-hand-back-a-shared-commit.md)'s Reason that the hand-back "can't pass over a loop PR's verdict", and adds a second read to the passes that 0042 and 0048 set. The rest of both stands.

## Context

`templates/ci/loop-review.yml` passes a commit for a PR outside the loop's branches in two places: the `loop-review-verdict` job, when the PR's head commit has no open loop PR, and the `loop-review-handback` job, when a loop PR leaves a commit and no open PR left there is the loop's. Both list the open PRs on the commit, then write `success`. A loop PR that opens on the commit between the list and the write, or that GitHub's list of PRs on a commit hasn't caught up with, isn't seen, so the pass can land over that loop PR's own `failure`, on a head no review has cleared. The hand-back read its own PR again after the write, but not the commit's other PRs (issue 191, from the round-3 review of PR 180).

## Choice

- After its pass, the hand-back lists the open PRs on the commit again, beside its second read of the PR that left. If the PR is back on the commit, any listed PR is on one of the loop's branches, or either read fails, it sets `failure` on the commit and fails, naming the loop PRs it saw. Re-running `loop-review-verdict` on each loop PR on the commit sets its own verdict again; if none is there, a re-run of the hand-back passes the commit.
- The verdict job does the same after it passes a PR outside the loop's branches: it lists the open PRs on the head commit again, and sets `failure` and fails if one is the loop's or the list won't read.
- The harness runs both steps with a list that shows a second loop PR, a media-branch PR or another non-loop PR only on the read after the write, and with that read failing.

## Reason

- **The second read covers the list-then-write window.** A loop PR that opened before the write and that GitHub lists by the second read is seen, so the pass doesn't stay over its verdict. A loop PR that opens after the second read starts its own verdict run on that event, and that run writes after the pass.
- **Failing closed is the same answer the hand-back already gives.** When the loop PR that left comes back, the hand-back sets `failure` and leaves its own verdict run to set the status. A second loop PR is the same case: this job can't tell its verdict from the commit, and a `failure` holds it until its own run sets it, while a pass could let it merge unreviewed past the host.

## Trade-offs

- The claim narrows to this: the passes these jobs set don't stay over the verdict of a loop PR that GitHub's list shows by the read after the write. A loop PR that opened before the write but that the list still leaves out at that read, and whose own verdict run already wrote, can still end up under a pass. The merge gate, which reads the review itself, still holds for the loop's merges then.
- The verdict job is in the per-PR concurrency group with `cancel-in-progress`. A newer run of the same non-loop PR that cancels it between the write and the second read leaves the pass; the newer run then sees the loop PR and leaves the status as it is. The window is the time between two API calls.
- A loop PR the review had cleared that the second read sees gets `failure` too, and waits for a re-run of `loop-review-verdict` on it. The job's error says so on the run that set it; the merge gate's message for a red status set after a clearing review may point the human at the workflow copy instead.
- A failed second read fails the commit as well, holding the non-loop PRs there until the job is re-run, where before the pass stood. A transient read failure costs a re-run.
- If the `failure` write after a second read fails too, the pass stays on the commit. The job still fails, and its error says the pass may still stand and what to re-run: `loop-review-verdict` on each loop PR it saw, or, after a failed read, the job itself and then `loop-review-verdict` on any loop PR the re-run names.
- Repos keep the old behaviour until they copy the template again.

## What would reopen it

- A loop PR seen merging, or shown as passing, under a pass these jobs set, with no failed run of either job to explain it.
- GitHub giving a way to list a commit's PRs that is read-after-write consistent, or a conditional status write, which would close the lag window.
