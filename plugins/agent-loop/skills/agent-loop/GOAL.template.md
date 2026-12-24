# GOAL.template.md

The parent agent's checklist of what a run needs. The human doesn't fill this in. At intake (LOOP.md step 1) the parent works out each field, asks the human only for the gaps, and writes the result:

- **Goal** fields go on the tracker's goal item.
- **Repo** fields go in `.loop/settings.md` in the repo, shared by every goal there.
- **Run** fields, plus the repo settings and the goal item's ID, go in `<run-dir>/GOAL.md`, which the harness scripts read.

Each field says where its answer normally comes from:

- **given:** from what the human handed over. Ask if it isn't there.
- **infer:** work it out from the repo, the tracker or what was given. Ask only if you can't.
- **confirm:** infer it, then show it to the human in the intake batch before any work starts. These are the fields where a wrong guess is costly.
- **default:** use the default unless told otherwise. Don't ask.

On later goals in the same repo, repo fields come from `.loop/settings.md` and aren't asked again, unless the goal changes one.

When you write `GOAL.md` or `.loop/settings.md`, follow each value with its source in square brackets: given, settings, inferred (with the evidence), default, or answered. For example: `- merge-method: squash [inferred: last 20 merges]`. When a later goal takes a repo field from `.loop/settings.md`, write its source as `settings` followed by the source the settings file gives, such as `[settings: default]`, so a default stays marked as one. Use `[settings]` alone only where the settings file gives no source.

## Goal (on the goal item)

- Goal item: create one under the tracker project, or use the item the human gave. **infer**
- Statement: what this is for and why it matters, in one or two sentences. **given**
- Done when: checks that prove the whole goal is met beyond each task merging, each with the command, file or state that verifies it. **confirm**, unless the human gave them word for word
- Context: key files, docs, decisions already made, prior attempts. **infer** from what was given and the repo
- Constraints: what must not change, approaches ruled out. **given**, plus the repo's agent guidance
- Out of scope: what this goal won't touch. **confirm**

## Repo (in `.loop/settings.md`)

