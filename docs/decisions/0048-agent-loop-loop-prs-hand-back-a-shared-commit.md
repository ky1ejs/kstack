# 0048: A loop PR that leaves a shared commit hands it back

Date: 2026-12-19

Narrowed in part by [0051](0051-agent-loop-loop-review-reads-the-commit-again-after-a-pass.md): the hand-back also lists the commit's PRs again after its pass and fails the commit if one is the loop's, and the claim that it can't pass over a loop PR's verdict holds for loop PRs GitHub's list shows by that read. The rest of 0048 stands.

Supersedes the part of [0042](0042-agent-loop-review-check-gates-only-loop-branches.md) that leaves a PR held by a loop PR's old status until someone re-runs its job or pushes to it. The rest of 0042 stands, including that a PR sharing its head commit with an open loop PR sets no status of its own.

## Context

With `LOOP_BRANCH_PREFIX` set, `templates/ci/loop-review.yml` sets no status for a PR outside the loop's branches whose head commit an open loop PR shares, and leaves the loop PR's own status there. That status stayed on the commit after the loop PR closed or pushed a new commit, and nothing ran for the other PR then: the workflow ran only on that PR's own events, and the loop PR's later runs wrote to its new head. If the loop PR's last status was `failure`, a person's or bot's PR stayed held until someone re-ran the job or pushed to it (issue 166, from the round-3 review of PR 162).

## Choice

- The workflow also runs on `pull_request` `closed`.
- A run for a closed PR, whatever event started it, never sets a status on its own head in the `loop-review-verdict` job, since that commit may be another PR's now.
- A second job, `loop-review-handback`, runs only on a PR's `closed` and `synchronize` events, and only acts for a loop PR. It lists the open PRs on the commit the PR left, itself left out: its head commit when it closed, or the event's `before` on a push. It first reads the PR live and hands nothing back while it is open on that commit again (reopened, pushed back to it, or the job re-run after either), since the commit is then its own head and the list leaves it out by number. When none of the listed PRs is the loop's and at least one remains, it sets the same passing status those PRs would have set themselves, then reads the PR again: if it is back on the commit, or won't read, it sets `failure` there and fails, so the loop PR's own verdict run has to set the status again (PR 180 round-2 review). When the PR read, the list or the status write fails, the job fails with an error naming the commit, and a re-run of it tries again from the same event.
- The per-PR concurrency group, with `cancel-in-progress`, moves from the workflow to the `loop-review-verdict` job. The hand-back job is in no group, so no later event cancels it: not a second push, not the `closed` run, and not the review events that follow every push, since each reply on a review thread is a submitted review (PR 180 review).
- The merge gate and `wait-checks.sh` leave `loop-review-handback` out of CI, as they leave out `loop-review-verdict`: it is skipped on most events and writes only to a commit the PR left.
- With the prefix variable unset or empty, nothing is handed back: every PR is gated by its own runs, as before.

## Reason

- **The loop PR's run is the one that knows it left.** The other PR has no event when the loop PR closes or moves, and a schedule that sweeps commits would need write access on a timer and a list of every open PR.
- **Only the loop PR's absence is new information.** The other PRs' runs already decided they would pass but for the loop PR, so the hand-back sets exactly what they would have set, and only once no loop PR remains on the commit, so it can't pass over a loop PR's verdict.
- **A closed PR keeps out of the commit's status.** A review event on a closed loop PR used to set a status on a commit another PR may now hold; skipping it keeps a released PR from being held again.

## Trade-offs

- The hand-back has its own job, so the verdict job's script and the hand-back's both define which branches are the loop's and how to list the PRs on a commit. The harness checks the two definitions match, and checks the workflow's events, the hand-back's event fields and which job is in the concurrency group, since running the steps alone can't.
- Each PR's push and close adds a `loop-review-handback` check run to its head, skipped on other events. The merge gate leaves it out, but a person reading the PR's checks sees one more.
- Two hand-back runs can run at once, one per commit a loop PR left, and each writes only to its own commit, so they can't undo each other. A hand-back and a held PR's own verdict run can both write to the same commit; both write the same passing status, and the hand-back writes `failure` only when the loop PR may be back there, when the held PR's run would write nothing.
- The hand-back reads GitHub's list of PRs on a commit. If that list lags and still shows the loop PR on the commit it left, the loop PR is left out by number, but another loop PR shown there still holds the commit, which fails closed.
- Leaving the loop PR out by number would also hide it when it is back on the commit: closed and reopened before the `closed` run, pushed and then pushed back, or a failed hand-back re-run after either. The hand-back would then pass the loop PR's own unreviewed head. So it trusts the number only once a live read shows the PR closed or on another head, and reads it again after the write. A PR that comes back between the two reads gets `failure`, not its verdict, until its own verdict run sets the status again; that run starts after the event that put it back, and a failed hand-back says to re-run it. A PR that comes back after the second read needs nothing more: the event that put it back starts a verdict run that writes after the hand-back. If GitHub's read lags behind the event that put the PR back, a pass can still land after that PR's own verdict run; the merge gate, which reads the review itself, still holds then.
- Repos keep the old behaviour until they copy the template again.

## What would reopen it

- A held PR seen waiting after a loop PR closed or moved, with no failed `loop-review-handback` run to explain it.
- A repo host event that runs on every PR whose head commit's statuses change, which would let the held PR re-check itself.
