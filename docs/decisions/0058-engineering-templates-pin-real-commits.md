# 0058: The engineering plugin's workflow templates pin real commits, and kstack's Dependabot moves them

Date: 2026-12-26

## Context

The workflow templates handed out a `<commit sha>` placeholder beside a release tag, and the setup guide had each repo fill in the SHA when it copied the file. `start-repo.sh` (pull request #233) installs working CI with no hand edits, so the files it installs carried real SHAs while the other templates kept placeholders. Nothing moved those real SHAs: kstack's Dependabot read only `.github/workflows`, and `check-copies.sh` reads pins as equal on purpose. The plugin handled pins two ways, and the real ones aged.

## Choice

- Every `uses:` line in `plugins/engineering/templates/` pins the commit of a release and names that release in full in its comment (`@<40 hex> # v1.2.3`). The pins took a recent release, out for more than a week, in the major each template already named.
- kstack's `.github/dependabot.yml` lists each folder of templates that pins an action under its `github-actions` entry. Outside `/`, Dependabot reads every YAML file in a folder it is given, so the templates get the same weekly, grouped bumps as kstack's own workflows, after the same seven-day wait.
- `plugins/engineering/tests/run.sh` fails on a placeholder or a pin with no full release in its comment, and on a folder of pinned templates missing from that list.

## Reason

- An update kstack already runs keeps the pins current; nothing new has to be built or remembered.
- A placeholder everywhere would need `start-repo.sh` to resolve tags to SHAs when it runs, which needs the network, and it would pin releases with no wait. Leaving the starter with placeholders would hand out CI that fails until someone edits it.
- A copied template that already works is one less step in the setup guide, and the repo's own Dependabot moves its pins from there.

## Trade-offs

- A Dependabot bump in a template changes the plugin, so its pull request fails the version check until someone bumps the plugin's version. That holds whether the PR touches only templates or also kstack's own workflows: the one `actions` group may put both in a single PR. Actions updates wait for a person anyway.
- Dependabot proposes majors in the templates too. Each waits for a person, who reads its notes before taking it.

## What would reopen it

Dependabot no longer reading every YAML file in a folder outside `/`, or the version bumps on updates that touch a template costing enough that the templates should move with the plugin's release instead.
