# kstack repository template

A step is done when its check passes.

| Step | Do | Check |
|---|---|---|
| 1 | Choose **Use this template > Create a new repository**, with the default branch only. | `.github/scripts/kstack-check.sh` exits 0 in a clone. |
| 2 | Set up the [approver app](https://github.com/ky1ejs/kstack/blob/main/plugins/engineering/skills/engineering/github-setup.md#3-the-approver-app), which approves your own pull requests. | In a checkout of [kstack](https://github.com/ky1ejs/kstack), `plugins/engineering/checks/check-github-repo.sh --repo OWNER/REPO --approver-app` prints `ok: the approver app can approve admins' pull requests`. |
| 3 | As an admin, run `plugins/engineering/apply-github-settings.sh --repo OWNER/REPO --check ci --approver-app` there, and answer `y` to each command. | The same command exits 0. |
| 4 | In the pull request that adds the first code, add its target to `.github/targets.json` (the header of `.github/scripts/affected.sh` has the format), run `.github/scripts/affected.sh --labeler > .github/labeler.yml`, add its package manager to `.github/dependabot.yml` with the same `cooldown` as the entry there, and replace this README. | The pull request's `ci` check passes. |
| 5 | After it merges, run step 3 again to create the target's label. Do the same for each new target. | The same command exits 0. |
