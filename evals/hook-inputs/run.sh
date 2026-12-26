#!/usr/bin/env bash
# Feeds each agent's whole hook input, as its documentation describes it,
# through the hook commands kstack ships, and checks the answer comes back in
# the form that agent reads.
#
# The harness tests feed hard-stops.sh the few fields it reads. These cases
# send everything the agent sends (session ids, models, transcript paths,
# workspace roots, a byte-order mark) and run the exact command line from
# each plugin's hooks.json, from a plugin folder whose path has a space and
# an apostrophe, so a quoting slip or a field that shadows another shows up.
#
# The payloads in payloads/ are built from the vendors' hook documentation
# and bug reports as read on 13 Dec 2026, not captured from a running agent:
#   Claude Code  https://docs.anthropic.com/en/docs/claude-code/hooks
#   Codex        https://developers.openai.com/codex/hooks (SubagentStart's
#                fields from https://learn.chatgpt.com/docs/hooks, read on
#                14 Dec 2026)
#   Cursor       https://cursor.com/docs/agent/hooks, and two forum reports:
#                a UTF-8 byte-order mark on Windows, and cursor-agent sending
#                an empty cwd and tool_name "Shell" to imported Claude Code hooks
#   Copilot      https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-hooks-reference
# __REPO__ in a payload stands for the test repository's path.
#
# Run from anywhere: evals/hook-inputs/run.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
PLUGINS="$T/Kyle's Plugins"
mkdir -p "$PLUGINS"
cp -R "$REPO_ROOT/plugins/agent-loop" "$REPO_ROOT/plugins/engineering" "$REPO_ROOT/plugins/concise" "$PLUGINS/"
LOOP="$PLUGINS/agent-loop"
ENG="$PLUGINS/engineering"
CONCISE="$PLUGINS/concise"

# A repository with an active loop run and no settings.
REPO="$T/work repo"
git init -q -b main "$REPO"
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
git -C "$REPO" checkout -q -b loop/goal/task-1
mkdir -p "$REPO/.git/loop/runs/goal"
printf '# Goal: test\n' > "$REPO/.git/loop/runs/goal/GOAL.md"
echo "$REPO/.git/loop/runs/goal" > "$REPO/.git/loop/active"
ELSEWHERE="$T/elsewhere"
mkdir -p "$ELSEWHERE"

payload() { jq -c --arg r "$REPO" 'walk(if type == "string" then gsub("__REPO__"; $r) else . end)' "$HERE/payloads/$1.json"; }
# hook_cmd <hooks.json> <jq path to the command>
hook_cmd() { jq -r "$2" "$1"; }

CLAUDE_PRE=$(hook_cmd "$LOOP/hooks/hooks.json" '.hooks.PreToolUse[0].hooks[0].command')
CLAUDE_START=$(hook_cmd "$ENG/hooks/hooks.json" '.hooks.SessionStart[0].hooks[0].command')
ENG_SUBAGENT=$(hook_cmd "$ENG/hooks/hooks.json" '.hooks.SubagentStart[0].hooks[0].command')
CONCISE_START=$(hook_cmd "$CONCISE/hooks/hooks.json" '.hooks.SessionStart[0].hooks[0].command')
CONCISE_SUBAGENT=$(hook_cmd "$CONCISE/hooks/hooks.json" '.hooks.SubagentStart[0].hooks[0].command')
CURSOR_SHELL=$(hook_cmd "$LOOP/cursor/hooks.json" '.hooks.beforeShellExecution[0].command')
CURSOR_READ=$(hook_cmd "$LOOP/cursor/hooks.json" '.hooks.beforeReadFile[0].command')
CURSOR_PRE=$(hook_cmd "$LOOP/cursor/hooks.json" '.hooks.preToolUse[0].command')
CURSOR_MCP=$(hook_cmd "$LOOP/cursor/hooks.json" '.hooks.beforeMCPExecution[0].command')
COPILOT_START=$(hook_cmd "$ENG/com.github.copilot/hooks/hooks.json" '.hooks.sessionStart[0].bash')

