# cold-review

A cold adversarial review of one GitHub pull request, on github.com or GitHub Enterprise Server. The reviewer has never seen how the change was written. It reads the PR, its acceptance criteria and the repo's agent guidance, runs the tests, tries to break the change, and posts one comment-only review: inline comments anchored to the exact diff lines, each labelled blocking or non-blocking, and a summary ending in a machine-readable verdict.

Where the [`engineering`](../engineering/README.md) plugin is installed, or the repo's agent guidance points to its rules, the reviewer also checks the PR against the rules for the areas it touches, and checks the PR's evidence section and "not verified" list. On a PR that adds asynchronous work, stored state or outside input, it goes through those rules' list of interruptions, errors and input limits, and its summary says which cases it checked and which it didn't.

The reviewer records findings and fixes nothing. Once the review is posted, `ACTION.md` works through every finding: fix it, hand it to a follow-up, dispute it, or record and close a nit the reviewer marked `sweep`, reply on its thread, and resolve the fixed, handed-on and closed threads. A person's conversation follows it straight after posting; [`agent-loop`](../agent-loop/README.md) hands it to the PR's author.

From the third full review on a PR, the PR stops cycling. A finding blocks only when merging without its fix would ship a bug, a security hole, lost data, an unmet acceptance criterion or a weaker test. Every other finding goes to a follow-up task instead of another round: a person's conversation opens each follow-up's own PR and reviews it, and `agent-loop` queues it as a task. `fetch-pr.sh` and `review-threads.sh` count the rounds, so the reviewer and whoever actions its review agree on which round it is.

It replaces the `pr-reviewer` plugin.

## How it runs

- **Started by an agent loop or another agent:** that agent is the cold reviewer. It follows `REVIEW.md` and posts.
- **Asked by a person in a conversation:** the conversation may hold how the change was written, so the agent starts a fresh one that has seen none of it, passing only the PR, any acceptance criteria and the brief. The fresh agent drafts the review; the person sees it and one yes posts it. The conversation then works through every finding as `ACTION.md` says, unless the person asked for the review alone. The fresh reviewer never acts on its own findings.

## Reviewer agents

Each tool gets a reviewer with the same description and instructions. Its native model pin comes from the strong tier.

- **Claude Code:** `claude/agents/cold-reviewer.md`, named `cold-reviewer`. It ships with the plugin and has no edit tools.
- **Cursor:** `cursor/agents/cold-reviewer.md`, named `cold-reviewer`. It ships with the plugin through `.cursor-plugin/plugin.json`. It is not `readonly`: Cursor's read-only mode blocks file edits and state-changing shell commands, and the review needs a clone of the PR in a scratch folder, test runs and a posted review.
- **Codex:** `codex/agents/cold-reviewer.toml`, named `cold_reviewer`. A Codex plugin can't ship agents, so copy the file into `~/.codex/agents/` for every repo, or into a repo's `.codex/agents/`. A copy doesn't update with the plugin. Refresh stale copies after upgrading. Codex has no read-only setting for one agent.

### Model tiers

Each provider has one source for its defaults. See [Claude Code](claude/models.json), [Codex](codex/models.json) and [Cursor](cursor/models.json). The orchestrator value names the family the agent loop plans on, selected at the session start. Strong and fast are selectable worker IDs or stable aliases. `run_parent` names a tier, not a model: the tier the agent loop's run stage uses, `strong` by default or `orchestrator`. A null value means the account supplies that choice at intake. Strong always needs a concrete ID or alias because the reviewer is also usable outside the loop.

To change a default, edit that provider's `models.json` and run `scripts/reviewer-models.sh --write` from the kstack root. Commit the refreshed pin with the mapping. Run `scripts/validate.sh` to check the files agree. Prefer stable aliases when the provider supports them. Validation checks the shipped defaults. The parent checks availability, alias resolution and installed overrides at launch.

If a repo overrides strong, configure its reviewer to use that same model. A mismatch blocks the review until resolved.

To copy the Codex agent from a clone of kstack:

```
mkdir -p ~/.codex/agents
```

```
cp plugins/cold-review/codex/agents/cold-reviewer.toml ~/.codex/agents/
```

In Cursor and Codex nothing but the agent's instructions keeps it to comments when it runs outside an agent loop. Give the reviewer a GitHub identity that can only comment where that matters.

