# NNNN: Runs a host-managed setup starts don't count toward main's CI

Date: 2026-12-18

## Context

Since issue 49, a GitHub Actions run counts toward main's CI only when a push, a schedule, `workflow_dispatch` or `repository_dispatch` started it. Runs with the event `dynamic` fell outside that list without anyone choosing it. GitHub uses `dynamic` for setups it manages for the repo rather than the repo's own workflow files: code scanning's default setup (CodeQL), "pages build and deployment", and Dependabot's update jobs. Issue 63 asked whether leaving them out is right.

## Choice

- Runs with the event `dynamic` don't count toward main's CI, in the merge gate or in `loop-status.sh`. LOOP.md ("Watching main") and `lib.sh` (`al_main_check_runs`) say so.
- The plugin README's merge-gate rule points at LOOP.md's definition of a red main instead of restating which checks count.

## Reason

- Main's CI is meant to say whether main's code is broken. A failed CodeQL default-setup scan, a Pages build or a Dependabot job is a finding or a hosting problem the repo's settings own, not a broken build, and no fix PR the loop writes turns it green in the way a code fix turns a test green.
- Counting them would let a host-side failure hold every merge, the same failure mode decision 0010 removed for post-merge jobs, and here the repo's own workflows can't name the check to make it report-only.
- A team that wants such a check to hold merges can make it a required check in main's rules. It then holds each PR through that PR's own checks, which the gate reads without this filter.

## Trade-offs

- A failing CodeQL or Pages run on main is no longer seen by the loop at all: it isn't printed as report-only either. The host's own alerts and the repo's security tab remain where it shows.
- A workflow that GitHub one day starts with `dynamic` for a repo-owned file would be left out too, until this filter changes.

## What would reopen it

A run with the event `dynamic` whose failure meant main's code was broken and the loop merged past it, or GitHub using `dynamic` for runs of the repo's own workflow files.
