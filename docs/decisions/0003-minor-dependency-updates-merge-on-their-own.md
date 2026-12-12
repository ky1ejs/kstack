# 0003: Minor and patch dependency updates merge on their own; majors and actions wait for a person

Date: 2026-12-12

## Context

Repos following these rules handled Dependabot's pull requests in different ways. Cut and kylejs-site auto-approved and auto-merged minor and patch updates, Cut with a GitHub App and kylejs-site with GitHub Actions' own token, and both were changed to stop doing that for GitHub Actions updates. kstack had Dependabot with no auto-approval, homelab and pr-bar had no Dependabot config on their default branches, and orca had none at all. Under the review gate (0001), Dependabot isn't an admin, so without a rule of its own every update waits for an admin's approval.

## Choice

The review gate passes a Dependabot pull request when Dependabot opened it and made every push to its branch, no dependency in it is a major, and it isn't a GitHub Actions update. The approver app then approves it and sets it to auto-merge, so it merges once CI passes. Majors, GitHub Actions updates and anything else that changes `.github/`, updates with no update type, and any branch someone else pushed to wait for an admin's approval. An admin holds back one update by requesting changes on it.

## Reason

- Weekly updates that each wait for a person pile up, and a pile of them gets merged unread or not at all.
- The seven-day cooldown keeps a release that is pulled or found to be compromised in its first days from reaching a pull request, and CI must pass before the merge.
- A major is where breaking changes and new features land, so a person reads its release notes and adopts what it makes possible.
- An action's code runs in the repo's workflows with their tokens and secrets. A compromised release of one reaches them the moment it merges, which costs more than a broken library release.
- The gate already decides who may merge without a second person, so the Dependabot rule sits in one place with the admin rule, and the approver app needs no new permissions.

## Trade-offs

- A minor that breaks behavior CI doesn't cover reaches the default branch unread.
- Nobody reads a minor's release notes, so a new feature in one goes unused until someone looks.

## What would reopen it

A minor or patch update that breaks a repo with CI green, which would argue for review of that dependency, or of all updates in that repo.
