# AGENTS.md

- Engineering rules: before any engineering work in this repo, or a pull request review, read the `engineering` skill's index and the areas your task touches; the index says when each area applies. If that skill isn't installed, read https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/skills/engineering/SKILL.md and the area files beside it.
- Before you push, run `.github/scripts/kstack-check.sh`. CI runs it too.
- Pull requests: fill in every section of `.github/pull_request_template.md`. GitHub doesn't add it to a pull request opened through the API.
- Decisions: one file each in `docs/decisions/`.
- Never edit the review gate: `.github/workflows/review-gate.yml`, `.github/workflows/pr-events.yml` and `.github/scripts/review-gate.cjs`. The owner does.
- Before you change another workflow, `.github/kstack.json` or a file it lists under `managed`, or weaken `.github/targets.json`, get the owner's yes, recorded in a decision record that names the file and the change.
