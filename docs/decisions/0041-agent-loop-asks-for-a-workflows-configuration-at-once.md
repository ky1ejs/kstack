# 0041: The agent loop asks for a main workflow's missing secrets and variables at once

Date: 2026-12-18

## Context

During a long agent-loop run, a release job on main that uploads a build to an app store found its missing configuration one re-run at a time: a base URL variable, then an issuer ID secret, then an API key that needed a higher role. Each gap took a human answer, a re-run and another wait, and main stayed red for hours with reviewed PRs idle behind it. A job stops at its first error, so asking about the error the job shows can only ever surface one gap.

## Choice

- `harness/config-preflight.sh` reads the workflows that run outside a pull request (a push to the default branch or a tag, `workflow_run`, a schedule, a release, deployment or repository dispatch, and a manual dispatch that looks like a deploy), lists every `secrets.<NAME>` and `vars.<NAME>` they reference in a `${{ }}` expression or an `if:` with each job's `environment:`, and compares them by name with the repository's, the organization's shared with it and that environment's. A job's own `if:` counts against the repository's and organization's names alone, since GitHub reads it before the job takes its environment. A workflow in the repo that a job calls is read through that job: its variables always count, and its secrets when the job passes `secrets: inherit`. Without that, a called job that names an environment still reads that environment's own secrets and no repository or organization ones, so each secret it reads that the caller doesn't pass by name must be set in that environment. An expression may run over several lines. It prints the missing names grouped by where each must be set, and what it can't check by name (an environment picked at run time, a secret read by a computed name, a remote reusable workflow given every secret) as questions. Exit 0: nothing missing; 1: some missing; 2: it couldn't read what it needs. A file named with `--workflow` is checked whatever its trigger, since the caller knows it runs.
- The loop runs it at intake, on each PR that adds or changes such a workflow, and when a job on main fails on configuration only the human can set, and puts every gap, plus the questions no name can answer (a key's role, a store account's permissions), in one decision. When the preflight can't read the names on a PR, that decision asks for the permission instead, since no author can fix it.
- It reads `on:` and the jobs as text with `awk`, with no YAML parser, and reads only the name lists it needs.
- Reading values and setting secrets or variables stay the human's.

## Reason

- **One decision for every gap** turns a chain of fail, ask, re-run into one round with the human.
- **A script** gives the parent and the authors the same answer, and the harness's tests pin it.
- **Text parsing** keeps the harness's dependencies at bash, `git`, `gh` and `jq`, as the rest of it is.

## Trade-offs

- Unusual YAML (anchors, flow mappings under `on:`, multi-document files) can be misread; a misread trigger can skip a workflow or check one that never runs on main.
- A name that exists can still be wrong: an empty value, the wrong key or too low a role. Those stay questions in the decision.
- Organization secrets that the token can't list show as missing, with a note.

## What would reopen it

The repo host offering a check of a workflow's configuration before a run, or a YAML parser becoming a harness dependency for another reason.
