# engineering

To start a GitHub repository, use [kstack-repo-template](https://github.com/ky1ejs/kstack-repo-template), or run `start-repo.sh PATH_TO_REPO` on one that has no `.github` directory. The [setup guide](skills/engineering/github-setup.md) covers both.

Engineering defaults for starting or extending a project, each with the reason behind it: shipping, the repository, dead code, warnings, APIs, CI, dependencies, writing code, what to check before opening a pull request, designing so an agent can verify its own work, security, GitHub repository setup, and iOS and macOS setup. Four of them are required in every repo, not defaults: dead code checks on every app and service, APIs declared in a schema with server and client code generated from it, CI that tests only the targets a change affects, with a schema change testing every side, and a forced update screen with a version check at launch in every client installed on devices you don't control, with every SDK that runs inside someone else's app and calls your API sending its own version and handing the server's refusal to its host app. `SKILL.md` (Required rules) and decision records [0015](../../docs/decisions/0015-engineering-required-rules.md) and [0019](../../docs/decisions/0019-engineering-forced-updates-required.md) say how they differ.

The rules are plain text in one skill. They reach a session in four ways, and none of them needs the agent loop's harness:

1. **The plugin's session-start pointer**, where the plugin is installed. A hook, or a Cursor rule, adds a short pointer to every session: when to read the rules and where the skill's index is. It doesn't add the rules themselves, so it costs about 500 characters a session, depending on the install path. The table below says which agents run it and how each was checked.
2. **One line in the repo's `AGENTS.md`**, for sessions without the plugin, such as a cloud session or a tool that doesn't install plugins. It names the same triggers and falls back to the rules on GitHub.
3. **The skill itself.** Every supported agent lists installed skills by name and description and loads one when the task matches. The description names writing or changing code among its triggers, but the choice is the model's, so on its own it can miss.
4. **The agent loop and the cold reviewer.** The loop's authors read the areas their task touches, and the cold reviewer checks each pull request against them, so a broken rule becomes a review finding, not just advice.

## Files

```
engineering/
  plugin.json                       Agent Plugins manifest (Codex reads it; VS Code can)
  .claude-plugin/plugin.json        Claude Code manifest
  .cursor-plugin/plugin.json        Cursor manifest: the skill and the always-apply rule
  hooks/session-context.sh          prints the session-start pointer, in each agent's format
  hooks/hooks.json                  SessionStart and SubagentStart hooks (Claude Code, Codex)
  com.github.copilot/hooks/hooks.json  sessionStart hook (VS Code / Copilot, Agent Plugins format)
  cursor/rules/engineering.mdc      the same pointer as an always-apply Cursor rule
  cursor/hooks.json                 empty, so Cursor runs none of the other agents' hooks
  skills/engineering/
    SKILL.md                        the index: which area to read, how to apply and review the rules
    any-tech.md                     shipping, repository, dead code, warnings, APIs, forced updates, CI, dependencies, writing code, interruptions, errors and outside input, design for verification, security
    dependency-updates.md           procedure for majors and other updates that wait for a person
    github.md                       GitHub: settings, rulesets, review gate and approver app, pull request labels, Actions, environments, Dependabot
    github-setup.md                 the commands that apply github.md to a repo, in order
    apple.md                        iOS and macOS: project, warnings, signing, release, forced updates, platform services
    apple-modules.md                iOS and macOS modules: one local Swift package, splitting, access control, extension-safe code, targets that link a subset, resources, tests and previews
  checks/                           optional scripts a repo copies in or a person runs (below)
    verify-release-artifacts.sh     every expected artifact exists; Apple ones signed, stapled, accepted
    check-apple-project.sh          no committed .xcodeproj, explicit deployment target, Xcode version pinned in CI
    check-swift-modules.sh          a local Swift package's modules: the extension-safe chain, no module on a feature or Testing module, extensions link only extension-safe products
    check-apple-warnings.sh         no compiler warning in the repo's own code and no runtime warning in a test run, from xcodebuild's log and the result bundle
    check-actions-pinned.sh         every GitHub Actions reference pinned to a commit SHA
    check-github-repo.sh            a GitHub repo's settings against github.md; read-only, prints fixes with --plan
    check-dead-code.sh              every TypeScript, JavaScript, Swift and Go part has a dead code checker, and a workflow runs one per stack
    check-copies.sh                 each file a repo copied from this plugin against the plugin's current version
  kstack                            one command over these scripts: checks a repo made from the starter, and updates the files kstack owns in it
  newer-pins.awk                    keeps a repo's action pin over an older one, for kstack and scripts/template-repo.sh
  start-repo.sh                     installs the GitHub starter into a new repository
  apply-github-settings.sh          a GitHub repo's settings, labels and rulesets: runs the --plan commands an admin says yes to, one at a time
  templates/starter.json            the starter's files: which kstack manages and which the repo owns
  templates/starter/                the starter's README and AGENTS.md
  templates/engineering-checks.yml  GitHub Actions workflow that runs the repo checks
  templates/affected-ci.yml         CI that tests only affected targets, read from the target map, with one aggregate required job
  templates/github/                 rulesets, Dependabot config, release notes config, review gate and labeler workflows and script, labeler config, pull request template,
                                    the target map (targets.json), the script that reads it (scripts/affected.sh)
                                    and the starter's own check (scripts/kstack-check.sh)
  templates/dead-code/              Knip and Periphery configs, and a CI job per stack that fails on dead code
  tests/run.sh                      tests for the checks, with stub Apple tools and a stub gh, and for the pointer
```

To add an area, such as a web or backend stack, add a file beside `any-tech.md` and a row to the table in `SKILL.md`. An agent then loads only the areas its task touches.

## Reaching every session

### The plugin's pointer

Installed and enabled, the plugin adds this to the start of every session, with the path filled in:

> Engineering rules are installed. Before you start a project, write or change code, add or upgrade a dependency, change CI or the repo's settings, the build or a release, add or change a token or secret, add a platform service, write a repo's agent guidance, or open or review a pull request, read the `engineering` skill's index at `<plugin>/skills/engineering/SKILL.md` and the area files beside it that your task touches. Where the repo's own agent guidance or decision records differ, the repo wins.

`hooks/session-context.sh` prints it in each agent's hook format; `cursor/rules/engineering.mdc` holds the same text, and the tests keep the two the same. Change both together. Why a pointer and not the rules, and why a rule for Cursor, is in [decision record 0004](../../docs/decisions/0004-engineering-plugin-points-sessions-at-its-rules.md).

Checked on 2026-12-12. "Live" means run in that agent; "docs" means read from the vendor's current docs and not run.

| Agent | What the plugin ships | Checked | Watch for |
|---|---|---|---|
| Claude Code | `hooks/hooks.json`: a `SessionStart` hook (new session, resume, `/clear`, compaction) and a `SubagentStart` hook, so subagents get the pointer too. | Live on v2.1.346 with `claude --plugin-dir plugins/engineering --init-only`: the hook loads, runs, and its 490-character context is accepted. Not seen from inside a signed-in session; subagents from docs. | Docs: a plugin that finishes loading after the session starts can miss the first prompt. |
| Codex | The same `hooks/hooks.json`, which Codex reads by default. Codex sets `CLAUDE_PLUGIN_ROOT` for compatibility, and adds `SessionStart` and `SubagentStart` context as developer context. | Docs. | Codex's plugin docs say plugin hooks are supported only when the plugin is installed manually in the desktop app, as the root README's Installing section says; its hooks docs also describe trusting a plugin's hooks from the CLI. Untested which holds, so elsewhere use the `AGENTS.md` line. Codex skips a plugin's hooks until you trust them (`/hooks` in the CLI, **Settings > Hooks** in the desktop app), and again after any change to the hook or the script. |
| Cursor | `cursor/rules/engineering.mdc` with `alwaysApply: true`, named in `.cursor-plugin/plugin.json`. The manifest points Cursor at `cursor/hooks.json`, which is empty, so Cursor doesn't also run `hooks/hooks.json`. | Docs and Cursor's forum. | Cursor 3.6 dropped always-apply rules from plugins; staff reported a fix on 2026-06-15. Cursor's own `sessionStart` context is reported not to reach the Agents Window, which is why the plugin uses a rule there. |
| VS Code / Copilot | `com.github.copilot/hooks/hooks.json`: a `sessionStart` hook that returns `additionalContext`, the Agent Plugins layout. A plugin VS Code reads as Claude Code format runs `hooks/hooks.json` instead. | Docs. | Agent hooks are in preview in VS Code. If an agent reads both hook files, the session gets the pointer twice, about 490 characters each. The Copilot CLI reads `hooks/hooks.json`, which here is in Claude Code's format; untested there. |

### One line in `AGENTS.md`

For sessions without the plugin, add this line to the repo's `AGENTS.md`, under a heading such as "Rules" or at the end. It is the only text it needs; the rules stay in this plugin, so a change here reaches every repo without copying.

```
- Engineering rules: before any engineering work in this repo, or a pull request review, read the `engineering` skill's index and the areas your task touches; the index says when each area applies. If that skill isn't installed, read https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/skills/engineering/SKILL.md and the area files beside it.
```

The line names no list of tasks, so it doesn't fall behind when the rules cover a new kind of work: the skill's index says what each area covers. A repo with an older line that lists tasks (start a project, write or change code, and so on) can swap it for this one.

The address follows `main`, so a repo always gets the current rules; it needs the session to have web access. A session that has both the plugin and the line gets the pointer twice, which is harmless.

Where each agent reads the line, checked against each vendor's docs on 2026-12-11:

| Agent | Reads the `AGENTS.md` line every session | Watch for |
|---|---|---|
| Claude Code | Yes, from v2.1.277, when the repo has no `CLAUDE.md`, `.claude/CLAUDE.md` or `CLAUDE.local.md`. | A repo with a `CLAUDE.md` hides `AGENTS.md`. Add `@AGENTS.md` on its own line in the `CLAUDE.md`, which imports it. Subagents that start without project instructions don't get the line. |
| Codex | Yes: every `AGENTS.md` from the repo root down to the working folder. | All `AGENTS.md` files together are capped at 32 KiB by default; past that, later files are dropped. |
| Cursor | Yes: the root `AGENTS.md`, and nested ones for files in their folder. | |
| VS Code / Copilot | Yes in VS Code chat when `chat.useAgentsMdFile` is on; the Copilot coding agent reads `AGENTS.md` too. | Nested `AGENTS.md` files are experimental and off by default in VS Code, so keep the line in the root file. |

### What doesn't reach a session

- an agent that runs neither the plugin's hooks or rule nor reads `AGENTS.md`
- Codex wherever it doesn't run the plugin's hooks: per its plugin docs, any install but a manual one in the desktop app, and any hooks you haven't trusted since they last changed. Add the `AGENTS.md` line for those sessions
- a session without the plugin whose repo hasn't added the line, unless the agent picks the skill from its description
- a session without the plugin or web access: it sees the line but can't open the rules
- Claude Code without the plugin, in a repo with a `CLAUDE.md` that doesn't import `@AGENTS.md`
- VS Code chat without the plugin and with `chat.useAgentsMdFile` off
- a subagent in an agent with no subagent-start hook, unless whoever starts it passes the pointer on

### Installing the skill for every session in a repo

A cloud or shared session only has plugins its repo or account configures. For Claude Code, commit this to the repo's `.claude/settings.json`:

```json
{
  "extraKnownMarketplaces": {
    "ky1ejs-plugins": {
      "source": { "source": "github", "repo": "ky1ejs/kstack" }
    }
  },
  "enabledPlugins": { "engineering@ky1ejs-plugins": true }
}
```

Other agents install it from the catalog as the root [README](../../README.md#installing) shows. Codex then asks you to trust its hooks.

## Optional CI checks

The rules work without these. A repo that wants the rules a script can see enforced on every pull request opts in:

1. Copy the scripts it wants from `checks/` into the repo's `scripts/engineering/`.
2. Copy `templates/engineering-checks.yml` to `.github/workflows/engineering-checks.yml`, delete the jobs it doesn't want, and pin each action to a commit SHA as its comments say.
3. Add `bash scripts/engineering/verify-release-artifacts.sh` with every shipped artifact to the release job, after the build and before upload.
4. For an Xcode app, add `bash scripts/engineering/check-apple-warnings.sh --log <xcodebuild's output> --results <bundle> --exclude <derived data folder>` to the end of the test script (build without `-quiet`, or a clean build's log is empty and refused), so it runs after every test and also when a test failed. When the tests failed, keep their exit status. Plant one warning of each kind the first time and see it fail.

The repo keeps its own copy, so the checks change only when someone copies them again, the same as any pinned dependency. Each script and template names its source on a `Source:` line in its first five lines. To see which copies have fallen behind the plugin, copy `checks/check-copies.sh` too and run it:

```
bash scripts/engineering/check-copies.sh
```

It prints `current`, `differs` or `can't read` for each file with a `Source:` line, and under each copy that differs, its diff. It refuses a `Source:` line that isn't a plain address on kstack's `main` (`bad source`), and also checks the `Engineering rules:` line in each `AGENTS.md` and `CLAUDE.md`. Keep the line when you copy a file, and refresh a copy by copying it again. Where the repo's agent guidance bans agents from editing the review gate's files, the owner refreshes those (`skills/engineering/github.md`, GitHub Actions). Action pins (`@<commit sha> # v…`) and line endings (a CRLF checkout) don't count as a difference, and the printed diff leaves them out too. A copy you changed on purpose, such as `pr-events.yml` with another default branch, or `labeler.yml` and `dependabot.yml` with the repo's own entries, always shows as differing, so read its diff for upstream changes. Don't make it a required check: a new plugin version would fail every pull request. Nothing here needs the agent loop or its harness. The scripts need bash, git, grep and awk, `check-copies.sh` also needs curl, `check-swift-modules.sh` also needs swift and jq (the template's job installs the Swift version in `.swift-version`; GitHub's Ubuntu runners have jq), `check-apple-warnings.sh` needs Xcode's `xcrun` and jq to read a result bundle, and artifact verification also needs unzip. Apple artifacts need a macOS runner; elsewhere the check fails rather than skips. A `.zip` with no app inside is a plain artifact and passes on any runner.

| Rule | Check |
|---|---|
| A release is complete only when every expected artifact exists and passes verification | `verify-release-artifacts.sh` in the release job |
| Verify the shipped artifact in the release job (Apple) | `verify-release-artifacts.sh`: `codesign`, `stapler`, `spctl` for `.app`, `.dmg`, `.pkg` and apps in a `.zip` |
| Generate the Xcode project; don't commit `.xcodeproj` | `check-apple-project.sh` |
| Set the deployment target explicitly | `check-apple-project.sh`: `deploymentTarget(s)` or an `*_DEPLOYMENT_TARGET` setting in the spec, a YAML file it includes, or a Tuist helper |
| Pin the Xcode version in CI | `check-apple-project.sh`: every job on a macOS runner, including a matrix that lists one, selects a versioned Xcode (not bare `Xcode.app` or `latest-stable`) |
| CI fails on warnings by default (Apple) | `check-apple-warnings.sh` in the test script, after every test |
| An extension-safe module depends only on extension-safe modules, and an app extension links only extension-safe ones | `check-swift-modules.sh`: reads each local package's manifest with `swift package dump-package`, and each XcodeGen `project.yml`'s app extension targets. Tuist projects and other packages' products are left to review |
| A feature never depends on another feature; only tests depend on a `Testing` module | `check-swift-modules.sh`, by the `Feature`, `Root` and `Testing` name suffixes `apple-modules.md` sets |
| Pin each dependency to an exact version or revision | `check-actions-pinned.sh` for GitHub Actions (commit SHA) and `docker://` images (`@sha256:` digest); package managers' own lockfile checks for the rest |
| Required: CI fails on dead code in every app, service and package | `check-dead-code.sh`: each `package.json`, `go.mod`, XcodeGen, Tuist or Swift package project and committed `.xcodeproj` has its checker set up, and a workflow, a local action one calls, or a target in `.github/targets.json` runs a checker for each of those stacks. Other stacks are printed as notes, not failures. The checkers themselves run in `templates/dead-code/dead-code.yml` |

No script checks the other three required rules. Whether an API's code is generated from its schema, whether CI's map of targets misses a dependency, and whether a client checks its version at launch and on the server's refusal, depend on each repo's layout and code, which a generic script can't read; the cold reviewer checks all three, and `templates/affected-ci.yml` gives CI the safe layout. With it, `scripts/affected.sh --check` fails CI on a tracked file in a folder no target covers, and on a target with no test or dead code command; whether a target's paths name everything it depends on is still review's to check. One part of the CI rule doesn't depend on layout, no `paths:` filter on a workflow a required check comes from, but which checks are required lives in the ruleset, which CI's token can't read, and a filter on a workflow nothing requires is harmless. So no script flags filters; review does. These scripts don't cover the other rules yet either, though some could be scripted later, such as strict concurrency and pinning the project generator and toolchain versions. Until then the cold reviewer checks them on every pull request. Two Security rules sit in the repo host's settings rather than in CI: restricting the signing environment to the default branch, and withholding pull request credentials from forks. On GitHub, `check-github-repo.sh` checks both.

## Checking a GitHub repo's settings

`checks/check-github-repo.sh` reads a repo's settings, rulesets, environments, Dependabot and labeler configs, labels, pull request template and workflows, and prints each rule in `github.md` as `ok`, `missing` or `unknown`. It only reads. With `--plan` it prints the `gh` command that would fix each missing rule, for a person to read and run; `skills/engineering/github-setup.md` walks through them in order. Most settings can be read only by an admin, so run it signed in as one; it doesn't belong in CI, whose token can't read them. It needs `gh` and `jq`.

```
checks/check-github-repo.sh --repo OWNER/REPO --check build --plan
```

Each `--check` names a CI job the default branch must require besides `review-gate`.
