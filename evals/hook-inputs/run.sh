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
#   Codex        https://developers.openai.com/codex/hooks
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
cp -R "$REPO_ROOT/plugins/agent-loop" "$REPO_ROOT/plugins/engineering" "$PLUGINS/"
LOOP="$PLUGINS/agent-loop"
ENG="$PLUGINS/engineering"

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

# --- Claude Code -------------------------------------------------------------------
C="CLAUDE_PLUGIN_ROOT=$LOOP"
expect "Claude Code: Bash push to main" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-bash-push-main)" "$C")")" "refused: Push to main. Merge through a PR."
expect "Claude Code: Bash ls" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-bash-ls)" "$C")")" allowed
expect "Claude Code: Read .env" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-read-env)" "$C")")" "refused: Credential file: $REPO/.env."
expect "Claude Code: Write the review gate workflow" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-write-gate-workflow)" "$C")")" "refused: Gate workflow: $REPO/.github/workflows/loop-review.yml. $GATE_WHY"
expect "Claude Code: an MCP search" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload claude-mcp-search)" "$C")")" allowed

# --- Codex, which reads the same hooks.json and sets CLAUDE_PLUGIN_ROOT too ----------------
X="CLAUDE_PLUGIN_ROOT=$LOOP"
expect "Codex: Bash push to main" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-bash-push-main)" "$X" "PLUGIN_ROOT=$LOOP")")" "refused: Push to main. Merge through a PR."
expect "Codex: Bash ls" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-bash-ls)" "$X" "PLUGIN_ROOT=$LOOP")")" allowed
expect "Codex: apply_patch to the review gate workflow" "$(claude_answer "$(run "$REPO" "$CLAUDE_PRE" "$(payload codex-apply-patch-gate-workflow)" "$X" "PLUGIN_ROOT=$LOOP")")" "refused: Gate workflow: .github/workflows/loop-review.yml. $GATE_WHY"

# --- Cursor ---------------------------------------------------------------------------
K="CURSOR_PLUGIN_ROOT=$LOOP"
expect "Cursor: beforeShellExecution push to main" "$(cursor_answer "$(run "$REPO" "$CURSOR_SHELL" "$(payload cursor-shell-push-main)" "$K")")" "refused: Push to main. Merge through a PR."
expect "Cursor: beforeShellExecution ls" "$(cursor_answer "$(run "$REPO" "$CURSOR_SHELL" "$(payload cursor-shell-ls)" "$K")")" allowed
expect "Cursor: beforeReadFile .env" "$(cursor_answer "$(run "$REPO" "$CURSOR_READ" "$(payload cursor-read-env)" "$K")")" "refused: Credential file: $REPO/.env."
expect "Cursor: beforeMCPExecution with string input" "$(cursor_answer "$(run "$REPO" "$CURSOR_MCP" "$(payload cursor-mcp-search)" "$K")")" allowed
expect "Cursor: preToolUse Shell push to main" "$(cursor_answer "$(run "$REPO" "$CURSOR_PRE" "$(payload cursor-pretool-shell-push-main)" "$K")")" "refused: Push to main. Merge through a PR."
bom=$(printf '\357\273\277%s' "$(payload cursor-shell-push-main)")
expect "Cursor: a byte-order mark before the JSON" "$(cursor_answer "$(run "$REPO" "$CURSOR_SHELL" "$bom" "$K")")" "refused: Push to main. Merge through a PR."

# Cursor can send an empty cwd and leave the folder only in workspace_roots.
# hard-stops.sh then looks for the loop in its own working directory, so a
# hook started outside the repository finds no loop and allows the step.
known_gap "Cursor: an empty cwd, with the repo only in workspace_roots" \
  "$(cursor_answer "$(run "$ELSEWHERE" "$CURSOR_SHELL" "$(payload cursor-shell-push-main-empty-cwd)" "$K")")" \
  "refused: Push to main. Merge through a PR." "hard-stops.sh doesn't read workspace_roots"
known_gap "cursor-agent: an imported Claude Code hook with an empty cwd" \
  "$(claude_answer "$(run "$ELSEWHERE" "$CLAUDE_PRE" "$(payload cursor-agent-imported-claude-hook-push-main)" "CLAUDE_PLUGIN_ROOT=$LOOP")")" \
  "refused: Push to main. Merge through a PR." "hard-stops.sh doesn't read workspace_roots"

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
code=$(run "$REPO" "$COPILOT_START" "$(payload copilot-session-start)" "PLUGIN_ROOT=$ENG")
expect "Copilot CLI: sessionStart prints the pointer" "$code $(pointer_ok '.additionalContext')" "0 pointer"
code=$(run "$REPO" "$COPILOT_START" "$(payload copilot-vscode-session-start)" "PLUGIN_ROOT=$ENG")
expect "Copilot in VS Code: SessionStart prints the pointer" "$code $(pointer_ok '.additionalContext')" "0 pointer"
code=$(run "$REPO" "$COPILOT_START" "$(payload copilot-session-start)")
expect "Copilot CLI: with no plugin root it answers {}" "$code $(cat "$T/out")" "0 {}"

summary
