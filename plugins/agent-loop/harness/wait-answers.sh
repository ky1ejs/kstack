#!/usr/bin/env bash
# Waits until the check for answers shows something new, prints it and exits
# (LOOP.md, "Checking for answers"). The parent runs it in the background where
# its harness wakes it when a background command ends, and where the tracker
# guide names a command-line read for the check: the script makes the read on
# its own interval, so a read that finds nothing costs the parent no turn, and
# the parent wakes only when the answers change or the time runs out.
#
# The read command is the check the tracker guide names, run as given after
# `--`. --seen is what that read printed at the parent's last check (or what
# the guide says means nothing to read, such as `[]`): the script exits as soon
# as a read holds an entry --seen lacks. An entry that drops out (a decision a
# round marked read) or a change of layout doesn't wake the parent: where jq is
# installed and both sides are JSON arrays, entries are compared as JSON values,
# so spacing and key order don't count; otherwise each non-empty line is an
# entry. An empty --seen counts as `[]` against a JSON read. A read that fails
# (exits non-zero) is tried again on the next interval, twice.
#
# An entry --seen holds never wakes the parent, so a decision reopened and then
# closed again the same way only reads as new where the read prints its close
# time (the GitHub Issues read prints closedAt); otherwise the parent restarts
# the wait with a fresh --seen after a round reopens a decision (LOOP.md).
#
# Prints, on a change: `answers changed after <minutes>m`, then the read's
# output as it printed it. On the time running out: `answers unchanged after
# <minutes>m`.
# Exit 0 on a change, 3 when the time ran out first, 2 when the read fails
# three times in a row (its error goes to stderr), 64 on a usage error.
#
# Usage: wait-answers.sh --seen <text> -- <read command> [args...]
# AGENT_LOOP_ANSWERS_INTERVAL: seconds between reads (default 60).
# AGENT_LOOP_ANSWERS_TIMEOUT: seconds to wait in all (default 1800, so the
# parent wakes well inside the hour its cached context lasts).

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

usage() {
  echo "usage: wait-answers.sh --seen <text> -- <read command> [args...]" >&2
  exit 64
}

SEEN=""
have_seen=0
while [ $# -gt 0 ]; do
  case "$1" in
    --seen) [ $# -ge 2 ] || usage; SEEN=$2; have_seen=1; shift 2 ;;
    --seen=*) SEEN=${1#--seen=}; have_seen=1; shift ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
[ "$have_seen" = 1 ] && [ $# -gt 0 ] || usage

INTERVAL=${AGENT_LOOP_ANSWERS_INTERVAL:-60}
TIMEOUT=${AGENT_LOOP_ANSWERS_TIMEOUT:-1800}
case "$INTERVAL$TIMEOUT" in
  *[!0-9]*) echo "wait-answers: AGENT_LOOP_ANSWERS_INTERVAL and AGENT_LOOP_ANSWERS_TIMEOUT take whole seconds" >&2; exit 64 ;;
esac
# has_new <output>: succeeds when the output holds an entry $SEEN lacks.
has_new() {
  local result=1
  if command -v jq >/dev/null 2>&1; then
    # exit 0: new entry, 1: none, anything else: not two JSON arrays.
    jq -n -e --argjson a "$1" --argjson b "${SEEN:-[]}" '
      if ($a | type) == "array" and ($b | type) == "array"
      then [$a[] | . as $x | select($b | any(. == $x) | not)] | length > 0
      else error("not arrays") end' >/dev/null 2>&1
    result=$?
    [ "$result" -le 1 ] && return "$result"
  fi
  # Through the environment, since awk -v would read backslashes as escapes.
  printf '%s\n' "$1" | WAIT_ANSWERS_SEEN=$SEEN awk '
    BEGIN { n = split(ENVIRON["WAIT_ANSWERS_SEEN"], s, "\n"); for (i = 1; i <= n; i++) known[s[i]] = 1 }
    $0 != "" && !($0 in known) { found = 1; exit }
    END { exit !found }'
}

al_find_run_dir "$PWD" || true
err_file=$(mktemp "${TMPDIR:-/tmp}/wait-answers.XXXXXX") || exit 2
trap 'rm -f "$err_file"' EXIT

start=$(date +%s)
# finish <exit code> <result>: prints the result line, records it in the run's
# event log with the minutes waited, and exits.
finish() {
  local minutes=$((($(date +%s) - start) / 60))
  echo "answers $2 after ${minutes}m"
  al_event answer_wait result "$2" minutes "$minutes"
  exit "$1"
}

read_fails=0
while :; do
  if out=$("$@" 2>"$err_file"); then
    read_fails=0
    if has_new "$out"; then
      minutes=$((($(date +%s) - start) / 60))
      echo "answers changed after ${minutes}m"
      printf '%s\n' "$out"
      al_event answer_wait result changed minutes "$minutes"
      exit 0
    fi
  else
    read_fails=$((read_fails + 1))
    if [ "$read_fails" -ge 3 ]; then
      printf 'wait-answers: the read failed three times in a row: %s\n' "$(head -c 2000 "$err_file")" >&2
      al_event answer_wait result "read failed" minutes "$((($(date +%s) - start) / 60))"
      exit 2
    fi
  fi
  now=$(date +%s)
  # Stop when the next read would start at or past the time.
  if [ $((now - start + INTERVAL)) -ge "$TIMEOUT" ]; then
    finish 3 unchanged
  fi
  sleep "$INTERVAL"
done
