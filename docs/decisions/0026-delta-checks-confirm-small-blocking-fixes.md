# 0026: Delta checks confirm small blocking fixes, and a moved patch keeps its review

Date: 2026-12-18

Superseded in part by [0045](0045-agent-loop-gate-waits-10-minutes-on-a-running-review-job.md): the merge gate waits on a queued or running `loop-review` job only for 10 minutes from the review, then refuses with a reason for the human. The rest of 0026 stands.

## Context

In eight agent-loop runs (Dec 10 to 14, 2026), the loop ran 241 cold reviews over 105 PRs, and 32 PRs got three or more. A full cold review averaged about $1.10. A delta check, which reads only what changed since the last full review with the earlier findings as input, averaged about $0.48 where one ran. But a delta check was allowed only after a full review with nothing blocking, so every blocking finding, however small its fix, bought another full review. Issue 116 puts a delta check from round 2 on at $40 to $60 saved across those runs.

Issue 116 also found three rebases in one run (PRs 14, 38 and 57 on ky1ejs/pillar) that started a reviewer only to say "same changes". The merge gate compared each file's patch text, hunk headers included, so when main changed lines above the PR's own edit, the moved line numbers read as new changes.

## Choice

- A delta check may follow any full review, including one with blocking findings, when the author's changes since that review stay within the delta check's limits: no file added or deleted, 40 lines or fewer, no behaviour no finding asked for. A disputed blocking finding still needs a full review. One delta check per full review, and any change after it, or any blocking issue it finds or blocking fix it finds incomplete, needs a full review next.
- At the review-cycle limit the same holds: small fixes to the limit review's blocking findings get a delta check, on the narrower bar, instead of stopping for the human. The task stops only when the next check would be a full review.
- When the merge base moved since the review (a rebase), `review-verdict.sh` and the `loop-review` CI job compare each file's patch with its `@@` hunk headers blanked, so a rebase that only moves the PR's lines keeps its review. On the same merge base, line numbers still count, so a push that moves an edit needs a review. `scripts/validate.sh` checks that both use the same filter and test, and the merge-gate evals cover each case.
- The merge gate reads a failing `loop-review` status beside a review that clears the PR as the review's mirror, not as failing CI. While the status is older than the review and the review is under 10 minutes old, or the job is running, the gate says to wait, and the loop runs it again a minute later. A status set after the review, or one the job left for 10 minutes, gets a reason that names the job, and the loop raises a decision instead of starting an author who can't fix it.
- Review tiers stay as decision 0020 set them: every review, delta checks included, on the strong tier.

## Reason

- **The delta check already judges fixes.** It reads each finding, its thread and its fix, runs the tests that cover the changed files, and raises any blocking finding it sees. A small blocking fix is the same kind of change as a small non-blocking one; only a dispute needs the fresh read of the whole PR that a full review gives.
- **The 40-line and file limits stay**, so a large fix, or one that touches what no finding asked about, still gets a full review.
- **Line numbers carry no review content after a rebase.** The patch's own lines, context included, are still compared, so a change to any line the PR touches, or to its context, still needs a review. This is close to what `git patch-id` ignores, without needing a checkout in the CI job. Only a moved merge base can move the PR's lines without the author moving them, so that is the only case that ignores them.
- **The tier stays strong.** In the pillar run strong-tier reviewers found real bugs in rebases and delta rounds, so a cheaper tier for code reviews isn't proven safe. Docs-only PRs on a cheaper tier, which issue 116 also proposes, is left open.

## Trade-offs

- A blocking fix that is small but wrong in a way the delta check misses now merges without a second full review. The delta check runs the tests and reads the changed lines, and any later change still buys a full review.
- A rebase that also moves an edit to another block of identical lines in the same file, context included, keeps its review. That needs a rebase and a hand-moved edit in one push, into repeated lines such as two alike workflow jobs; the same gap exists in `git patch-id`.
- Repos that copied `templates/ci/loop-review.yml` keep the old filter, and so refuse a moved patch the merge gate allows, until they copy the template again. The stricter check is the old behaviour, so nothing merges that shouldn't, and the task waits on the human's decision.

## What would reopen it

- A delta check after a blocking review that passes a bug a full review would have caught.
- An edit moved within repeated lines that gets through on a kept review.
- Data showing a cheaper tier is safe for delta checks or docs-only PRs (the open part of issue 116).
