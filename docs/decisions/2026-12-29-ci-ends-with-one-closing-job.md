# A pull request's CI ends with one closing job, and CI checks that it waits for every other

Date: 2026-12-29

## Context

`templates/affected-ci.yml` already began with `changes` and ended with `ci`, which the starter's ruleset requires. Two things were missing:

- **Nothing checked `ci`'s `needs:`.** [0057](0057-engineering-ci-targets-in-one-map.md) named the miss: a job left out fails without failing `ci`. The map removed it for targets, but a repo that takes `ci.yml` over to add a job can still leave that job out.
- **The rules had each check outside the workflow required by name.** Pillar reached seven required checks in three workflows that way, with three more jobs that weren't required. Its owner asked for one closing status: "Instead of always changing the rules, all CI workflows should begin with diff check and then end with a single complete status, so we aggregate all."

## Choice

- **Every job a pull request runs goes in `ci.yml` and in `ci`'s `needs:`.** The ruleset requires `ci` and `review-gate`. Only a check that can't join, because it runs the default branch's copy or needs other triggers, is required beside them.
- **`kstack-check.sh` fails unless `ci` runs with `if: always()` and needs every other job.** The `changes` job runs it, so `ci` fails with it. What it can't read as a job fails too.
- **`ci` accepts any skip.** Pillar's closing job works out why each job was skipped. Here `ci` needs every job directly, so when a job is skipped because an earlier one failed, `ci` sees that failure itself.

## Reason

- A name in a ruleset is changed by hand, by an admin, outside review. A name in `needs:` is changed in the pull request that adds the job, and a script can check it.

## Trade-offs

- A job whose own `if:` is wrong is skipped, and `ci` passes. Pillar's version catches that, at the cost of a second copy of each job's condition.
- The check reads YAML with awk, so it takes only block style with one job key a line. Another style fails and has to be rewritten.
- It covers `ci.yml` only. A pull request job in another workflow isn't reported.
- A repo that already took `ci.yml` over and renamed `ci` fails the check once it takes the new `kstack-check.sh`.

## What would reopen it

- A pull request that merged with a job wrongly skipped, which would argue for checking the reason for each skip.