## Files

```
cold-review/
  plugin.json                        Agent Plugins manifest (Codex reads it)
  .claude-plugin/plugin.json         Claude Code manifest
  .cursor-plugin/plugin.json         Cursor manifest: the skill and the Cursor agent
  skills/cold-review/
    SKILL.md                         who reviews, and how a person's request is handled
    REVIEW.md                        the reviewer's brief: steps, what to look for, scoring, the verdict line
    ACTION.md                        working through a posted review: outcomes, replies, resolving
    fetch-pr.sh                      PR metadata, diff and line-numbered diff as JSON
    build-review.sh                  checks anchors and writes the review's JSON; never posts
    review-threads.sh                every cold review's threads, replies and resolved state as JSON
    resolve-thread.sh                resolves the thread a comment starts (GraphQL)
    lib/diff-lines.awk               diff parsing for both scripts
    lib/cold-reviews.jq              what a cold review is, its rounds, and label changes
    evals/                           behaviour evals with a stub gh and a fixture PR
  claude/agents/cold-reviewer.md     Claude Code reviewer agent: strong model, no edit tools
  cursor/agents/cold-reviewer.md     Cursor reviewer agent: strong model
  codex/agents/cold-reviewer.toml    Codex reviewer agent, copied by hand: strong model
  tests/run.sh                       tests for the scripts against the stub gh
```

## Requirements

`gh` signed in to the PR's host (`gh auth login --hostname <host>` for Enterprise), `jq` and `awk`. Resolving threads needs the host's GraphQL API; where it is refused, `resolve-thread.sh` exits 3 and the threads are listed for a person to resolve.

## Why posting is a separate step

`build-review.sh` writes the review JSON, always with event `COMMENT` and pinned to the head commit the reviewer read, and prints the `gh api ... --input <file>` command that posts it. Posting that file as its own command lets a pre-tool hook read the event before the review goes out. A hook can't see inside a script, so a script that posted would be a way around it.

## Rules the harness should enforce

