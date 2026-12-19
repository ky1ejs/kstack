# 0053: the merge gate names the loop-review re-run for a failure set after a pass

Date: 2026-12-19

Closes the gap [0051](0051-agent-loop-loop-review-reads-the-commit-again-after-a-pass.md) leaves in its Trade-offs, where the merge gate's message for a red `loop-review` status set after a clearing review may point the human at the workflow copy. The rest of 0051 stands.

## Context

`harness/merge-gate.sh` refuses a PR whose latest review clears it while its `loop-review` status is failing. When that status was set after the review, the job did run on the review and still disagreed, which used to mean only one thing: the repo's copy of `templates/ci/loop-review.yml` is older than the gate. So the gate told the human to copy the template in again.

Since 0051, the current template also sets `failure` after a clearing review: when the verdict job's second read, or the hand-back's, sees a loop PR on a commit it just passed for another PR, or can't read the commit's PRs. A fresh copy of the template doesn't clear that status; a re-run of `loop-review-verdict` on the loop PR, or a push to it, does (issue 206, from the round-2 review of PR 196).

## Choice

- Every failure those second reads set says `re-run loop-review-` in its status description (`loop-review-verdict`, or `loop-review-handback` after a list that won't read). The template's comments say the gate reads it.
- For a failing `loop-review` status set after a clearing review, the gate reads the head commit's combined status. A `loop-review` description with that phrase, or with `may be on this commit` in case the 140-character limit cut it, gets a message telling the human to re-run the `loop-review-verdict` job on this PR (or push to it), and that a new copy of the template won't clear it. Any other description keeps the copy-the-template message. When the read fails, the message gives both fixes and which description each fits.
- The gate never prints the description, since anyone who can set a status can write it.
- The harness tests run the gate with each failure description the template writes, read from the template itself, so the two can't drift apart; the merge-gate evals replay both messages and the unread case.

## Reason

- **The description is the only thing that tells the two apart.** Both statuses are `failure`, set by the same context after the same review. The template already writes a description that names the re-run, so the gate needs no new field from the workflow, and an older copy of the template still gets the message it needs. A copy from before the hand-back's own check (0048's first version) never writes the phrase, so its failures get the copy message. A copy from the hand-back's check up to 0051 writes the phrase only on its "Loop PR may be back on this commit" failure, which a re-run of that PR's `loop-review-verdict` also clears, so the re-run message is right for it too.
- **Only this PR's own verdict run sets its status again.** The other PR's verdict job leaves the status to the loop PR, and a hand-back that sees a loop PR on the commit leaves it too, so re-running either of those doesn't help. The loop can re-run only failed jobs, and the loop PR's own verdict job passed, so the re-run is the human's.

## Trade-offs

- A status description is free text, so a status set by anything else in the repo that happens to say `re-run loop-review-` gets the re-run message. Only workflows that post statuses can set one, and the hard stops and merge gate already refuse a loop PR's workflow that touches statuses.
- The gate makes one more API read, only on this refusal path.

## What would reopen it

- The template writing these failures in a way the gate can't read from the status, such as through a check run instead of a commit status.
- A failure after a clearing review that a re-run of the PR's verdict job doesn't clear, while its description says to re-run one.
