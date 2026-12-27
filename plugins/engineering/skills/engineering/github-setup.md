# Setting up a GitHub repository

## Start a new repository

From `plugins/engineering`, run `./start-repo.sh /path/to/repo` in a checkout of kstack. The destination must exist and have no `.github` directory. This writes local files only. For an existing setup, use the individual templates below.

[kstack-repo-template](https://github.com/ky1ejs/kstack-repo-template) is meant to give the same files through **Use this template** on GitHub. Use it only once its `main` has `.github/workflows/ci.yml`; until then, use the installer. A repo made from it with that file skips the installer and continues with the checklist below. GitHub copies files but leaves labels and rulesets behind.

Nothing keeps kstack-repo-template in step with `templates/` here. After a change to a file `start-repo.sh` installs, run `bash checks/check-copies.sh` on a checkout of kstack-repo-template and copy each file that differs again, in a pull request there; its `dependabot.yml` always differs, since the installer drops the npm example. Its own Dependabot moves its action pins.

- The starter assumes `main`. Adjust both CI and PR events if the default branch differs.
- The starter names no target. `.github/targets.json` is the one place a repo lists them, whatever they are: an app, a service, a package, a site. Each entry has the target's name, the paths it builds from, its runner, one command that sets up, builds and tests it, and one that fails on dead code in it. The header of `.github/scripts/affected.sh` has the format. Adding a target changes the map and no workflow, and the token that pushes it needs no permission to write workflows. The same goes for a change that weakens CI, such as removing a target, adding to `ignored` or loosening a command, so that one needs the owner's yes, as a workflow change does.
- CI fails while a tracked file sits in a folder that no target, `shared` or `ignored` entry covers, so the pull request that adds the first code also adds its target. Until then, a pull request that changes only documentation or CI passes with no target run, and one that adds code fails, in the top folder and `scripts/` too. A build manifest such as `package.json` or `go.mod` needs an entry wherever it is: a documentation site under `docs/` is a target like any other. CI also fails on a `paths` or `shared` entry that matches no tracked file, such as a folder written without its `/`. List an API schema's folder under `shared`, so a change to it tests every target.
- After changing the map, run `.github/scripts/affected.sh --labeler > .github/labeler.yml`; CI fails while the labels are behind it. Create the `ci` label, and a label named after each target, using the commands below before the first PR that follows. PR events and PR labels must be on the default branch. Verify with a PR touching two targets, then remove one change and check that its label disappears.
- The PR template, release notes and weekly Actions updates are included. Add package managers as needed. Keep the installed files when following the remaining steps. Set up the review gate separately and require `ci` alongside `review-gate` and checks outside CI once they report.

## Configure GitHub

The steps that apply `github.md` to a repo, in order. Each needs an admin of the repo, signed in to `gh`. Run the commands from `plugins/engineering` in a checkout of this plugin, with `OWNER/REPO` replaced, and `DEFAULT_BRANCH` replaced with the repo's default branch. They change the repo's settings, so a person runs them, or says yes to each first.

Start with the audit. It changes nothing, and `--plan` prints the commands for what is missing, which are the ones below:

```
checks/check-github-repo.sh --repo OWNER/REPO --plan
```

To answer yes or no to each of those commands instead of copying them, an admin runs this, with a `--check` for every CI job that must pass:

```
./apply-github-settings.sh --repo OWNER/REPO --check build --check test
```

It covers the commands in steps 1, 2 and 6, the labels, and limiting an environment that holds a secret to the default branch, and lists what is left to do by hand. An environment with reviewers or a wait timer is one of those, because the command could drop them. It doesn't add files (step 4) or set up the approver app (step 3): with `--approver-app` it lists the app among the steps to do by hand, and exits 1, until the app is set up. It leaves the ruleset until the review gate is on the default branch. Do step 3 before you accept the ruleset: it requires an approval, and until the app gives one, an admin's own pull requests merge only through the admin bypass.

## 1. Repository settings

```
gh api -X PATCH repos/OWNER/REPO -F delete_branch_on_merge=true -F allow_auto_merge=true
```

```
gh api -X PUT repos/OWNER/REPO/vulnerability-alerts
```

```
gh api -X PUT repos/OWNER/REPO/automated-security-fixes
```

On a public repo, or a private one with GitHub Secret Protection:

```
gh api -X PATCH repos/OWNER/REPO -f 'security_and_analysis[secret_scanning][status]=enabled' -f 'security_and_analysis[secret_scanning_push_protection][status]=enabled'
```

On a public repo:

```
gh api -X PUT repos/OWNER/REPO/private-vulnerability-reporting
```

On a repo that publishes releases, once its release job uploads files to a draft before publishing:

```
gh api -X PUT repos/OWNER/REPO/immutable-releases
```

Then check who can push, and lower anyone who isn't an admin to triage in Settings > Collaborators and teams:

```
gh api --paginate 'repos/OWNER/REPO/collaborators?affiliation=all&per_page=100' --jq '.[] | select(.permissions.push and (.permissions.admin | not)) | .login'
```

## 2. GitHub Actions settings

Read-only token by default, and Actions can't approve pull requests:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
```

On a public repo, every outside contributor's fork waits for approval:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors
```

On a private repo, fork pull requests don't run workflows:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions/fork-pr-workflows-private-repos -F run_workflows_from_fork_pull_requests=false
```

Require SHA pins only after every workflow on the default branch is pinned (step 5), or the next run fails. This keeps `allowed_actions` at `all`; use the repo's current value if it differs:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions -F enabled=true -f allowed_actions=all -F sha_pinning_required=true
```

## 3. The approver app

The app approves admins' pull requests and Dependabot's minor and patch updates, and sets those updates to auto-merge. Skip this step only on a repo where every pull request should wait for a person's approval; the review gate works without the app.

1. Create a GitHub App, or reuse one only on repos that follow every rule in `github.md`. Give it read and write access to Contents and Pull requests and nothing else. Turn its webhook off. Generate a private key.
2. Install it on the repo.
3. Create the environment and limit it to the default branch before it holds anything:

```
gh api -X PUT repos/OWNER/REPO/environments/approver-app -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
```

```
gh api -X POST repos/OWNER/REPO/environments/approver-app/deployment-branch-policies -f name=DEFAULT_BRANCH -f type=branch
```

4. Store the app's client ID as a variable and its key as the environment's secret:

```
gh variable set APPROVER_APP_CLIENT_ID --repo OWNER/REPO --body CLIENT_ID
```

```
gh secret set APPROVER_APP_PRIVATE_KEY --repo OWNER/REPO --env approver-app < PATH_TO_KEY.pem
```

Do the same, environment first, for every other environment that will hold a secret, such as one for signing or deploys.

## 4. Workflows and files

Copy into the repo:

| From `templates/github/` | To |
|---|---|
| `workflows/pr-events.yml` | `.github/workflows/pr-events.yml` |
| `workflows/review-gate.yml` | `.github/workflows/review-gate.yml` |
| `scripts/review-gate.cjs`, `scripts/review-gate.test.cjs` | `.github/scripts/` |
| `release.yml` | `.github/release.yml`, if the repo publishes releases |
| `dependabot.yml` | `.github/dependabot.yml`, with an entry per package manager |
| `pull_request_template.md` | `.github/pull_request_template.md` |
| `labeler.yml`, `workflows/pr-labels.yml` | `.github/labeler.yml`, `.github/workflows/pr-labels.yml`, in a repo with more than one platform or service |

In `pr-events.yml`, replace `main` with `DEFAULT_BRANCH`. The templates pin each action to the commit of the release named in the comment beside it, and the repo's Dependabot moves the pins. Run the gate's tests in CI (`node --test .github/scripts/review-gate.test.cjs`), and give every workflow top-level `permissions:`. Merge this as a pull request before step 6, since the ruleset requires the `review-gate` status these workflows set.

In the same pull request, add to the repo's agent guidance, such as `AGENTS.md`, that an agent never edits the gate's files and the owner changes them (`github.md`, GitHub Actions, has the wording). From then on the owner makes every change to them.

Keep the `Source:` line at the top of every file you copy here: the plugin's `checks/check-copies.sh` uses it to show when the repo's copy has fallen behind.

For CI that tests only affected targets, copy `templates/affected-ci.yml` to `.github/workflows/ci.yml`, `templates/github/scripts/affected.sh` to `.github/scripts/affected.sh` and `templates/github/targets.json` to `.github/targets.json`, then name the repo's targets in the map; `start-repo.sh` does this for a new repo.

In `labeler.yml`, list the repo's own platforms and services in place of the examples, or, with the target map, write the file from it: `.github/scripts/affected.sh --labeler > .github/labeler.yml`. Create each label it names before the next pull request after this one merges, one command per label, with the label's name and the folder it covers:

```
gh api -X POST repos/OWNER/REPO/labels -f name=LABEL -f color=1D76DB -f 'description=Changes FOLDER/'
```

The labels the repo already has:

```
gh api --paginate 'repos/OWNER/REPO/labels?per_page=100' --jq '.[].name'
```

## 5. Pin actions

```
bash checks/check-actions-pinned.sh PATH_TO_REPO
```

When it passes, turn on the SHA-pin setting from step 2.

## 6. Rulesets

The default branch's ruleset, with a `--check` for every CI job that must pass, named as the pull request's checks list shows it:

```
checks/check-github-repo.sh --print-ruleset --check build --check test | gh api -X POST repos/OWNER/REPO/rulesets --input -
```

If the branch already has a ruleset, change that one instead, so two don't overlap. `--update-ruleset` merges the template's rules into it and keeps its branches, its other rules and the checks it already requires. Where the ruleset is stricter than the template, it keeps the ruleset's value: a higher approval count, a pull request setting the template leaves off, fewer merge methods. It sets the bypass list to admins through a pull request, which adds one where the ruleset had none, and stops requiring branches to be up to date, as `github.md` says. It prints the new ruleset, and on stderr a line for each value it changes or keeps and a warning for each required check that no workflow on the default branch seems to produce. Read both before you pipe it. Find its ID:

```
gh api repos/OWNER/REPO/rulesets --jq '.[] | select(.target == "branch") | "\(.id) \(.name)"'
```

```
checks/check-github-repo.sh --repo OWNER/REPO --update-ruleset RULESET_ID | gh api -X PUT repos/OWNER/REPO/rulesets/RULESET_ID --input -
```

### Replacing a required check

To replace one required check with another, such as an older review workflow's check with `review-gate`, keep one of them required throughout, in this order:

1. Merge the new workflow to the default branch, leaving the old one in place.
2. Open a pull request and see the new check report on it, under the name the checks list shows.
3. Make the new check required and drop the old one in one ruleset write. `--drop-check` takes the old check's name, and `--check` the new one's unless it is `review-gate`, which the template always requires:

```
checks/check-github-repo.sh --repo OWNER/REPO --update-ruleset RULESET_ID --drop-check OLD_CHECK | gh api -X PUT repos/OWNER/REPO/rulesets/RULESET_ID --input -
```

4. Delete the old workflow last, in a pull request.

Dropping the old check first leaves a window in which no check is required. Deleting its workflow while the check is still required holds every pull request, since the check never reports; the audit warns about such a check.

The tag ruleset, on a repo an organization owns:

```
gh api -X POST repos/OWNER/REPO/rulesets --input templates/github/ruleset-tags.json
```

On a repo a person owns, where GitHub refuses the first one:

```
gh api -X POST repos/OWNER/REPO/rulesets --input templates/github/ruleset-tags-personal.json
```

If the branch also has classic branch protection, read what it holds first, since the ruleset may not require all of it. Remove it once the active ruleset does:

```
gh api -X DELETE repos/OWNER/REPO/branches/DEFAULT_BRANCH/protection
```

## 7. Check

```
checks/check-github-repo.sh --repo OWNER/REPO --check build --check test
```

Add `--approver-app` if you did step 3. It exits 0 when every rule holds. A `warning:` line names a required check that no workflow on the default branch seems to produce, a guess from the workflows' text that doesn't change the exit code: see Replacing a required check above. The warning names the ruleset that requires the check. It offers `--update-ruleset` only for the ruleset the template lives in, the repo's ruleset with the lowest id, since the command merges the whole template into the ruleset it names. A check another repository ruleset requires is dropped in the repo's ruleset settings, and one an organization ruleset requires in the organization's. A check that any app may set can come from another service, such as CircleCI or Codecov: if one reports it on pull requests, keep it. A rule that still shows as unknown is one only an admin can read: run it signed in as one. Then open a small pull request as an admin and confirm the gate passes and the approver app approves it.