| Rule | Fallback in the skills | Enforced by |
|---|---|---|
| The reviewer only comments: no edits, commits, pushes, approvals, requested changes, merges or resolved threads | REVIEW.md: Rules | During an agent loop, `agent-loop`'s hard-stop hook, for any agent type containing `cold-review`. It refuses every file-tool write by the reviewer, wherever it goes, so the reviewer writes files only from the shell, and only in a temp folder outside the repo (`cp`, `mv`, `rm`, `touch`, `mkdir` and the like have their paths checked, through symlinks; it names each file, with no glob, brace or `$'...'` string, gives the path in full after `cd`, `pushd` or `popd`, and neither makes links nor copies or moves them), for its findings and summary. Its git commands only read, fetch, make a trial merge that moves no ref (`git merge-tree` and `git commit-tree`, for testing the PR merged with current main), name it with a branch in its own clone (`git -C <clone> branch`; a `git branch` that makes, moves or deletes a branch in the loop's repo or its worktrees, or from a folder it can't read after `cd`, is refused, and one that names its repo with `--git-dir`, `--work-tree`, `GIT_DIR=` or `GIT_WORK_TREE=` counts as the loop's repo), check out, switch, restore, reset, commit and stash only in its own plain clone under the run's `work/` folder (`git -C <clone>`, with the path in full, so it can show a test fails without the fix; a push is always refused), clone into a target folder outside every working tree of the loop's repo (a clone with no target folder, one into a working tree, with a relative target read from the `-C` folder, or one whose folder it can't read, such as a variable or a relative path after `cd`, is refused), or add and remove a detached worktree in a temp folder (REVIEW.md has it use a plain clone instead), and the options and settings known to make git write a file or run a command are refused. Its gh commands are an allow-list of reads, reviews and comments, its REST writes are reviews and comments only, its GraphQL calls are queries, and running `resolve-thread.sh` is refused. A script the reviewer writes can still run commands, so the hook guards against mistakes and is not a sandbox. The hook reads a review's `--input` file before the command runs, so it refuses a post chained, piped, redirected or nested with anything else, and a file that isn't JSON, and `gh pr review` short flags that approve or request changes, grouped or not. The hook knows the reviewer only where the hook input names the agent: Claude Code's does, and matches `cold-reviewer`; Codex's and Cursor's tool-call inputs name no subagent, so there the hook can't tell the reviewer from the agent that started it, and `cold_reviewer` is matched for when Codex does name it. The Claude Code agent also has no edit tools. Used alone, nothing but those tools and the agent's instructions: this plugin ships no hook. |
| The reviewer never sees the author's reasoning | SKILL.md | A fresh subagent's context. Nothing checks what the starting agent passes on. |
| Every finding gets an outcome and a reply on its own thread; fixed, handed-on and recorded-and-closed threads are resolved, disputed ones left open; only a non-blocking finding the reviewer marked `sweep` may be recorded and closed | ACTION.md, REVIEW.md: How to write a finding | `review-threads.sh` reads the mark into each thread's `sweep`, which the author and, in an agent loop, the parent check before a close counts. It ignores the mark on a correctness, async, resource or security finding and on a comment edited after it was posted, since the reviewer and the author often share an account. Nothing checks the reason for a close: a later review checks it where one runs, and outside a loop the person reads it in the report. During an agent loop, `agent-loop`'s merge gate and the repo host's "conversations resolved" rule refuse a merge with a thread left open. |
| From round 3, only must-fix findings block, and the rest go to follow-ups | REVIEW.md and ACTION.md: From round 3 | `fetch-pr.sh` and `review-threads.sh` count the rounds. `review-threads.sh` honours a `**now non-blocking**` or `**now blocking**` re-label only from the account that posted the finding. During an agent loop, agent-loop's hook refuses a re-label from any named agent but the reviewer, and the loop's review-cycle limit asks the human before a round past it. Nothing checks that a finding's label fits the bar. |
| One review per run, event `COMMENT` | REVIEW.md: steps 7 and 8 | `build-review.sh` writes only `COMMENT`; `agent-loop`'s hook refuses `APPROVE` and `REQUEST_CHANGES` and a review read from standard input. |
| Only the cold reviewer posts a `loop-review` verdict | REVIEW.md: Summary | During an agent loop, `agent-loop`'s hook refuses one from any other agent, in the command or in a file it posts (`--input`, `-F x=@file`, `--body-file`), and lets no other agent post or edit a PR review at all. |

## What changed from pr-reviewer

Kept: inline comments validated against the diff before posting, GitHub Enterprise hosts, confidence scoring with the same thresholds and drop rules, the "verify what you can't see, never drop what the diff proves" rule, the reviewability gate, and the person's approval before posting. The hand-off to `pr-review-handler` became `ACTION.md`, which the conversation follows itself once the review is posted.

Dropped:

- **Fan-out to parallel lens sub-agents.** One cold reviewer covers every lens as a checklist. The Claude Code reviewer agent has no tool to start sub-agents, and one reviewer that runs the tests beats several that only read.
- **`APPROVE` and `REQUEST_CHANGES` events.** Every review is a comment. Blocking is said by the label and the verdict line.
- **Three severities** (blocker, important, nit). Findings are blocking or non-blocking, which is what decides when they get fixed.
- **The configuration table** (`bugRecall`, `includeNits`, `event`, `requireApproval`). A person can still ask for a pass that includes nits; approval applies whenever a person asked for the review.
- **Reviewing in the same conversation.** A person's request now always goes to a fresh agent, unless none can be started.

## Evals

`skills/cold-review/evals/evals.json` describes two suites: behaviour evals against the committed stub `gh` and notifier fixture, and finding-quality fixtures kept locally in `cold-review-workspace/` (gitignored). Neither runs in CI.

## Open questions

- **A hook of its own.** Used without `agent-loop`, nothing enforces comment-only beyond the agent's tool list. A small pre-tool hook here would cover it, at the cost of duplicating part of `agent-loop`'s.
- **Codex and Cursor reviewers are untested live.** Their docs say a Cursor subagent starts with a clean context and a Codex agent file loads from `~/.codex/agents/`. Nobody has run either reviewer yet. [The live tests](../../docs/live-tests.md) list what to check.
- **Cursor model pins.** Cursor users report that a subagent's pinned model can fall back to another model or fail. In a loop, check the effective model before continuing. Inheriting a top-tier session model would put the reviewer on the parent tier.
