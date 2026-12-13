# 0004: The engineering plugin points every session at its rules, and never loads the rules themselves

Date: 2026-12-13

## Context

The engineering plugin shipped only a skill. Agents list a skill by its description and load it when they judge the task matches, so sessions that wrote or changed code often never read the rules. The repo-level fix, one line in a repo's `AGENTS.md`, works only in repos that add it. Each agent the plugin supports has its own always-on mechanism: Claude Code and Codex run session-start hooks from `hooks/hooks.json`, VS Code runs Agent Plugins hooks from `com.github.copilot/hooks/hooks.json`, and Cursor has always-apply rules. Cursor's own session-start context is reported not to reach its Agents Window.

## Choice

- The installed plugin adds a short pointer to every session, and to every subagent where the agent supports that: when to read the rules, and the path of the skill's index. It never adds the rules themselves.
- Claude Code, Codex and VS Code get the pointer from a session-start hook that runs one script, `hooks/session-context.sh`. Cursor gets the same text from an always-apply rule, `cursor/rules/engineering.mdc`, and its manifest points at an empty hooks file so it runs none of the other agents' hooks. A test keeps the rule's text and the script's the same.
- A hook does nothing when the agent doesn't set the plugin's root, so a session never starts with a failing hook.
- The one line in `AGENTS.md` stays, for sessions without the plugin.

## Reason

- The pointer lands in every session, so it has to be cheap: about 500 characters, against tens of thousands for the rules. A session reads only the areas its task touches.
- A pointer to the installed skill means one copy of the rules, so a change reaches every session on the next plugin update.
- A rule in Cursor reaches the Agents Window, where its session-start hook context is reported not to.
- One script for every hook keeps the text in one place; the Cursor rule is the one copy, and the test catches drift.

## Trade-offs

- Every session pays for the pointer, including ones that never touch code.
- Whether a session then reads the index is still the model's choice; the pointer makes it likely, not certain.
- Only Claude Code was checked live. Codex, Cursor and VS Code rest on their docs, and Codex runs plugin hooks only from a manual desktop install, after the user trusts them.
- An agent that reads both hook files gives the session the pointer twice.

## What would reopen it

A session with the plugin installed that changes code without reading the rules, which would argue for loading the rules, or a short summary of them, directly. Or an agent that stops reading one of these hook or rule locations.
