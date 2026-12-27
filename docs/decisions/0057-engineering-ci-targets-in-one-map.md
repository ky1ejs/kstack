# 0057: CI's targets live in one map file, and CI fails on a path no target covers

Date: 2026-12-26

## Context

`templates/affected-ci.yml` named three targets in the workflow itself: `server` (later `backend`), `ios` and `web`. The repo starter ([PR 233](https://github.com/ky1ejs/kstack/pull/233)) and [kstack-repo-template](https://github.com/ky1ejs/kstack-repo-template) copied it as it stood and skipped a target whose folder was absent. Three things followed:

- **A repo with any other layout passed with nothing tested.** A change to `src/`, `apps/api/`, `server/`, `android/` or `terraform/` set every target, the folder check then cleared all three, every target job was skipped and the required `ci` job passed. Run against the starter's own step, each of those layouts printed `backend=false ios=false web=false`.
- **Adding a target took five edits to the workflow and one to the labeler config:** the `changes` job's outputs, its variables, the path map, a new job and the aggregate job's `needs`. A job left out of `needs` fails without failing `ci`, so that miss fails open.
- **Every one of those edits is a workflow change.** It needs a token that may write workflows, and the agent loop's hard stops read each one.

The repo owner asked for a starter that doesn't assume a mobile app, a web app and a backend.

## Choice

- **`.github/targets.json` is the one place a repo names its targets.** Each entry has a name, the paths the target builds from, its runner, one command that sets up, builds and tests it, and one that fails on dead code in it. `shared` lists paths every target builds from, such as an API schema, and `ignored` lists paths that run nothing. The starter's map is empty.
- **`.github/scripts/affected.sh` reads the map** (`templates/github/scripts/affected.sh`). Given a pull request's changed paths it prints the affected targets as the JSON list the workflow's matrix reads; `--all` prints every target for a push to the default branch. A changed path the map doesn't name still runs every target, as `any-tech.md` (CI) says.
- **`affected.sh --check` fails CI on a tracked file in a folder that no target, `shared` or `ignored` entry covers.** Files in the top folder, `.github/`, `scripts/` and top folders whose name starts with a dot count as shared, and `*.md` and `docs/` run nothing, so a new repo passes until its first code arrives. While the map has no target, "every target" is none, so `--check` also fails on a file in the top folder or `scripts/`, except `*.md`, names that start with a dot and `LICENSE`, `COPYING` or `NOTICE`. A Go module or a one-file service at the root would otherwise pass untested. Once there is a target, a build manifest (`package.json`, `go.mod` and the like) that no entry names still fails, in those folders and under `docs/`, because it marks an app or a package.
- **`--check` also fails on a `paths` or `shared` entry that matches no tracked file.** `api` for `api/` reads as a whole path and matches nothing, so a schema change would stop testing its clients without a word.
- **The map is checked before it is used:** a target with no test or dead code command, a duplicate name, the names `ci` and `changes`, an unknown key and a glob in a path are each refused, in every mode.
- **`check-dead-code.sh` reads the map's dead code commands** in place of the workflow's expression, so a map whose commands run no checker for a stack still fails.
- **The workflow names no target.** One `target` job runs once per affected target from a matrix, and `ci` needs `changes` and `target`. The commands reach the job through the environment, not pasted into its script.
- **`affected.sh --labeler` writes `.github/labeler.yml` from the map,** one label per target plus `ci`, and `--check` fails while a generated file is behind the map. A file without the `# Generated` first line is kept by hand and left alone.

## Reason

- **Skipping a target must never be the same as passing with no target.** The folder check made the two look alike. A map that has to cover every tracked folder turns "nothing tests this" into a failed check with the fix in its message.
- **Running every target on an unmapped path guards a missed dependency, not new code.** No existing target builds a new app, so running all of them tests none of it. The reviewer was the only check that a new target joined the map.
- **One file, no workflow edit.** A target's paths were written in the path map and again in the labeler config, and its job in two more places. Data that a tested script reads can't half-land the way five hand edits can.
- **A script can be tested; a step in YAML can't.** kstack's own CI already keeps its map in `.github/scripts/affected.sh` with tests. The plugin's tests now cover selection, the check, each refusal and the labels, and run the workflow's own step in a repo made by `start-repo.sh`.
- **The dead code command is in the map because the rule is required.** A target can't be added without one.

## Trade-offs

- **A target's setup runs inside its command.** The one `target` job can't use a different setup action for each target, such as one that installs Node or caches a build. A repo that needs one adds a step with `if: matrix.target.name == '<name>'`, which is a workflow edit again, or installs its toolchain from a script.
- **Paths are folders, whole paths and `*suffix`, with no other globs,** so the script needs only jq and awk and the labels can be written from the same entries.
- **A label covers everything a target builds from,** the shared code it depends on included, so a change to a shared package labels each target that names it.
- **A repo that takes the new workflow must name every tracked folder once.** That is the point for a new repo and a one-time cost for an existing one.
- **Weakening CI no longer takes a workflow edit.** Any token that can push contents can remove a target, add to `ignored` or loosen a command, where the old workflow needed permission to write workflows. The guidance asks for the owner's yes, and only review holds an agent to it.
- **Loose code with no build manifest passes** in the top folder (once there is a target), under `docs/`, `scripts/` and folders whose name starts with a dot. Every target runs on most of it, but none may test it.
- **The check reads paths as git prints them.** A file whose name holds a tab, a newline, a quote or a backslash reads as uncovered.
- **Whether a target's paths name everything it depends on is still review's to check.** Pushes to the default branch run every target, as before.

## What would reopen it

- A repo that needs per-target setup actions often enough that the `if:` steps outgrow the map.
- A build tool with its own dependency graph (Nx, Turborepo, Bazel) becoming the usual case, which would replace the map with its affected command.
- A skipped matrix job that GitHub stops counting as passing for a job that needs it.
