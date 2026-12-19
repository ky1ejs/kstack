# 0048: A loop PR that leaves a shared commit hands it back

Date: 2026-12-19

Supersedes the part of [0042](0042-agent-loop-review-check-gates-only-loop-branches.md) that leaves a PR held by a loop PR's old status until someone re-runs its job or pushes to it. The rest of 0042 stands, including that a PR sharing its head commit with an open loop PR sets no status of its own.

## Context

With `LOOP_BRANCH_PREFIX` set, `templates/ci/loop-review.yml` sets no status for a PR outside the loop's branches whose head commit an open loop PR shares, and leaves the loop PR's own status there. That status stayed on the commit after the loop PR closed or pushed a new commit, and nothing ran for the other PR then: the workflow ran only on that PR's own events, and the loop PR's later runs wrote to its new head. If the loop PR's last status was `failure`, a person's or bot's PR stayed held until someone re-ran the job or pushed to it (issue 166, from the round-3 review of PR 162).

## Choice

- The workflow also runs on `pull_request` `closed`.
- A run for a closed PR, whatever event started it, never sets a status on its own head, since that commit may be another PR's now. When the closed PR is the loop's, it lists the open PRs on its head commit, itself left out. When none of them is the loop's and at least one remains, it sets the same passing status those PRs would have set themselves. When the list or the status write fails, the job fails with an error naming the commit.
- A loop PR's `synchronize` run does the same for the commit it left, the event's `before`, then sets its new head's status as before. A failure there only warns, since the run's own job is the new head's status.
- With the prefix variable unset or empty, nothing is handed back: every PR is gated by its own runs, as before.

## Reason

- **The loop PR's run is the one that knows it left.** The other PR has no event when the loop PR closes or moves, and a schedule that sweeps commits would need write access on a timer and a list of every open PR.
- **Only the loop PR's absence is new information.** The other PRs' runs already decided they would pass but for the loop PR, so the hand-back sets exactly what they would have set, and only once no loop PR remains on the commit, so it can't pass over a loop PR's verdict.
- **A closed PR keeps out of the commit's status.** A review event on a closed loop PR used to set a status on a commit another PR may now hold; skipping it keeps a released PR from being held again.

## Trade-offs

- The per-PR concurrency group cancels a run when the next one starts. A second push to a loop PR soon after the first can cancel the run that would hand back the first commit, and the next run hands back only the commit it left. A loop PR's `closed` run can cancel its in-flight run the same way. The held PR then waits for a re-run of its job or a push, as before this record.
- The hand-back reads GitHub's list of PRs on a commit. If that list lags and still shows the loop PR on the commit it left, the loop PR is left out by number, but another loop PR shown there still holds the commit, which fails closed.
- Repos keep the old behaviour until they copy the template again.

## What would reopen it

- A held PR seen waiting after a loop PR closed or moved, with no cancelled run to explain it.
- A repo host event that runs on every PR whose head commit's statuses change, which would let the held PR re-check itself.
