#!/usr/bin/env bash
# Tells the run's parent its context size once it passes the parent context
# limit, which some harnesses don't show it (LOOP.md, "Keeping your context
# small"). A PostToolUse hook: reads the hook's JSON on stdin and, past the
# limit, adds one note for the agent, then again only after each further 25k.
#
# It only reports: it never blocks a step and always exits 0. Subagents are
# skipped, since their hook input names the parent's transcript. With no active
# run, no jq or no transcript it does nothing.
# Needs: git, jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

al_has_jq || exit 0
al_read_input
[ -z "$(al_json '.agent_id')" ] || exit 0
al_find_run_dir "$(al_cwd)" || exit 0

transcript=$(al_json '.transcript_path')
session=$(al_json '.session_id' | tr -cd 'A-Za-z0-9_-')
[ -f "$transcript" ] && [ -n "$session" ] || exit 0

# "250k tokens" in GOAL.md; LOOP.md reads a limit under 150k as 150k.
limit=$(al_setting "Parent context limit" "250k" | sed -nE 's/^([0-9]+)k.*/\1/p')
limit=${limit:-250}
[ "$limit" -ge 150 ] || limit=150

size=$(tail -n 200 "$transcript" | jq -Rr 'fromjson?
  | select(.type == "assistant" and (.isSidechain | not)) | .message.usage // empty
  | ((.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)) / 1000 | floor
' 2>/dev/null | tail -n 1)
[ -n "$size" ] && [ "$size" -ge "$limit" ] || exit 0

step=$(( (size - limit) / 25 ))
marker="$AL_RUN_DIR/work/context-$session"
last=$(cat "$marker" 2>/dev/null)
[ -z "$last" ] || [ "$step" -gt "$last" ] || exit 0
mkdir -p "$AL_RUN_DIR/work" 2>/dev/null && printf '%s\n' "$step" > "$marker" || exit 0

jq -cn --arg note "agent-loop: this session's context is ${size}k tokens, past the parent context limit of ${limit}k. If you are the loop's parent, follow \"Restart past the context limit\" in LOOP.md." \
  '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $note}}'
exit 0
