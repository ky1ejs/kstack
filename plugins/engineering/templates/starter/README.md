# kstack repository template

A step is done when its check passes.

| Step | Do | Check |
|---|---|---|
| 1 | Choose **Use this template > Create a new repository**, with the default branch only. | `.github/scripts/kstack-check.sh` exits 0 in a clone. |
| 2 | As an admin, in a checkout of [kstack](https://github.com/ky1ejs/kstack), run `plugins/engineering/apply-github-settings.sh --repo OWNER/REPO --check ci --approver-app`. | The same command exits 0. |
| 3 | In the pull request that adds the first code, add its target to `.github/targets.json` (the header of `.github/scripts/affected.sh` has the format), run `.github/scripts/affected.sh --labeler > .github/labeler.yml`, and replace this README. | The pull request's `ci` check passes. |
| 4 | After it merges, run step 2 again to create the target's label. Do the same for each new target. | The same command exits 0. |
