# 0034: The agent loop re-runs a flaky check once, and never pushes an empty commit to start CI

Date: 2026-12-18

## Context

During a long agent-loop run a test failed on a PR for a reason outside the change: a flaky test. The loop's token couldn't re-run the failed job, which needs Actions write, so the loop pushed an empty commit to start CI again (issue 93). That spends a full CI run, adds a commit to the PR's history, and on a PR under review can make the review stale. LOOP.md said nothing about a flaky check, and the engineering plugin's `dependency-updates.md` said such a check "is rerun once" without saying how or with what permission.

## Choice

- The author that takes up failing CI reads the failed job's log. When the cause is outside the change, it re-runs the failed jobs of that workflow run once, with `gh api -X POST repos/<owner>/<repo>/actions/runs/<run_id>/rerun-failed-jobs`, names the job, run and head commit in a task comment, and reports back without waiting: the parent waits on CI as usual.
- One re-run per check per head commit. A second failure of the same check on that commit is a failure like any other, fixed at its cause. A failure that a re-run cleared doesn't count toward escalation.
- Intake asks for the permission to re-run jobs (a fine-grained token's "Actions: Read and write", or a GitHub App's `actions: write`) only when the goal will need re-runs, because the repo's recent PRs or main show checks failing for reasons outside a change, and says it is only for re-running failed jobs.
- Without that permission, nobody pushes an empty commit or closes and reopens the PR to start CI. The author blocks the task, and the parent raises a decision that names the job and asks the human to re-run it or grant the permission.
- The hard stops refuse every Actions write but that re-run (`rerun-failed-jobs`, or `gh run rerun <run_id> --failed`): dispatching, enabling or disabling a workflow, and cancelling, deleting or fully re-running a run, through `gh` or `gh api`.
- The hard stops refuse what they can see as text: `git commit --allow-empty` on a loop branch, or where the command changes folder so the branch can't be told, and a push to a loop branch whose new commits (those on no remote branch yet, merges aside) include one whose tree is its parent's.

## Reason

- **A re-run costs one job; an empty commit costs every job and a commit.** `rerun-failed-jobs` runs only the failed jobs on the same commit, so the head, its review and its history stay as they were.
- **Once, then it's real.** A check that fails twice on the same commit is more likely a real or a recurring problem than bad luck, and re-running it again only hides it.
- **The narrowest permission that does it.** Actions write is broader than re-runs (it can also cancel runs and dispatch workflows), so it is asked for only where the goal will use it, with its one use named, the hard stops refuse its other uses, and a decision covers the rest.
- **The push check reads the commits, not the command.** An empty commit made in an earlier command, or by a script, still shows in what the push adds; the commit check gives the earlier, clearer refusal where the text shows it.

## Trade-offs

- Actions write, where granted, lets the token do more than re-run jobs. The hard stops refuse the other writes they can read as text; the host doesn't, so a call the hook can't read, or one made outside a hooked agent, rests on the skill. A re-run of a failed run on main, such as a deploy, also gets past the hook, since the command doesn't show the run's branch.
- An empty commit already on the remote, or one pushed by a route the hook doesn't read, gets past the hook. The cost is a wasted CI run, not a merge the gate wouldn't allow.
- The author, not the parent, judges whether a failure is outside the change, from the job's log, so a wrong call costs one re-run before the second failure sends it to a fix.

## What would reopen it

- A repo host that re-runs failed jobs with a narrower permission.
- Flaky checks common enough that a decision per re-run, on tokens without the permission, holds runs up more than the permission's breadth is worth.
