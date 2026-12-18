# 0026: Delta checks confirm small blocking fixes, and a moved patch keeps its review

Date: 2026-12-18

## Context

In eight agent-loop runs (Dec 10 to 14, 2026), the loop ran 241 cold reviews over 105 PRs, and 32 PRs got three or more. A full cold review averaged about $1.10. A delta check, which reads only what changed since the last full review with the earlier findings as input, averaged about $0.48 where one ran. But a delta check was allowed only after a full review with nothing blocking, so every blocking finding, however small its fix, bought another full review. Issue 116 puts a delta check from round 2 on at $40 to $60 saved across those runs.

Issue 116 also found three rebases in one run (PRs 14, 38 and 57 on ky1ejs/pillar) that started a reviewer only to say "same changes". The merge gate compared each file's patch text, hunk headers included, so when main changed lines above the PR's own edit, the moved line numbers read as new changes.

## Choice

- A delta check may follow any full review, including one with blocking findings, when the author's changes since that review stay within the delta check's limits: no file added or deleted, 40 lines or fewer, no behaviour no finding asked for. A disputed blocking finding still needs a full review. One delta check per full review, and any change after it, or any blocking issue it finds or blocking fix it finds incomplete, needs a full review next.
- At the review-cycle limit the same holds: small fixes to the limit review's blocking findings get a delta check, on the narrower bar, instead of stopping for the human. The task stops only when the next check would be a full review.
- `review-verdict.sh` and the `loop-review` CI job compare each file's patch with its `@@` hunk headers blanked, so a rebase that only moves the PR's lines keeps the review. `scripts/validate.sh` checks that both use the same filter, and the merge-gate evals cover a moved patch and a moved patch with a changed line.
- Review tiers stay as decision 0020 set them: every review, delta checks included, on the strong tier.

## Reason

- **The delta check already judges fixes.** It reads each finding, its thread and its fix, runs the tests that cover the changed files, and raises any blocking finding it sees. A small blocking fix is the same kind of change as a small non-blocking one; only a dispute needs the fresh read of the whole PR that a full review gives.
- **The 40-line and file limits stay**, so a large fix, or one that touches what no finding asked about, still gets a full review.
- **Line numbers carry no review content.** The patch's own lines, context included, are still compared, so a change to any line the PR touches, or to its context, still needs a review. This is close to what `git patch-id` ignores, without needing a checkout in the CI job.
- **The tier stays strong.** In the pillar run strong-tier reviewers found real bugs in rebases and delta rounds, so a cheaper tier for code reviews isn't proven safe. Docs-only PRs on a cheaper tier, which issue 116 also proposes, is left open.

## Trade-offs

- A blocking fix that is small but wrong in a way the delta check misses now merges without a second full review. The delta check runs the tests and reads the changed lines, and any later change still buys a full review.
- A PR whose patch has the same lines, context included, at another place in the same file keeps its review. That needs a block of identical lines elsewhere in the file and an edit that moved there; the same gap exists in `git patch-id`.
- Repos that copied `templates/ci/loop-review.yml` keep the old filter, and so refuse a moved patch the merge gate allows, until they copy the template again. The stricter check is the old behaviour, so nothing merges that shouldn't.
