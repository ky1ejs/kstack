#!/usr/bin/env bash
# Hands a loop run's data to the command named in AGENT_LOOP_RUN_EXPORT, so
# runs can be compared later (LOOP.md: Run data). The run's own files stay in
# the run folder, which is never committed; the command decides what else to
# collect, where it goes and how it is protected.
#
# The parent runs it at every stop:  run-export.sh --reason <stop reason>
# A session-end hook runs it with --hook and the hook's JSON on stdin, which
# may name the session and its transcript. A session-end hook gets little time
# (Claude Code gives a plugin's 1.5 seconds), so --hook starts the export in
# the background and returns at once; its output goes to <run-dir>/work/export.log.
#
# With no active run it does nothing. It records an "export" event in the
# run's event log either way. With AGENT_LOOP_RUN_EXPORT unset, it says so and
# exports nothing. Otherwise it runs that command with sh -c and these set:
#   AGENT_LOOP_RUN_ID       the run's id (lib.sh: al_run_id)
#   AGENT_LOOP_RUN_DIR      the run folder: GOAL.md, run-id, events.jsonl, work/
#   AGENT_LOOP_REPO_DIR     the top folder of the repo the run works in
#   AGENT_LOOP_REPO_URL     the origin remote's URL, with any user or token removed
#   AGENT_LOOP_REASON       the stop reason, or session-end
#   AGENT_LOOP_SESSION_ID   the agent's session id, where the hook names one
#   AGENT_LOOP_TRANSCRIPT   the session transcript's path, where the hook names one
#   AGENT_LOOP_HARNESS      this harness's version
# The command gets AGENT_LOOP_RUN_EXPORT_TIMEOUT seconds (default 90), then is
# killed and counts as failed. Once a done stop's export has run and a session
# has ended after it, the hook exports no more sessions from this clone.
# The same run can be exported more than once (each stop, each session end),
# so the command should overwrite what it sent before for the same run and
# session rather than add a copy.
#
# A transcript holds whatever the agent read, secrets included: send it only
# somewhere private, and encrypted (README: Run data).
#
# Exit 0 when the export ran or none is set up, or with no run; 1 when the
# command failed (its last lines go to stderr); 64 on a usage error. It never
# blocks a step: the hook ignores its exit code.
# Needs: git; jq for the hook's input and the event log.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

MODE=parent
REASON=""
while [ $# -gt 0 ]; do
  case "$1" in
    --hook) MODE=hook ;;
    --detached) MODE=detached ;;
    --reason)
      [ $# -ge 2 ] || { echo "run-export: --reason needs a value" >&2; exit 64; }
      REASON=$2
      shift ;;
    *) echo "usage: run-export.sh [--reason <stop reason>] | --hook" >&2; exit 64 ;;
  esac
  shift
done

if [ "$MODE" = hook ]; then
  al_read_input
  CWD=$(al_cwd)
  al_find_run_dir "$CWD" || exit 0
  if al_has_jq; then
    AGENT_LOOP_SESSION_ID=$(al_json '.session_id')
    AGENT_LOOP_TRANSCRIPT=$(al_json '.transcript_path')
  fi
  export AGENT_LOOP_SESSION_ID="${AGENT_LOOP_SESSION_ID:-}" AGENT_LOOP_TRANSCRIPT="${AGENT_LOOP_TRANSCRIPT:-}"
  export AGENT_LOOP_EXPORT_CWD="$CWD"
  [ -n "${AGENT_LOOP_RUN_EXPORT:-}" ] || { al_event export reason session-end result "not set up"; exit 0; }
  # The marker stays after a done stop until the human removes it, so later
  # sessions in this clone aren't the run's. Export the session that made the
  # done stop, then no more.
  if al_has_jq && [ -s "$AL_RUN_DIR/events.jsonl" ] && jq -e -s --arg run "$(al_run_id)" '
      [.[] | select(.event == "export" and .run_id == $run)] as $ex
      | ([$ex | to_entries[] | select(.value.reason == "done") | .key] | last) as $d
      | $d != null and ([$ex[$d + 1:][] | select(.reason == "session-end")] | length) > 0
    ' "$AL_RUN_DIR/events.jsonl" >/dev/null 2>&1; then
    exit 0
  fi
  mkdir -p "$AL_RUN_DIR/work" 2>/dev/null || exit 0
  # The run folder, not the marker, names the run for the detached copy, so a
  # marker removed meanwhile can't send it to another run.
  # Logged before it starts, so a session ending while it runs sees it.
  al_event export reason session-end result started session "$AGENT_LOOP_SESSION_ID"
  # Out of the hook's process group where setsid exists (Linux), and deaf to
  # the signals a closing session sends either way (macOS has no setsid).
  if command -v setsid >/dev/null 2>&1; then
    AGENT_LOOP_RUN_DIR=$AL_RUN_DIR setsid nohup "$0" --detached --reason session-end \
      </dev/null >>"$AL_RUN_DIR/work/export.log" 2>&1 &
  else
    (
      trap '' HUP INT TERM
      AGENT_LOOP_RUN_DIR=$AL_RUN_DIR exec nohup "$0" --detached --reason session-end
    ) </dev/null >>"$AL_RUN_DIR/work/export.log" 2>&1 &
  fi
  exit 0
