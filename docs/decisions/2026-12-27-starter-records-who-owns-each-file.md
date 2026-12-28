# A repo made from the starter records who owns each file, and CI holds it to that

Date: 2026-12-27

## Context

A repo made from the starter gets kstack's files once. To update them later, a person or a tool has to know which files are kstack's, which version they came from and whether the repo has edited them. [0016](0016-engineering-copies-name-their-source.md) names each copy's source, but an edited copy and an old one look the same: both differ from `main`.

The setup itself was mostly prose, and three of its steps could not pass: no step created the release labels, GitHub refused the tag ruleset on a repo a person owns, and the default branch's ruleset requires `review-gate`, whose workflow the starter left out.

## Choice

- **kstack owns whole files.** `.github/kstack.json` lists them under `managed`, each with its source and a hash, beside the plugin version they came from. The starter's other files are listed under `owned`. An update replaces the first and leaves the second alone.
- **`kstack-check.sh` fails CI on an edited managed file.** To keep an edit, the owner moves the file's path to `owned`, and updates stop for that file.
- **What a repo sets lives in owned files or on GitHub,** such as `.github/targets.json` and the repository variable `MERGE_METHOD`, so a normal repo never edits a managed one. The workflows name `main`; `check-github-repo.sh` reports a repo whose default branch is another.
- **The hash leaves out action pins and line endings,** because the repo's own Dependabot moves the pins.
- **`templates/starter.json` is the one list of the starter's files.** `start-repo.sh` installs from it, and `scripts/template-repo.sh` holds kstack-repo-template to the same output.
- **The starter includes the review gate, without its tests.** The hash shows the copy is the one kstack's CI tested.
- **Each setup step names a command that passes once it is done.** The steps are in `templates/starter/README.md`, and `kstack-check.sh` or `check-github-repo.sh` checks each one.
- **This is the step before a pinned `kstack` tool.** The repo owner wants the scripts in a package that each repo pins. Its update command can read this file, replace the workflows and drop the copied scripts.

## Reason

- An update that merges into edited files needs a person to read each conflict. One that replaces unedited files can be a script, and its result can be checked.
- A plugin's files can't change on `main` without a new version (`check-versions.sh`), so the version is enough to find what a file looked like when it was installed. No commit or copy of the original has to be kept.
- A check that reads only the repo needs no network and gives the same answer every time, so it can be required. A new kstack version never fails a repo's CI.

## Trade-offs

- A repo that needs one more step in `ci.yml` takes the whole file over and gets no more updates to it.
- The hash shows an edit; it doesn't stop one. Someone who may change `kstack.json` can record a new hash. The review gate decides who may merge that.
- `kstack-check.sh` doesn't say that a newer version exists. `check-copies.sh` does, from a checkout of kstack.

## What would reopen it

- Repos that often take over the same file, which would mean it needs a setting in an owned file.
- An update command that merges edits well enough that an edited file no longer needs to leave `managed`.
