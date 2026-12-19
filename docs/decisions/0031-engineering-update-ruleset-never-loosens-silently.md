# 0031: `--update-ruleset` keeps stricter pull request settings and names every change

Date: 2026-12-18

## Context

`check-github-repo.sh --update-ruleset` merges the default branch ruleset template into a repo's ruleset. The template's pull request settings overwrote the ruleset's, so a ruleset requiring two approvals came out requiring one, and the script said nothing about it, nor about turning off up-to-date branches or adding a bypass list where there was none. It also kept every required check, so a retired check stayed required after its workflow was deleted and held every pull request. One repo switching its review check dropped the old check before requiring the new one, which left no review check required for a while (issue 91).

## Choice

- A pull request setting stricter than the template's stays: a higher `required_approving_review_count`, a switch the template has off that the ruleset has on (such as `require_code_owner_review`), and a narrower `allowed_merge_methods`. The script prints a `keep:` line for each.
- Two values are not kept even when the ruleset's is stricter, because a rule in `github.md` sets them: `strict_required_status_checks_policy` goes to false (don't require up-to-date branches), and the bypass list becomes admins through a pull request, also where the ruleset had none (decision 0002). Each change prints a `change:` line, and these two say why.
- Every other value it sets, rule it adds and check it adds or drops prints a line on stderr; the ruleset JSON alone goes to stdout, so the pipe into `gh api` is unchanged.
- `--drop-check <name>` removes a required check in the same write that adds the template's checks, so one review check replaces another with no window. It refuses to drop `review-gate` or a check passed with `--check`.
- The audit and `--update-ruleset` warn about a required check that no workflow on the default branch seems to produce: no job has that id or name, and no workflow that can write statuses or check runs names it. Checks pinned to another app are left out. It is a guess from the workflows' text, so it is a warning and changes no exit code.
- `github-setup.md` gives the order for replacing a required check: add the new workflow, see it report, swap the checks in one write, delete the old workflow last.

## Reason

A person piping the output into a PUT reads the JSON, if anything, and a lowered approval count is easy to miss there. Keeping the stricter value can't open a gap; the two exceptions follow written rules, and saying so lets the person stop if they disagree.

## Trade-offs

- The workflow guess misses checks set by scripts the workflow calls without naming the check, and job names built from expressions it matches by their fixed start only. A false warning costs a read; a missed one is no worse than before.
- A required check that any app may set (no `integration_id`) can come from another service, such as CircleCI, Codecov or Vercel, which the workflows don't show. The script still warns about such a check, since it can't tell a service's check from a retired workflow's, but the warning says "unless another app or service sets it" rather than that every pull request waits, so the `--drop-check` command it offers isn't run on a check that reports. A check pinned to GitHub Actions can only come from a workflow, so its warning says plainly that every pull request waits.
- A ruleset with no bypass list gains one. Someone who wants none edits the JSON before the PUT, guided by the `change:` line.

## What would reopen it

A stricter setting the template should override on purpose, or warnings that are wrong often enough that people stop reading them.
