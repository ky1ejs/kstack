# 0013: The agent loop protects the engineering plugin's review gate by default

Date: 2026-12-13

## Context

The hook and the merge gate refuse any change to `loop-review.yml` and to each workflow a `- gate-workflow:` line in `GOAL.md` names. The engineering plugin's review gate (`review-gate.yml`, run by `workflow_run` from `pr-events.yml`, with its logic in `.github/scripts/review-gate.cjs`) replaces `loop-review.yml` in repos that use it, such as Pillar. Pillar's settings named none of those files, and the script isn't a workflow at all, so a loop PR could change how approvals are given and then merge on the approval it gave itself.

## Choice

- `review-gate.yml`, `pr-events.yml` (`.yaml` too) and `.github/scripts/review-gate.cjs` (or `.js`) are gate files whether or not `GOAL.md` names them. The hook refuses writes to them and pushes that change them, and the merge gate refuses a PR that changes one.
- The script's tests (`review-gate.test.cjs`) and other files in `.github/scripts` stay writable.

## Reason

- These names are the engineering plugin's own, from its templates, so protecting them by default costs nothing in repos that don't use them.
- A gate that depends on a settings line being written at intake fails open when the line is missed or goes stale.

## Trade-offs

- A repo with an unrelated workflow called `review-gate.yml` or `pr-events.yml` can't have the loop change it. The human changes it, as with any gate file.
- A review gate copied under another name still needs a `- gate-workflow:` line.

## What would reopen it

The engineering plugin renaming its review gate files, or a way for the harness to find gate workflows from main's ruleset instead of by name.
