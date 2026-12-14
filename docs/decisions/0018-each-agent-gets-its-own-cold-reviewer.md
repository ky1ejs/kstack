# 0018: Each agent gets its own cold reviewer agent; authors get none

Date: 2026-12-14

## Context

The human asked that kstack work with agents other than Claude Code, such as Codex, and stay agnostic. The skills already read the same in every agent, but some parts shipped for Claude Code only: the cold reviewer agent, the `/loop-start` command and `concise`'s always-on ruleset. The hard-stop hook also matched only the hyphenated reviewer name.

What each tool can do, from its docs as read on this date:

- Codex reads agent TOML files from `~/.codex/agents/` or a repo's `.codex/agents/`. A Codex plugin bundles skills, MCP servers, hooks and apps, but not agents. A custom agent can't be made read-only on its own. `PreToolUse` input has no `agent_id` or `agent_type`. `SubagentStart` can't deny, and its plain output is added to the subagent's context.
- Cursor ships agents, commands and rules through `.cursor-plugin/plugin.json`. A subagent's `readonly: true` blocks file edits and every state-changing shell command. `subagentStart` input names `subagent_type` and `subagent_model` and can deny, but `preToolUse` and `beforeShellExecution` input names no subagent.

## Choice

- `cold-review` ships a reviewer agent for each tool, with one description and one body: `claude/agents/cold-reviewer.md`, `cursor/agents/cold-reviewer.md` and `codex/agents/cold-reviewer.toml`. Each pins that tool's strongest model. `scripts/validate.sh` checks that the descriptions match.
- The Codex agent is named `cold_reviewer`, as Codex's docs write agent names, and the user copies it into `~/.codex/agents/`. The hard-stop hook matches `cold_reviewer` as well as `cold-review`.
- The Cursor agent is not `readonly`.
- Author agents are not shipped.
- `agent-loop` ships `/loop-start` for Cursor. `concise` ships its ruleset as an always-applied Cursor rule, and as a Codex `SessionStart` and `SubagentStart` hook that prints it.

## Reason

- A reviewer that has never seen the author's work, on the strongest model, is the point of the cold review. A pinned agent gives that by name in every tool, so the loop doesn't have to pick a model.
- Cursor's read-only mode would also stop the reviewer's temp worktree, test runs and posted review, so `readonly: true` makes the reviewer unable to do its job.
- `GOAL.md` sets the author's tier, fast or strong. A pinned author agent would override it, and two pinned agents per tool would age as models change.
- Codex can't ship an agent in a plugin, so copying by hand is the only route. It costs a step and an update that doesn't follow the plugin's.

## Trade-offs

- In Codex and Cursor, nothing in the agent enforces comment-only: neither tool's pre-tool hook input names the subagent, so the hook can't hold the reviewer to tighter limits than the parent. It rests on the agent's instructions and, where that matters, a GitHub identity that can only comment.
- Pinned model names age. Cursor users report that a pinned subagent model can fall back to another or fail; `model: inherit` is the fallback.
- A Codex agent copied by hand stays at the version copied.
- None of this has run live in Codex or Cursor. `docs/live-tests.md` lists what to check.
