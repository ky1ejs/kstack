# 0030: A repo's rule on editing CI asks for a recorded yes; only the review gate is banned outright

Date: 2026-12-18

## Context

Pillar's agent guidance said "Do not edit workflows under `.github/workflows`", and its CI workflow's header comment repeated the sentence. Three required engineering rules (0015), the dead code check, CI that tests only affected targets and the schema's breaking-change check, each need a workflow change. An agent loop run in Pillar had to ask the owner, record the yes in a decision record and edit three workflows anyway, after which the guidance and the header said something that was no longer true, and a cold review flagged it. The owner approved a reworded rule for Pillar and asked that the engineering rules say how to word it (issue 115).

## Choice

- Where a repo's agent guidance restricts changes to CI, it words the rule as an ask: an agent doesn't change a workflow without the repo owner's yes, recorded in a decision record that names the workflow and the change (`any-tech.md`, CI).
- The only files banned outright are those that decide whether a pull request may merge: on GitHub, the review gate's `review-gate.yml`, `pr-events.yml` and `.github/scripts/review-gate.cjs`, and any other workflow that sets a check standing in for a review (`github.md`, GitHub Actions, which gives example wording). Every repo with the gate carries this ban in its agent guidance, whether or not it restricts other workflows; the setup adds it in the pull request that adds the gate (`github-setup.md`, step 4).
- A workflow's header comment that mentions the rule points to the guidance file instead of repeating the sentence. The engineering templates' headers don't restate it.
- The dead code, API and CI rules say they need a workflow, so an agent adopting one in a repo that restricts CI asks for the yes when it takes on the work, not when it reaches the workflow (`SKILL.md`, Required rules).
- The ask is a default for how guidance is worded, not a fifth required rule, and it doesn't restrict workflows in a repo whose guidance doesn't. The gate ban is part of the gate's setup, not of that default.

## Reason

- **An ask, not a ban:** a ban turns false the first time a required rule needs a workflow, and the agent then has to break the guidance or leave the rule unmet. A recorded yes keeps the owner in control and leaves the guidance true afterwards.
- **The gate stays absolute:** the gate runs its default branch's copy, so a pull request can't change the check on itself, but once merged a loosened gate waves through every later pull request. The pull request that loosens it may merge without review too, because the gate passes one whose pushes were all made by admins, an agent pushing with the owner's token included. So a person makes the change, and no recorded yes covers an agent making it.
- **Point, don't copy:** two copies of a rule drift, as Pillar's header did.
- **Ask up front:** a yes found missing mid-run stalls the work on the person; asked at intake, it comes with the rest of what the work needs from them.

## Trade-offs

- A repo that does want agents kept out of CI entirely can no longer meet the required rules through an agent; the owner makes those workflow changes, or departs from the rule in writing (0015).
- The example wording names GitHub's files; another host's gate files need naming in that repo's guidance.
- Once the guidance carries the ban, an agent can't set up or refresh the gate's files. It copies and edits them only during the repo's setup (`github-setup.md`, step 4), before the ban is in place; after that the owner makes every change, including refreshing a copy `check-copies.sh` shows has fallen behind the template.

## What would reopen it

A required rule that can be met without a workflow change, or a repo host that enforces which files an agent may change, making the guidance's wording moot.
