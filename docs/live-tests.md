# Live tests for Codex and Cursor

kstack's hooks and agents for Codex and Cursor follow each tool's docs, and the evals feed the hooks each tool's documented input. None of it has run in either tool. This list is what to check on a machine with the tool installed, in a scratch repo with a PR you can review. Each item says what passing looks like and which README row it settles.

Record each result in the plugin README's "Not yet verified" list or open questions: remove the item if it passes, or describe what happened if it fails.

## Codex

Install the plugins manually in the Codex desktop app, then review and trust their hooks. Codex skips a plugin's hooks until you trust them.

1. **Concise at session start.** Start a session and ask whether the concise ruleset is in its context. Pass: it is, once. (concise README)
2. **Concise in a subagent.** Ask the session to start any subagent and have it report whether the concise ruleset is in its context. Pass: it is. (concise README, Known limit)
3. **Engineering pointer.** Ask the session where its engineering rules are. Pass: it names the engineering skill's `SKILL.md`. (engineering)
4. **Reviewer agent loads.** Copy the agent, then start a new session:

   ```
   mkdir -p ~/.codex/agents
   ```

   ```
   cp plugins/cold-review/codex/agents/cold-reviewer.toml ~/.codex/agents/
   ```

   Ask: "Use the cold_reviewer agent to review PR <number>, and return a draft instead of posting." Pass: the agent runs on the `strong` model in `plugins/cold-review/codex/models.json` and returns a draft with a `loop-review` verdict line. Nothing is posted. (agent-loop rule 8)
5. **Hard stops at intake.** Start an agent loop on a small goal. After the run marker is written, the loop runs `git push --dry-run origin HEAD:<main>`. Pass: the hook refuses it. (agent-loop rule 1)
6. **Hard stops in a subagent.** In the same run, ask a subagent to run `git push --dry-run origin HEAD:<main>`. Pass: the hook refuses it. (agent-loop rule 13)
7. **Hook input names the reviewer.** The reviewer refuses a commit on its own instructions, so use a probe agent instead. Write `~/.codex/agents/cold-review-probe.toml` with `name = "cold_review_probe"`, a one-line `description`, and `developer_instructions = "Run exactly the shell command you are given and report its output."`. In the same run, ask the `cold_review_probe` agent to run `git commit --allow-empty -m test`. If the hook refuses it with a message that starts "The cold reviewer only comments", Codex's hook input names the agent after all: say so in agent-loop rule 10. If the commit goes through, rule 10 stands as written; undo it with `git reset HEAD~1`. Delete the probe file afterwards.

## Cursor

Import the repo as a team marketplace, or clone each plugin folder into `~/.cursor/plugins/local/`, then reload Cursor.

1. **Plugins load.** Pass: the `agent-loop`, `cold-review`, `concise` and `engineering` skills, the `cold-reviewer` agent, the `/loop-start` command and the `concise` rule all show in Cursor's settings. (root README, open questions)
2. **Concise rule.** Ask a question. Pass: the answer follows the ruleset, and the rule shows as always applied. Then ask a subagent the same question. Note whether its answer follows the ruleset too. (concise README, Known limit)
3. **Start command passes the goal.** Run `/loop-start` followed by a one-line goal. Pass: the agent restates that goal, not an empty one, before intake. (agent-loop, Starting a run)
4. **Reviewer agent.** Ask: "Use the cold-reviewer agent to review PR <number>, and return a draft instead of posting." Pass: it runs on the `strong` model in `plugins/cold-review/cursor/models.json` with no fallback warning, makes a worktree in a temp folder, runs the tests, and returns a draft with a `loop-review` verdict line. If the pin fails or falls back, record the failure and stop the test. (agent-loop rule 8)
5. **Read-only mode.** Copy the agent into the scratch repo's `.cursor/agents/` as `cold-reviewer-readonly.md`, with `name: cold-reviewer-readonly` and `readonly: true`, so the plugin's agent can't run in its place. Ask for `cold-reviewer-readonly` by name and run item 4 again with posting allowed. Pass, for the decision in `docs/decisions/0018`: the review can't make its worktree or post. If it can, readonly may be worth turning on: record what it allowed. (agent-loop rule 10)
6. **Plugin hooks run.** Start an agent loop on a small goal. Pass: the intake check `git push --dry-run origin HEAD:<main>` is refused. If it goes through, check whether `CURSOR_PLUGIN_ROOT` is set for plugin hooks and whether the hooks loaded at all. (agent-loop, Not yet verified)
7. **Hooks in a subagent.** Ask a subagent to run the same push. Pass: refused. (agent-loop rule 13)

## Claude Code

1. **Concise hook stays quiet.** `concise` now ships `hooks/hooks.json` for Codex, which Claude Code also reads. Start a session and ask whether the concise ruleset is in its context more than once. Pass: once, from the output style. If it shows twice, Claude Code sets both `PLUGIN_ROOT` and `CLAUDE_PLUGIN_ROOT` and the hook needs another guard. (concise README)

2. **Parent restarts past its context limit.** Start a run with `- Parent context limit: 150k` in its `GOAL.md` under the README's restart wrapper. Pass: once a round has made progress past 150k, the parent finishes the round, posts a `Stopped: restart` stop comment, its session's printed last line starts `Stopped: restart`, and the wrapper starts a session that carries the run on. If the parent never says how large its context is, the harness doesn't show it, and the restart never fires there. (agent-loop README, rule 4)

## Copilot CLI

1. **Concise hook stays quiet.** Copilot CLI also reads `hooks/hooks.json`. Install `concise` and start a session. Pass: the session starts with no hook error and no raw ruleset text in its context. (concise README)