# run <dir> <command> <payload> [env...]: runs one hook command as the agent
# would, from <dir>, with the payload on stdin. Keeps stdout and stderr and
# prints the exit code.
run() {
  local dir=$1 cmd=$2 input=$3
  shift 3
  (cd "$dir" && printf '%s' "$input" | env "$@" bash -c "$cmd" >"$T/out" 2>"$T/err")
  echo $?
}
# Claude Code and Codex: exit 2 with the reason on stderr refuses.
claude_answer() {
  local code=$1
  case "$code" in
    0) if [ -s "$T/out" ]; then echo "allowed, but printed $(head -c 80 "$T/out")"; else echo allowed; fi ;;
    2) echo "refused: $(grep -m1 '^- ' "$T/err" | sed 's/^- //')" ;;
    *) echo "exit $code" ;;
  esac
}
# Cursor: a permission in JSON on stdout, and exit 2 on a refusal.
cursor_answer() {
  local code=$1 perm
  perm=$(jq -r '.permission // "none"' "$T/out" 2>/dev/null || echo unreadable)
  case "$code:$perm" in
    0:allow) echo allowed ;;
    2:deny) echo "refused: $(jq -r '.agent_message' "$T/out" | grep -m1 '^- ' | sed 's/^- //')" ;;
    *) echo "exit $code, permission $perm" ;;
  esac
}

GATE_WHY="It approves or gates the loop's PRs, so only the human changes it."
DECIDER_WHY="Only the decider answers a decision. Ask them to answer it in the tracker, naming its display ID, and carry on with what it doesn't block (DECISIONS.md: Raising it)."

# --- Claude Code -------------------------------------------------------------------
C="CLAUDE_PLUGIN_ROOT=$LOOP"
expect "Claude Code: Bash push to main" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-bash-push-main)" "$C")")" "refused: Push to main. Merge through a PR."
expect "Claude Code: Bash ls" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-bash-ls)" "$C")")" allowed
expect "Claude Code: Read .env" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-read-env)" "$C")")" "refused: Credential file: $REPO/.env."
expect "Claude Code: Write the review gate workflow" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-write-gate-workflow)" "$C")")" "refused: Gate workflow: $REPO/.github/workflows/loop-review.yml. $GATE_WHY"
expect "Claude Code: an MCP search" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-mcp-search)" "$C")")" allowed
expect "Claude Code: an MCP answer to a decision" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-mcp-answer-decision)" "$C")")" "refused: $DECIDER_WHY"

# --- Codex, which reads the same hooks.json and sets CLAUDE_PLUGIN_ROOT too ----------------
X="CLAUDE_PLUGIN_ROOT=$LOOP"
expect "Codex: Bash push to main" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-bash-push-main)" "$X" "PLUGIN_ROOT=$LOOP")")" "refused: Push to main. Merge through a PR."
expect "Codex: Bash ls" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-bash-ls)" "$X" "PLUGIN_ROOT=$LOOP")")" allowed
expect "Codex: apply_patch to the review gate workflow" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-apply-patch-gate-workflow)" "$X" "PLUGIN_ROOT=$LOOP")")" "refused: Gate workflow: .github/workflows/loop-review.yml. $GATE_WHY"
expect "Codex: an MCP answer to a decision" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-mcp-answer-decision)" "$X" "PLUGIN_ROOT=$LOOP")")" "refused: $DECIDER_WHY"

# --- Cursor ---------------------------------------------------------------------------
K="CURSOR_PLUGIN_ROOT=$LOOP"
expect "Cursor: beforeShellExecution push to main" "$(cursor_answer "$(run "$REPO" "$CURSOR_SHELL" "$(payload cursor-shell-push-main)" "$K")")" "refused: Push to main. Merge through a PR."
expect "Cursor: beforeShellExecution ls" "$(cursor_answer "$(run "$REPO" "$CURSOR_SHELL" "$(payload cursor-shell-ls)" "$K")")" allowed
expect "Cursor: beforeReadFile .env" "$(cursor_answer "$(run "$REPO" "$CURSOR_READ" "$(payload cursor-read-env)" "$K")")" "refused: Credential file: $REPO/.env."
expect "Cursor: beforeMCPExecution with string input" "$(cursor_answer "$(run "$REPO" "$CURSOR_MCP" "$(payload cursor-mcp-search)" "$K")")" allowed
expect "Cursor: beforeMCPExecution answer to a decision" "$(cursor_answer "$(run "$REPO" "$CURSOR_MCP" "$(payload cursor-mcp-answer-decision)" "$K")")" "refused: $DECIDER_WHY"
expect "Cursor: preToolUse Shell push to main" "$(cursor_answer "$(run "$REPO" "$CURSOR_PRE" "$(payload cursor-pretool-shell-push-main)" "$K")")" "refused: Push to main. Merge through a PR."
bom=$(printf '\357\273\277%s' "$(payload cursor-shell-push-main)")
expect "Cursor: a byte-order mark before the JSON" "$(cursor_answer "$(run "$REPO" "$CURSOR_SHELL" "$bom" "$K")")" "refused: Push to main. Merge through a PR."