- Repo and main branch. **infer** from git
- Build and test commands. **infer** from CI config, build files and agent guidance. **confirm** on the first goal
- Agent guidance file. **infer**
- Merge method: squash, rebase or merge. **infer** from repo settings and recent merges
- Require up to date: no, or yes. **default** no: the merge gate takes a PR that is behind main when it merges without conflicts and its CI passed, so ready PRs merge one after another without a rebase each, and main's CI is checked after every merge. `yes` only if the human asks for it; at scale, a merge queue is the better answer. If the ruleset on main requires up-to-date branches (`strict_required_status_checks_policy`, or classic protection's `required_status_checks.strict`) and the human hasn't asked for `yes`, intake raises it as a gap.
- Merging deploys: no, or yes. **confirm**, inferred from CI and deploy config. A merge that deploys asks the human first unless this says the loop may merge anyway.
- Workflow token: whether the token that pushes may write workflows (a classic token's `workflow` scope, a fine-grained token's "Workflows: Read and write", or an App's `workflows` permission). **infer** where `gh api -i user` shows scopes, otherwise **missing** until the first workflow push; needed only when the goal changes CI
- Secrets and admin token: whether the token the loop runs with can write secrets or the repo's administration settings (a classic token's `repo` scope can set secrets, and a repo admin's classic token can change settings and rulesets). It should have "Secrets" at most Read, "Dependabot secrets" and "Codespaces secrets" no access, "Environments" at most Read (environment secrets are written through it) and "Administration" no access or Read, on a fine-grained token or a GitHub App, since the token is the guard for both. **infer** where `gh api -i user` shows scopes, otherwise **confirm** with the human
- Deploy commands the hard-stop hook blocks. **confirm**, inferred from CI and deploy scripts. Each becomes a `- deny:` line (see Harness settings).
- Reverts allowed when main breaks. **default:** no, ask
- Worktree folder and prefix. **default:** beside the main checkout, prefix `loop-`
- Status commands for the STATUS block: list this goal's tasks, its PRs with check state, and main's latest CI. **infer**
- PR media: where screenshots, videos and GIFs of visible changes go so they show in the PR, kept outside git with an expiry (LOOP.md step 6, item 3). **infer** from the repo's CI and how its PRs carry images, then **confirm** on the first goal. One of:
  - `bucket`: CI renders captures and uploads them to object storage (for example Cloudflare R2 or S3) under `<repo>/pr-<number>/<commit>/`, with a lifecycle rule that deletes them after about 90 days, and writes the links into the PR. Name the bucket and its public base URL. CI's upload credential is short-lived (for example OIDC) or write-only, scoped to the evidence path, and withheld from fork builds. Optional: when a PR merges, a CI job copies its final commit's captures to `<repo>/merged/pr-<number>/` with a longer expiry or none, and repoints the PR's links there.
  - `artifacts`: CI uploads captures as a build artifact with a retention period, linked from the PR. **default** where CI already uploads captures as an artifact and there's no bucket.
  - `branch`: a branch that is never merged, only if the human chooses it knowing it grows and needs pruning. Written through the repo host's API; the hook lets the loop push to it only plainly, never force-push or delete (it refuses `gh api` file writes that name no branch or name main, and every `gh api` ref change, merge or rename; an MCP server's file and branch tools rest on the host's rules). Shown in the PR description by its full URL.
  - `none yet`: the CI doesn't upload captures, the default otherwise. Setting it up is a human prerequisite: raise it in the intake batch, with the bucket or artifact setup it needs. Until then authors list captures under Not verified.
- Ask first: steps that need the human's yes beyond LOOP.md's defaults, e.g. adding a dependency, changing a public API, schema changes. **confirm** on the first goal

### Tracker

- Tool, workspace and project. **given**, or **confirm** if the repo's guidance names one
- Tracker guide: `trackers/<tool>.md` beside LOOP.md, if one matches the tool. **infer** from the tool. Read it before the fields below: it says what each one normally is in that tool. **default:** none, and LOOP.md's fallbacks
- Board, for GitHub Issues: a GitHub Projects board's owner and number, read with `trackers/github-projects.md`. **default:** none. **confirm** when the goal will run many tasks at once, and offer to create one
- Label for each goal's items. **default:** the goal's slug
- Dependency relation type. **infer** from the tool, e.g. blocked by and blocks
- Status mapping onto ready, blocked, in progress, in review, done, and cancelled by a decision. **infer** from the tool's statuses, then **confirm** on the first goal
- Where loop state goes: custom field names, or the description line. **infer**: custom fields if the project has them
- Who decides: the person decisions are assigned to (DECISIONS.md). **default:** the human who started the run, as their user in the tool
- Assign tasks to, while an author works them: the agent's user in the tool, such as a bot, app or integration user. **infer** from the tool's members. **default:** if there is none, the `loop-owned` label, with the assignee left alone

### Models

- `orchestrator` for the planning stage: intake, the up-front decisions, the task breakdown and replans (LOOP.md, "Planning and run stages").
- `strong` for large tasks, implementation retries, escalations, fixes to main, advisers and all independent reviews including delta checks.
- `fast` for small tasks.
- `run_parent`: the tier the run stage's parent uses for the rounds, `strong` or `orchestrator`; intake refuses any other value, such as `fast` or a model ID. **default:** strong

Use the provider defaults in `cold-review`. Repo settings may override individual tiers under this heading, for example `- fast: <model>` or `- run_parent: orchestrator`. Record the three resolved models in the run, and `run_parent` with the model it resolves to, such as `- run_parent: strong (<model>) [default]`. A `GOAL.md` with no `run_parent` line is an older goal: its parent runs both stages on the orchestrator. Never assign the orchestrator family to an author, adviser or reviewer; only a planning agent, which is the planning stage, runs on it as a subagent.

### Limits

- Parallel tasks. **default:** 3
- Failure limit per task. **default:** 3
- Full cold reviews per task before asking (delta checks don't count). From this round, only must-fix findings block and the rest go to follow-up tasks. **default:** 3

### Follow-ups

Where a non-blocking review finding goes when the author doesn't fix it in its PR (LOOP.md step 8, "Where a handed-on finding goes"), and where a flaky test goes when a re-run clears it (step 6). Write each as `- <key>: <value>` with its source.

- `sweep`: `yes` or `no`. With `yes`, the goal has one sweep task. Small non-blocking findings that no **Done when** check depends on are added to it, each as one entry, instead of each becoming a task, and the loop works it once near the end, as one PR per area. With `no`, those findings become follow-up tasks, and what the two settings below send to the sweep is left for the human instead. **default:** yes
- `follow-up-depth`: how deep a chain of follow-ups may go. Tasks from decomposition are depth 0, and a follow-up is one deeper than the task it came from. A finding on a task at this depth doesn't become a new task: it goes to the sweep task, or, with `sweep: no`, is left for the human. `0` makes no follow-up tasks, except for a finding a **Done when** check depends on, which always becomes one. **default:** 1
- `follow-ups`: `count` or `list`. With `count`, follow-up tasks and the sweep are worked, and the goal isn't done until they are merged. With `list`, a finding no **Done when** check depends on never becomes a task: it goes to the sweep task, or, with `sweep: no`, is left for the human, and the loop doesn't work the sweep. At the done stop the stop comment lists every entry for the human. **default:** count. `list` only when the human gives it.

### Reaching the human

- How to notify when the loop needs them or stops. **default:** the tracker's own notification on items assigned to them
- How often to check for answers while any decision is open (LOOP.md, "Checking for answers"). **default:** every 5 minutes
- How often, and for how long, to keep checking once the run waits only on the human, before it stops with status waiting. An interval of an hour or more stops the run as soon as it waits only on the human. **default:** every 10 minutes, for 1 hour

A cadence written with the source `default` or `settings: default` follows the plugin's current default when the loop reads it, not the number stored (LOOP.md, "Checking for answers"). To keep a number when the default changes, the human gives it. While other work runs and the checks keep finding nothing, the decision check backs off from its interval after an hour (LOOP.md, "Checking for answers"); a decision check written as `every N minutes, no backoff` keeps its interval for the whole run.

## Run (in `GOAL.md` only)

- Goal item ID. **infer**, set at intake
- Overrides of any repo field for this goal only. **given**
- Paths this goal owns: the folders and files its tasks change, one `- owns: <path or glob>` line each, such as `- owns: ios/** [inferred: decomposition]`. Intake warns when another active run on the repo claims the same paths (LOOP.md, "Starting a run": Several loops on one repo). They mark where loops are likely to conflict, and lock nothing. **infer** from the decomposition, then **confirm** when another loop runs on the repo. **default:** none, which claims nothing
- Extra ask-first steps for this goal. **given**
- Turn or time limit. **default:** 200 turns
- Parent context limit: past it, the run stage's parent finishes the round and stops with status restart, so a fresh session carries the run on (LOOP.md, "Keeping your context small"). **default:** 250k tokens

## Harness settings (in `GOAL.md`)

The harness scripts read these lines, so write them exactly in this form: a list item, the key, a colon, the value, then the source in square brackets. Put patterns in backticks. Leave out a line whose value is the default, in `GOAL.md` and in `.loop/settings.md`: the harness uses its own default when the line is missing, so a later default reaches the next goal, where a written one stays (LOOP.md: Keeping settings current).

- `- main-branch: main`. **infer** from git
- `- branch-prefix: loop/` and `- worktree-prefix: loop-`. **default**, or the repo's prefix. Where the repo sets the variable `LOOP_BRANCH_PREFIX` for `loop-review.yml`, it must hold this branch prefix exactly, or the check passes the loop's PRs unreviewed
- `- media-branch: <name>`, only when PR media is `branch`: the branch the hook lets the loop create and push to plainly. The hook falls back to `loop-media` when the line is missing. Where the repo sets `LOOP_BRANCH_PREFIX` and names another media branch here, the repo variable `LOOP_MEDIA_BRANCH` must hold it, or `loop-review.yml` passes a PR from it unreviewed
- `- deny: <extended regex>`, one line per deploy command and per ask-first step a command pattern can express, e.g. ``- deny: `npm run deploy` [inferred: package.json]``. **confirm**
- `- merging-deploys: no` or `yes`. Anything but `no` counts as yes. **confirm**
- `- may-merge-deploys: yes` only if the human said the loop may merge when merging deploys. **given**
- `- require-ci: yes`. Set `no` only for a repo with no CI. **default**
- `- require-up-to-date: no`, or `yes` only when the human wants every branch rebased on current main before it merges (Repo: Require up to date). Anything but `yes` counts as no. **default**
- `- ignore-main-check: <check name>`, one line per check or commit status that shows on main's latest commit but says nothing about main's code, for a case the merge gate's own rule misses (LOOP.md: Watching main). Runs that `workflow_run`, `pull_request_target` and other non-push events start are already left out. **given**, or **confirm** when a check holds main red for no reason in main's code
- `- gate-main-check: <check name>`, one line per check on main that should hold merges when it fails although main's rules don't require it on pull requests and it doesn't run on them, such as a deploy the team wants fixed before anything else merges. Other such checks are report-only (LOOP.md: Watching main). **given**
- `- reviewer-login: <login>` when the cold reviewer posts as its own account on the repo host. Only that account's reviews then count. **given**
- `- gate-workflow: .github/workflows/<file>`, one line per workflow that approves, gates or reports on the loop's PRs besides those always protected: `loop-review.yml`, and the `engineering` plugin's review gate (`review-gate.yml`, `pr-events.yml` and `.github/scripts/review-gate.cjs`). The hook refuses any write to these, and the merge gate refuses a PR that changes one. **infer** from the workflows that post statuses, approve or merge, then **confirm**
