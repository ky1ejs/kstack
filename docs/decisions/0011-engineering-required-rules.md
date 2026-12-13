# 0011: Three engineering rules are required in every repo

Date: 2026-12-13

## Context

Every engineering rule was a default: an agent followed it unless it judged that the rule's reason didn't hold, and a reviewer blocked on a broken rule only when it was a Security rule or the repo had adopted it. Dead code checks were already a default, but nothing said every app and service in a repo needed one. Nothing covered how an API between a server and its clients is defined, or which targets CI tests on a pull request. The repo owner asked for three rules to be a mandatory part of the engineering stack: dead code checking for every platform, app and service; declarative APIs that generate code for both server and client; and CI that tests only the targets a change touched, with a contract change testing both server and client.

## Choice

- A new tier, **required rules**, in `SKILL.md`. They hold in every repo without the repo adopting them. An agent doesn't depart from one on its own judgment; only the repo's owner decides to, and that choice is written in the repo's decision records or agent guidance, naming the rule and its reason. A reviewer blocks on a change that breaks one, unless such a departure is written down. A repo that doesn't meet one yet isn't blocked: the part a change touches comes up to the rule where that fits, and the rest is a follow-up.
- **Dead code** (`any-tech.md`, Dead code): CI fails on dead code in every app, service and package, with a checker per language, and a new part gets its check in the pull request that adds it. A stack with no checker listed still gets one: compiler or linter unused-code warnings as errors at least.
- **APIs** (`any-tech.md`, APIs): every API you own that goes over the network is declared in a schema (OpenAPI, GraphQL SDL or Protocol Buffers), schema first, and both the server's and every client's code are generated from it. Generated code is built or checked for drift, the generator is pinned, and CI fails on a breaking schema change unless a person has marked the pull request as a deliberate break, such as with a label.
- **CI** (`any-tech.md`, CI; `github.md`, GitHub Actions): a pull request builds and tests the targets its change affects, through the build tool's dependency graph or a path map in the workflow. The schema, shared code, toolchain pins and CI itself affect every target, and so does any path the map doesn't name. Pushes to the default branch run everything. One aggregate job is the required check for the target jobs, a check outside that workflow (such as the breaking-change check) is required beside it, and jobs are skipped with `if:`, never with workflow path filters.
- `checks/check-dead-code.sh` enforces the dead code rule's setup for TypeScript, JavaScript, Swift and Go. `templates/affected-ci.yml` gives the CI layout. No script checks the API rule or the CI map; the cold reviewer does.

## Reason

- **Dead code everywhere:** a part of a repo with no check is where unused code collects, and agents refactor a lot. A check per part catches it in the change that orphaned it.
- **Generated APIs:** hand-written types on each side of an API drift without a compile error, and the mismatch reaches users, often in app versions already installed. A schema both sides are generated from turns drift into a build failure, and a contract change is one file to change and review. Schema first, because a schema emitted from server code lets a server refactor change the contract unseen.
- **Affected-only CI:** full runs on every pull request spend runner time, macOS most of all, and make many small pull requests, the agent loop's way of working, wait on tests their change can't affect. The schema as a dependency of every side keeps the narrowed run from missing the one change that most needs both sides tested. Running everything on unmapped paths and on the default branch keeps a missed dependency from costing more than one merge.
- **Required, not default:** the reasons for these three take longer to rediscover than the rules take to follow, and an agent judging case by case would drop each of them in exactly the repos that need them.

## Trade-offs

- Existing repos break these rules until they are brought up to them, so their pull requests carry follow-ups for a while.
- Schema-first rules out code-first frameworks that emit the schema from server code, which some stacks favour, unless the owner records a departure.
- A path map can miss a dependency. The narrowed run then passes a broken change, and the full run on the default branch finds it one merge later.
- Requiring one aggregate job means a misconfigured `needs` list can leave a target out of the gate.

## What would reopen it

A repo where generating the server's code costs more than the drift it prevents, a missed dependency in an affected-only run that reached users before the default branch's full run caught it, or a dead code checker whose false positives cost more review time than the dead code did.