# Cursor can send an empty cwd and leave the folder only in workspace_roots,
# and cursor-agent does the same for Claude Code hooks it imports. The hook is
# started outside the repository here, so it finds the loop only through
# workspace_roots.
expect "Cursor: an empty cwd, with the repo only in workspace_roots" \
  "$(cursor_answer "$(run "$ELSEWHERE" "$CURSOR_SHELL" "$(payload cursor-shell-push-main-empty-cwd)" "$K")")" \
  "refused: Push to main. Merge through a PR."
expect "cursor-agent: an imported Claude Code hook with an empty cwd" \
  "$(claude_answer "$(run "$ELSEWHERE" "$CLAUDE_PRE" "$(payload cursor-agent-imported-claude-hook-push-main)" "CLAUDE_PLUGIN_ROOT=$LOOP")")" \
  "refused: Push to main. Merge through a PR."

# A session that names its run with AGENT_LOOP_RUN_DIR, started outside the
# repository with an empty cwd. The hook keeps its own folder, so it checks the
# push again from each workspace root or project folder inside a git repo. The
# repository here has an origin and no loop marker, and the loop branch
# changes another CI system, which a push from inside the repo is refused for.
ORIGIN="$T/origin.git"
RUNREPO="$T/run repo"
git init -q --bare -b main "$ORIGIN"
git -C "$REPO" push -q "$ORIGIN" HEAD:main
git clone -q "$ORIGIN" "$RUNREPO"
git -C "$RUNREPO" checkout -q -b loop/goal/task-1
printf 'test: {script: make}\n' > "$RUNREPO/.gitlab-ci.yml"
git -C "$RUNREPO" add .gitlab-ci.yml
git -C "$RUNREPO" -c user.name=t -c user.email=t@example.com commit -q -m "ci: gitlab"
mkdir -p "$RUNREPO/.git/loop/runs/goal"
printf '# Goal: test\n' > "$RUNREPO/.git/loop/runs/goal/GOAL.md"
R="AGENT_LOOP_RUN_DIR=$RUNREPO/.git/loop/runs/goal"
CI_WHY="refused: The push changes .gitlab-ci.yml, another CI system's config. Only the human changes it."
cursor_run=$(payload cursor-shell-push-main-empty-cwd | jq -c --arg r "$RUNREPO" '.workspace_roots = [$r] | .command = "git push -u origin loop/goal/task-1"')
expect "Cursor: AGENT_LOOP_RUN_DIR, an empty cwd, the repo only in workspace_roots" \
  "$(cursor_answer "$(run "$ELSEWHERE" "$CURSOR_SHELL" "$cursor_run" "$K" "$R")")" "$CI_WHY"
claude_run=$(payload claude-bash-push-main | jq -c '.cwd = "" | .tool_input.command = "git push -u origin loop/goal/task-1"')
expect "Claude Code: AGENT_LOOP_RUN_DIR, an empty cwd, the repo in CLAUDE_PROJECT_DIR" \
  "$(claude_answer "$(run "$ELSEWHERE" "$CLAUDE_PRE" "$claude_run" "$C" "$R" "CLAUDE_PROJECT_DIR=$RUNREPO")")" "$CI_WHY"

