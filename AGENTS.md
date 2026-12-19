# Working in this repo

This repo holds plugins for coding agents. Each plugin works in several agents, so keep the shared parts agent-neutral.

## Where things go

- Instructions go in `plugins/<plugin>/skills/<skill>/`: `SKILL.md` with `name` and `description`, plus any files it reads beside it. Write them for any agent: no product names, model names or vendor-only commands.
- Parts only one agent understands go in that agent's folder (`claude/`, `codex/`, `cursor/`) or manifest (`.claude-plugin/`, `.cursor-plugin/`). Vendor wording is fine there.
- Rules that must hold even when the model gets them wrong go in a plugin's `harness/` scripts, and are also stated in its skills as a plain instruction. See "Harness rules" in `README.md`.
- Pull request descriptions follow `.github/pull_request_template.md`: read it and write in its sections, since a pull request opened with a body you write doesn't get it filled in.
- Settled choices are decision records in `docs/decisions/`. Read its `README.md` and open the records that touch your task.

## Changing a plugin

1. Bump the plugin's version in `plugin.json`, every other manifest it has, and its entry in each catalog: `.claude-plugin/marketplace.json`, `.agents/plugins/marketplace.json`, `.cursor-plugin/marketplace.json`.
2. If a catalog's own fields change, bump its `metadata.version` too.
3. Run `scripts/validate.sh`. With no base ref it compares with where your branch meets `origin/main` (or `main`), so fetch main first.
4. If you changed a plugin's `harness/`, its hooks or its scripts, run its tests, `evals/run.sh` and `shellcheck -x` on the scripts. A known gap in `evals/` that your change fixes fails until you make it a plain `expect`. Keep scripts working on bash 3.2: no `mapfile`, no associative arrays, and guard empty arrays under `set -u`. If you changed the query in agent-loop's `trackers/orca-wait-changes.sh`, or copied a newer Orca schema into `tests/orca-schema/`, run `npm ci` and `npm run check` there.
5. In `concise`, `skills/concise/rules.md` and the bodies of `claude/output-styles/concise.md` and `cursor/rules/concise.mdc` are the same text. Change all three together. In `cold-review`, the reviewer agents in `claude/`, `cursor/` and `codex/` share one description and one set of instructions. Change them together.

CI runs the version check, `scripts/validate.sh` and its tests (`scripts/tests/run.sh`), shellcheck and the action pin check on every pull request. The harness, cold-review, engineering and pr-review-handler tests, the Orca change feed query check in `tests/orca-schema/` and the evals in `evals/` run only when a pull request changes a file they read; `.github/scripts/affected.sh` maps paths to suites, and a change under `.github/`, to the Node pin or to a path the map doesn't name runs them all. A suite's job its change skips shows as skipped, which counts as passing; the `ci` job fails when any job failed and is the one to require. Pushes to main run everything. When a suite starts reading a file outside its plugin, add that path to the map.

## Reviewing a harness change

`plugins/agent-loop/harness/hard-stops.sh` is a best-effort text matcher, not a sandbox. The repo host's rules on main are the guard. A command that gets past the hook is non-blocking unless it would reach main or a credential with the host's rules in place, or it breaks a case the tests on the PR's own branch cover. Record the rest as follow-ups.
