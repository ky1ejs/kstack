#!/usr/bin/env bash
# Waits until one PR's CI has finished on its head commit, prints one line and
# exits (LOOP.md step 5). The parent runs it in the background where its
# harness wakes it when a background command ends, so that no agent polls CI
# with sleep loops or a watch command: an agent's cached context expires while
# it waits, and its next step pays to read it all again.
#
# CI here means the PR's checks other than the loop-review status, the
# loop-review-verdict job that sets it and the loop-review-handback job, which
# only mirror the review (LOOP.md: "CI"). It follows the PR's head: a push while it waits makes it wait for the
# new head's checks.
#
# It stops as soon as one check has failed, since the PR then needs an author
# whatever the rest say. Otherwise it stops once every check has finished on
# two reads in a row, with the same head and the same checks: the repo host
# can list a job's check only when it is queued, such as one that waits on
# another job, so one read can show every check finished before the last ones
# appear. With no CI check on the head, it waits for one to appear until the
# time runs out. A read that fails is tried again on the next interval, twice.
#
# Prints one line:
#   checks <pr> <head> passed <checks>
#   checks <pr> <head> failed <failed>/<checks>: <failed check>[, <failed check>...]
#   checks <pr> <head> waiting <running>/<checks> running after <minutes>m
# Exit 0 when every check passed, 1 when one failed, 3 when the time ran out
# first, 2 when the PR can't be read three times in a row (the reason goes to
# stderr), 64 on a usage error.
#
# Usage: wait-checks.sh <pr> [repo-dir] [owner/repo]
# AGENT_LOOP_CHECKS_INTERVAL: seconds between reads (default 30).
# AGENT_LOOP_CHECKS_TIMEOUT: seconds to wait in all (default 1800, so the
# parent wakes well inside the hour its cached context lasts).
# Needs: gh, signed in; jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

PR=${1:-}
DIR=${2:-$PWD}
REPO_ARG=${3:-}
INTERVAL=${AGENT_LOOP_CHECKS_INTERVAL:-30}
TIMEOUT=${AGENT_LOOP_CHECKS_TIMEOUT:-1800}
if [ -z "$PR" ]; then
  echo "usage: wait-checks.sh <pr> [repo-dir] [owner/repo]" >&2
  exit 64
fi
case "$INTERVAL$TIMEOUT" in
  *[!0-9]*) echo "wait-checks: AGENT_LOOP_CHECKS_INTERVAL and AGENT_LOOP_CHECKS_TIMEOUT take whole seconds" >&2; exit 64 ;;
esac
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "wait-checks: $tool is not installed" >&2; exit 2; }
done
cd "$DIR" || exit 2
al_find_run_dir "$DIR" || true

# finish <exit code> <line>: prints the result line, records it in the run's
# event log with the minutes waited, and exits.
finish() {
  echo "$2"
  al_event ci_wait pr "$PR" result "$2" minutes "$((($(date +%s) - start) / 60))"
  exit "$1"
}

pr_args=("$PR")
[ -z "$REPO_ARG" ] || pr_args+=(--repo "$REPO_ARG")

start=$(date +%s)
read_fails=0
# The head and check names of the last read that showed every check finished.
last_done=""
while :; do
  if ! info=$(gh pr view "${pr_args[@]}" --json headRefOid,statusCheckRollup 2>&1); then
    read_fails=$((read_fails + 1))
    if [ "$read_fails" -ge 3 ]; then
      printf 'wait-checks: couldn'\''t read PR %s: %s\n' "$PR" "$info" >&2
      exit 2
    fi
    sleep "$INTERVAL"
    continue
  fi
  read_fails=0
  # One line per CI check: its name and its state, a conclusion once it has one.
  if ! read_out=$(printf '%s' "$info" | jq -r '
      "head\t\(.headRefOid // "")",
        ((.statusCheckRollup // [])[]
         | if .__typename == "StatusContext"
           then [.context, (.state // "PENDING")]
           else [.name, (if .status == "COMPLETED" then (.conclusion // "NEUTRAL") else (.status // "QUEUED") end)]
           end
         | select(.[0] != "loop-review" and .[0] != "loop-review-verdict" and .[0] != "loop-review-handback")
         | "\(.[0])\t\(.[1])")' 2>&1); then
    printf 'wait-checks: couldn'\''t parse PR %s: %s\n' "$PR" "$read_out" >&2
    exit 2
  fi
  head=$(printf '%s\n' "$read_out" | awk -F'\t' '$1 == "head" && NR == 1 { print $2 }')
  checks=$(printf '%s\n' "$read_out" | sed 1d)
  total=0
  running=0
  nfailed=0
  failed=""
  while IFS="$(printf '\t')" read -r name state; do
    [ -n "$name" ] || continue
    total=$((total + 1))
    case "$state" in
      SUCCESS|NEUTRAL|SKIPPED) ;;
      # Still to finish: queued, in progress, waiting, requested or pending.
      QUEUED|IN_PROGRESS|WAITING|REQUESTED|PENDING|EXPECTED) running=$((running + 1)) ;;
      *) nfailed=$((nfailed + 1)); failed="$failed${failed:+, }$name" ;;
    esac
  done <<CHECKS_EOF
$checks
CHECKS_EOF

  if [ -n "$failed" ]; then
    finish 1 "checks $PR $head failed $nfailed/$total: $failed"
  fi
  if [ "$total" -gt 0 ] && [ "$running" = 0 ]; then
    this_done="$head
$(printf '%s\n' "$checks" | cut -f1 | sort)"
    if [ "$this_done" = "$last_done" ]; then
      finish 0 "checks $PR $head passed $total"
    fi
    last_done=$this_done
  else
    last_done=""
  fi
  now=$(date +%s)
  # A first read with every check finished gets its second read, unless
  # that would run more than one interval past the time.
  if [ $((now - start + INTERVAL)) -gt "$TIMEOUT" ] \
    && { [ -z "$last_done" ] || [ $((now - start)) -gt $((TIMEOUT + INTERVAL)) ]; }; then
    finish 3 "checks $PR $head waiting $running/$total running after $(((now - start) / 60))m"
  fi
  sleep "$INTERVAL"
done
