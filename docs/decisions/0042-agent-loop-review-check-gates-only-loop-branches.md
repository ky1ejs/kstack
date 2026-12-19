# 0042: The required loop-review check gates only the loop's branches

Date: 2026-12-18

Superseded in part by [0048](0048-agent-loop-loop-prs-hand-back-a-shared-commit.md): a loop PR that closes or pushes a new commit hands its old head commit back, passing the other PRs it held there, so they no longer wait for a re-run. The rest of 0042 stands.

Narrowed in part by [0051](0051-agent-loop-loop-review-reads-the-commit-again-after-a-pass.md): after a pass for a PR outside the loop's branches, `loop-review.yml` lists the commit's open PRs again and fails the commit if one is the loop's, so the other PR's run can now put a loop PR the review cleared back to failing, until its `loop-review-verdict` runs again.

## Context

agent-loop's default setup makes `loop-review` a required status check on main (`templates/rulesets/github-main.json`, the README's "Making the repo host enforce it too", LOOP.md intake and Hard stops). A ruleset's required check binds every pull request to main, not only the loop's. Once applied, a PR the owner opens by hand can't merge until a cold review clears it, and Dependabot's, Renovate's and every other automation's PRs never merge, since no cold review ever looks at them. The ruleset also has no bypass actors, so the owner can't merge around it. Issue 129 found this at intake on ky1ejs/homelab, where applying the printed ruleset would have blocked the owner's and every other session's PRs, and seven of eleven tasks waited on that decision.

The same issue found a second cost: `branch-rules.sh --check <job>` asks for CI jobs as required checks, but a job in a workflow that runs on pull requests only for some paths never reports on a PR outside them, so such a PR can't merge either.

## Choice

- `templates/ci/loop-review.yml` reads the repo variable `LOOP_BRANCH_PREFIX`. When it is set, a PR whose head branch is not the loop's gets a passing `loop-review` status at once, with a description that says it isn't a loop branch; a PR from the loop's branches is gated as before. The loop's branches are those that start with the prefix (matched as plain text) and the PR media branch, named by the repo variable `LOOP_MEDIA_BRANCH` or `loop-media` when unset, since the hook lets the loop push there too. The check stays required in the ruleset.
- The status sits on the head commit, which every PR with that head shares. So before passing a PR at once, the workflow lists the open PRs on its head commit. When one of them is the loop's, it sets no status and leaves the one the loop PR's own runs set from that PR's reviews, so both PRs show the loop PR's verdict. When the list can't be read, it sets no status and fails the job.
- With the variable unset or empty, every PR is gated, as the template always did. That is the default because a wrong guess at the prefix would let the loop's PRs through unreviewed, and gating too much only waits on a person.
- Intake reads the variable. Unset, it tells the human in the intake batch that their own and their bots' PRs will wait on a cold review until they set it. Set to anything but `GOAL.md`'s `branch-prefix`, it is a gap in the branch rules decision, as is a `GOAL.md` `media-branch` other than `loop-media` that `LOOP_MEDIA_BRANCH` doesn't hold.
- The hook refuses a file write through the API to a branch outside the prefix and the media branch, as it already refused a push there, so the loop's own commits land only on branches the workflow gates. It refuses one sent with `--input` too, since `gh` then takes the branch from the file and moves `-f` fields to the query string, and the hook doesn't read the file, and one with a `$` or backtick in its words, since an unquoted expansion in a value can split into `--input <file>` (issue 175), and one whose `gh` isn't its command's first word, since `eval`, `bash -c`, `sh -c` and `xargs` can read its words again or add to them.
- `branch-rules.sh` prints a `warning:` line, which doesn't change its exit code, for each workflow on main that runs on pull requests only for some paths, naming the `--check` values and already-required checks the file seems to define, and which are required. Intake raises the branch rules decision on a warning as on a gap, and proposes required jobs that always report.
- The ruleset template keeps no bypass actors: with the variable set, people and bots pass `loop-review` without one.

## Reason

- The issue's option 1 keeps the repo host's deterministic proof that the loop's PRs were reviewed and drops the cost for everyone else. Making the check opt-in (option 2) would drop the host's guard for the loop by default; a documented bypass (option 3) would still hold Dependabot and every bot.
- A ruleset can't require a check only for some head branches, but the workflow can decide what status to post.
- The prefix already names the loop's branches everywhere else: the hook lets the loop push only to branches with it and to the media branch, and `loop-status.sh` counts only those PRs. The media branch is the one exception, so the workflow gates it by name.
- A path-filtered required job can't be read reliably from the ruleset alone, and whether a job id matches a check name is a guess from YAML text, so it warns rather than counting as a gap.

## Trade-offs

- Anyone who can push a branch without the prefix skips the host's check. For people and bots that is the point. For the loop, the guarantee now rests on two other guards: the hard-stops hook, which refuses a push or an API file write to a branch without the prefix (the media branch aside, which the workflow gates by name), and the merge gate, which reads the review verdict itself whatever the status says. An agent running without the hooks, or an MCP server's branch tools the hook doesn't cover, could open an unprefixed PR that the host passes; LOOP.md step 9's check that the head branch is the one recorded on the task, named with the prefix, is the agent's own guard there.
- The variable must match `GOAL.md`'s `branch-prefix`, and `LOOP_MEDIA_BRANCH` its `media-branch` when that isn't `loop-media`. A mismatch passes the loop's PRs on the host until intake or the human notices. The hook refuses `gh variable set`, so the loop can't change them.
- A PR that shares its head commit with an open loop PR shows that loop PR's status and waits on its review. Judging it on its own reviews instead would post a failure on the shared commit at its next review event, putting a loop PR the review cleared back to failing. The loop PR's status stays on the commit after the loop PR closes or pushes a new commit, and nothing runs for the other PR then, since the workflow runs only on that PR's own events and the loop PR's later runs write to its new head. So if that status was failing, the other PR stays held until someone re-runs `loop-review-verdict` on it or pushes to it, when it passes at once. A person's PR on a commit whose PR list can't be read gets no status from that run, so on a new commit it waits until the job is re-run. Both fail closed, and neither can fail a cleared loop PR.
- A PR opened on the same commit at the same moment as a loop PR may read the list before the loop PR shows in it, and pass the shared status after the loop PR's run set it. The merge gate still reads the verdict itself, and the loop PR's next event sets the status again.
- The loop may still open a PR from an existing branch someone else pushed, which the host passes; the commits on it aren't the loop's, and the merge gate still reads the verdict.
- Repos that copied the old template keep gating every PR until they copy it again and set the variable.
- The path-filter warning reads YAML as text, so a filter written in flow style (`pull_request: {paths: [...]}`) or a matrix job's check name isn't seen.

## What would reopen it

- A repo host feature that scopes a required check to some head branches or authors, which would move the scoping from the workflow to the ruleset.
- A loop PR merged on a passing `loop-review` status from an unprefixed branch.
- A repo where the loop's PRs and other PRs share a prefix, which would need scoping by author account instead.
