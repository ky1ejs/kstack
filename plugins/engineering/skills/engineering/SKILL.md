---
name: engineering
description: Engineering rules, each with its reason; four are required in every repo. Use when writing or changing code, starting a project or repo, changing a repo's settings, adding or upgrading a dependency, working through Dependabot or Renovate PRs, setting up or changing CI, the build or a release, adding or changing a token or secret, adding a platform service, writing a repo's agent guidance, or opening or reviewing a PR. Covers shipping (update channel, forced updates, release checks, crash reporting), the repository (pinned toolchain, scripts, screenshots, LFS, decision records, PR template), dead code, warnings, dependencies and major updates, API schemas with generated server and client code, CI that tests affected targets, writing code (reuse, errors, refactoring), design for verification (fake data, interfaces), least-privilege tokens and secrets, GitHub repo setup (rulesets, review gate, Actions, Dependabot), and iOS and macOS setup (generated Xcode project, signing, notarization, entitlements, modules).
---

# Engineering rules

Defaults for agents and people starting or extending a project, and four rules every repo follows (Required rules, below). Each rule carries its reason, so you can tell when a default doesn't apply.

Read only the area your task touches. Each file beside this one is one area:

| File | Read it when the task touches |
|---|---|
| `any-tech.md` | any project: shipping and releases, forced updates for installed clients, the repo's layout and scripts, pull request descriptions, dead code, warnings, API schemas and generated code, CI, which targets it tests and flaky tests, dependencies, writing and restructuring code, handling errors, the interruptions, errors and outside input to check before opening a pull request, testability, tokens and secrets |
| `github.md` | a repository on GitHub: its settings, rulesets, how pull requests get described, approved and labelled, Actions permissions, environments and secrets, Dependabot. For a new repo, `github-setup.md` (Start a new repository) has the installer, `start-repo.sh` |
| `dependency-updates.md` | an update pull request that waits for a person (a major, an action CI runs, a stuck minor) or a major upgrade: the procedure to group, read, adopt, get CI green and hand over. Read the Dependencies sections of `any-tech.md` and `github.md` too |
| `apple.md` | an iOS or macOS app: the Xcode project, warnings from its build and tests, signing, notarization, distribution, the forced update screen, entitlements, platform services. Read `any-tech.md` too |
| `apple-modules.md` | an iOS or macOS app's modules: adding or splitting a module, what it makes public, adding a target such as an extension, widget, watch app or App Clip, a module's resources, tests, fakes and previews. Read `apple.md` too |

## Required rules

Four rules hold in every repo, whether or not the repo adopts them, and each is marked **Required** where it is written in `any-tech.md`:

- **Dead code:** CI fails on dead code in every app, service and package (Dead code).
- **APIs:** every API you own that goes over the network is declared in a schema, and both the server's and the clients' code are generated from it (APIs).
- **CI:** a pull request builds and tests only the targets its change affects, and a schema change tests the server and every client (CI).
- **Forced updates:** every client installed on devices you don't control checks at launch whether its version is still supported and shows a blocking update screen when it isn't, and every SDK that runs inside someone else's app and calls your API sends its own version and hands the server's refusal to its host app as a documented error, each built in from its first pull request (Forced updates).

Their reasons cost more to rediscover than the rules cost to follow, so they don't bend case by case:

- **An agent doesn't depart from a required rule on its own judgment,** even where its reason seems not to hold. It asks the person who owns the repo. Only that person decides to depart, and the choice goes in the repo's decision records, or its agent guidance, naming the rule and the reason. That written departure is the only way a repo departs, so "the repo's own guidance wins" (below) applies to a required rule only where the guidance names it.
- **A repo that doesn't meet one yet isn't blocked by it.** Bring the part your task touches up to the rule when that fits in your change, such as the dead code check for the package you are adding. Otherwise name the gap in the pull request as a follow-up.
- **New work meets them from its first pull request.** A new app, service, package or API arrives with its dead code check, its schema and generated code, and its place in CI's map of targets, a new client arrives with its version check and update screen, and a new SDK with its version and its documented refusal error.
- **The dead code, API and CI rules need CI workflows:** the dead code check, the schema's breaking-change check, and target selection that tests the server and every client when the schema changes. Where the repo's agent guidance has agents ask before changing CI, ask for that yes when you take on the work, with the rest of what the work needs from a person (How to apply them), not when you reach the workflow.

## How to apply them

- **Follow the rule unless its reason doesn't hold here,** except for the required rules above. When you depart from one, say so in the pull request: which rule, and why its reason doesn't apply. If the choice will last, record it as a decision record in `docs/decisions/` (see `any-tech.md`, Repository), so the next agent doesn't undo it or ask again.
- **The repo's own guidance wins.** Where the repo's agent guidance or a decision record in it settles a point differently, follow the repo and don't raise it again.
- **Fix it when you are already there.** If your task touches something a rule covers and the repo breaks the rule, fix it in your change when the fix is small and inside your task's scope. Otherwise name it in the pull request as a follow-up, so it isn't lost.
- **Some rules can be checked in CI.** The plugin's `checks/` folder has optional scripts for the rules a script can see, such as release artifact verification, a committed Xcode project and parts of the repo with no dead code check. A repo opts in by copying them; its README says how. When you set up CI or a release for a repo, offer them.
- **Some rules need a person first.** Signing identities, certificates, app registrations, storage buckets and protected CI environments are set up by a person with the right access, and a repo whose guidance has agents ask before changing CI needs the owner's recorded yes for each workflow change, and for each one that weakens `.github/targets.json`. List what the work needs from a person before you start, not when you stall on it.

## Reviewing against them

A reviewer reads the areas a pull request touches and checks the change against them. A rule the change breaks with no stated reason is a finding: blocking when it breaks a Security rule, a required rule or a rule the repo adopts, non-blocking otherwise. A required rule's only stated reason is a departure the repo has written down, in a decision record or its agent guidance, naming that rule. Where the repo broke a required rule before the change and the change doesn't touch that part, it is a follow-up, not a finding on the change. A repo adopts a rule when its agent guidance or a decision record names that rule as required; the one-line pointer to these rules adopts none. A stated reason that holds is not a finding.

## Where these rules live

These files are the one copy. Where the plugin is installed, it points each session at this index when the session starts, in the agents that support that. A repo can also point at them with one line in its agent guidance, which reaches sessions without the plugin. Neither copies the rules, so a change here reaches every repo. The plugin's README shows the line and which agents get the pointer.