fi

CWD=${AGENT_LOOP_EXPORT_CWD:-$PWD}
al_find_run_dir "$CWD" || exit 0
[ -d "$AL_RUN_DIR" ] || exit 0
# work/ is the run's scratch folder; the command may write there.
mkdir -p "$AL_RUN_DIR/work" 2>/dev/null
[ -n "$REASON" ] || REASON=manual

if [ -z "${AGENT_LOOP_RUN_EXPORT:-}" ]; then
  al_event export reason "$REASON" result "not set up"
  echo "Run data: no export set up (AGENT_LOOP_RUN_EXPORT is empty), so it stays in $AL_RUN_DIR."
  exit 0
fi

AGENT_LOOP_RUN_ID=$(al_run_id)
REPO_DIR=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || REPO_DIR=""
REPO_URL=$(git -C "$CWD" remote get-url origin 2>/dev/null | sed -E 's#^([a-z][a-z0-9+.-]*://)[^/@]*@#\1#') || REPO_URL=""
export AGENT_LOOP_RUN_ID
export AGENT_LOOP_RUN_DIR="$AL_RUN_DIR"
export AGENT_LOOP_REPO_DIR="$REPO_DIR"
export AGENT_LOOP_REPO_URL="$REPO_URL"
export AGENT_LOOP_REASON="$REASON"
export AGENT_LOOP_SESSION_ID="${AGENT_LOOP_SESSION_ID:-}"
export AGENT_LOOP_TRANSCRIPT="${AGENT_LOOP_TRANSCRIPT:-}"
AGENT_LOOP_HARNESS=$(al_version)
export AGENT_LOOP_HARNESS

[ "$MODE" = detached ] && echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) export of $AGENT_LOOP_RUN_ID (session ${AGENT_LOOP_SESSION_ID:-unknown})"
# A hung command never holds up the stop: it gets AGENT_LOOP_RUN_EXPORT_TIMEOUT
# seconds (default 90, under a shell tool's usual 2-minute limit), then its
# whole process group gets TERM and, 5 seconds later, KILL, which a command
# that ignores TERM can't (the detached copy on macOS ignores it). It then
# counts as failed (exit 124).
limit=${AGENT_LOOP_RUN_EXPORT_TIMEOUT:-90}
case "$limit" in ''|*[!0-9]*) limit=90 ;; esac
log=$(mktemp "${TMPDIR:-/tmp}/run-export.XXXXXX") || log=/dev/null
# Job control gives the command a process group of its own, so the time limit
# reaches everything it started.
set -m
sh -c "$AGENT_LOOP_RUN_EXPORT" </dev/null >"$log" 2>&1 &
pid=$!
set +m
waited=0
while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt "$limit" ]; do
  sleep 1
  waited=$((waited + 1))
done
if kill -0 "$pid" 2>/dev/null; then
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
  n=0
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 5 ]; do sleep 1; n=$((n + 1)); done
  kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  rc=124
  echo "timed out after ${limit}s" >>"$log"
else
  wait "$pid"
  rc=$?
fi
out=$(cat "$log" 2>/dev/null)
[ "$log" = /dev/null ] || rm -f "$log"
if [ "$rc" = 0 ]; then
  al_event export reason "$REASON" result exported session "$AGENT_LOOP_SESSION_ID"
  [ -z "$out" ] || printf '%s\n' "$out" | tail -n 5
  echo "Run data: exported run $AGENT_LOOP_RUN_ID."
  exit 0
fi
al_event export reason "$REASON" result "failed ($rc)" session "$AGENT_LOOP_SESSION_ID" output "$(printf '%s\n' "$out" | tail -n 5)"
{
  echo "Run data: the export of run $AGENT_LOOP_RUN_ID failed (exit $rc). Its last lines:"
  printf '%s\n' "$out" | tail -n 5 | sed 's/^/  /'
} >&2
exit 1
