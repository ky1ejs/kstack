# The kstack command is the engineering plugin's own scripts behind one name

Date: 2026-12-27

## Context

The owner asked for kstack's scripts in a package or binary that a repo made from kstack-repo-template can pin and update to. Such a repo already records which files kstack owns and at which version ([who owns each file](2026-12-27-starter-records-who-owns-each-file.md)), but bringing them up to date meant copying each file and its hash by hand.

## Choice

- **`plugins/engineering/kstack` is a bash script** over the scripts beside it: `check`, `update`, `start`, `audit` and `settings`.
- **The command's version is the engineering plugin's.** It installs the files in its own folder and reads nothing from the network, so the version you run is the version a repo gets.
- **`kstack update` replaces only unedited files that kstack owns,** and changes nothing when one was edited. It leaves the result uncommitted and ends with the repo's own check.
- **A repo's CI doesn't need the command.** It runs the `kstack-check.sh` that is in the repo.
- **A release is one archive of the plugin's folder,** which a person publishes by starting `release-kstack.yml`. A repo can pin it by version and checksum, for example with mise.

## Reason

- The scripts exist and are tested. A port to a compiled language would be about 2,000 lines to write again before it did anything new.
- One version for the plugin and the command means `check-versions.sh` already stops a change without a new version.

## Trade-offs

- It needs bash, git, jq and awk on the machine, and doesn't run on Windows outside a Unix shell.
- Dependabot doesn't move a mise pin, so a person or a scheduled job runs the update.

## What would reopen it

- A repo that needs it on Windows, or the scripts outgrowing bash. A Go binary with the same commands would replace this one, and nothing in a repo would change.