# --- Session start: the engineering pointer --------------------------------------------
pointer_ok() { # <jq path to the context>: "pointer" when it parses and names the installed index
  local text
  text=$(jq -r "$1" "$T/out" 2>/dev/null) || { echo "not JSON: $(head -c 80 "$T/out")"; return; }
  case "$text" in *"$ENG/skills/engineering/SKILL.md"*) echo pointer ;; *) echo "no pointer: $text" ;; esac
}
code=$(run "$REPO" "$CLAUDE_START" "$(payload claude-session-start)" "CLAUDE_PLUGIN_ROOT=$ENG")
expect "Claude Code: SessionStart prints the pointer" "$code $(pointer_ok '.hookSpecificOutput | select(.hookEventName == "SessionStart") | .additionalContext')" "0 pointer"
code=$(run "$REPO" "$CLAUDE_START" "$(payload codex-session-start)" "CLAUDE_PLUGIN_ROOT=$ENG" "PLUGIN_ROOT=$ENG")
expect "Codex: SessionStart prints the pointer" "$code $(pointer_ok '.hookSpecificOutput | select(.hookEventName == "SessionStart") | .additionalContext')" "0 pointer"
code=$(run "$REPO" "$ENG_SUBAGENT" "$(payload codex-subagent-start)" "CLAUDE_PLUGIN_ROOT=$ENG" "PLUGIN_ROOT=$ENG")
expect "Codex: SubagentStart prints the pointer" "$code $(pointer_ok '.hookSpecificOutput | select(.hookEventName == "SubagentStart") | .additionalContext')" "0 pointer"
code=$(run "$REPO" "$COPILOT_START" "$(payload copilot-session-start)" "PLUGIN_ROOT=$ENG")
expect "Copilot CLI: sessionStart prints the pointer" "$code $(pointer_ok '.additionalContext')" "0 pointer"
code=$(run "$REPO" "$COPILOT_START" "$(payload copilot-vscode-session-start)" "PLUGIN_ROOT=$ENG")
expect "Copilot in VS Code: SessionStart prints the pointer" "$code $(pointer_ok '.additionalContext')" "0 pointer"
code=$(run "$REPO" "$COPILOT_START" "$(payload copilot-session-start)")
expect "Copilot CLI: with no plugin root it answers {}" "$code $(cat "$T/out")" "0 {}"

# --- Session and subagent start: concise's ruleset --------------------------------------
# Codex adds a SessionStart or SubagentStart hook's plain stdout to the
# session's developer context, so the ruleset goes out as it is written.
# Claude Code reads the same hooks.json but gets the rules from the output
# style, and sets no PLUGIN_ROOT; the Copilot CLI sets PLUGIN_ROOT but not
# CLAUDE_PLUGIN_ROOT. The hook prints only where both are set, as in Codex.
rules_ok() { # "rules" when stdout is concise's ruleset, byte for byte
  if cmp -s "$T/out" "$CONCISE/skills/concise/rules.md"; then echo rules
  elif [ -s "$T/out" ]; then echo "printed $(head -c 80 "$T/out")"
  else echo nothing; fi
}
code=$(run "$REPO" "$CONCISE_START" "$(payload codex-session-start)" "CLAUDE_PLUGIN_ROOT=$CONCISE" "PLUGIN_ROOT=$CONCISE")
expect "Codex: SessionStart loads the concise ruleset" "$code $(rules_ok)" "0 rules"
code=$(run "$REPO" "$CONCISE_SUBAGENT" "$(payload codex-subagent-start)" "CLAUDE_PLUGIN_ROOT=$CONCISE" "PLUGIN_ROOT=$CONCISE")
expect "Codex: SubagentStart loads the concise ruleset" "$code $(rules_ok)" "0 rules"
code=$(run "$REPO" "$CONCISE_START" "$(payload claude-session-start)" "CLAUDE_PLUGIN_ROOT=$CONCISE")
expect "Claude Code: SessionStart leaves concise to the output style" "$code $(rules_ok)" "0 nothing"
code=$(run "$REPO" "$CONCISE_START" "$(payload copilot-session-start)" "PLUGIN_ROOT=$CONCISE")
expect "Copilot CLI: sessionStart leaves concise out" "$code $(rules_ok)" "0 nothing"
size=$(wc -c < "$CONCISE/skills/concise/rules.md" | tr -d ' ')
# Codex cuts each hook's model-visible output at about 2,500 tokens. At about
# four bytes a token, 9,000 bytes stays under it with room to spare.
expect "concise's ruleset fits Codex's hook output limit" "$([ "$size" -le 9000 ] && echo fits || echo "$size bytes")" fits

summary
