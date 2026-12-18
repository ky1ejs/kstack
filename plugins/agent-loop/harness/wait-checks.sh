#!/usr/bin/env bash
# Waits until one PR's CI has finished on its head commit, prints one line and
# exits (LOOP.md step 5). The parent runs it in the background where its
# harness wakes it when a background command ends, so that no agent polls CI
# with sleep loops or a watch command: an agent's cached context expires while
# it waits, and its next step pays to read it all again.
#
# CI here means the PR's checks other than the loop-review status and the
# loop-review-verdict job that sets it, which only mirror the review (LOOP.md:
# "CI"). It follows the PR's head: a push while it waits makes it wait for the
# new head's checks.
#
# It stops as soon as one check has failed, since the PR then needs an author
# whatever the rest say, and otherwise when every check has finished. With no
# CI check on the head, it waits for one to appear until the time runs out.
#
# Prints one line:
#   checks <pr> <head> passed <n>
#   checks <pr> <head> failed <n>: <failed check>[, <failed check>...]
#   checks <pr> <head> waiting <n> running|none after <minutes>m
# Exit 0 when every check passed, 1 when one failed, 3 when the time ran out
# first, 2 when the PR can't be read (the reason goes to stderr).
#
# Usage: wait-checks.sh <pr> [repo-dir] [owner/repo]
# AGENT_LOOP_CHECKS_INTERVAL: seconds between reads (default 30).
# AGENT_LOOP_CHECKS_TIMEOUT: seconds to wait in all (default 3600).
# Needs: gh, signed in; jq.

set -u

PR=${1:-}
DIR=${2:-$PWD}
REPO_ARG=${3:-}
INTERVAL=${AGENT_LOOP_CHECKS_INTERVAL:-30}
TIMEOUT=${AGENT_LOOP_CHECKS_TIMEOUT:-3600}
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

pr_args=("$PR")
[ -z "$REPO_ARG" ] || pr_args+=(--repo "$REPO_ARG")

start=$(date +%s)
while :; do
  if ! info=$(gh pr view "${pr_args[@]}" --json headRefOid,statusCheckRollup 2>&1); then
    printf 'wait-checks: couldn'\''t read PR %s: %s\n' "$PR" "$info" >&2
    exit 2
  fi
  # One line per CI check: its name and its state, a conclusion once it has one.
  if ! read_out=$(printf '%s' "$info" | jq -r '
      "head\t\(.headRefOid // "")",
        ((.statusCheckRollup // [])[]
         | if .__typename == "StatusContext"
           then [.context, (.state // "PENDING")]
           else [.name, (if .status == "COMPLETED" then (.conclusion // "NEUTRAL") else (.status // "QUEUED") end)]
           end
         | select(.[0] != "loop-review" and .[0] != "loop-review-verdict")
         | "\(.[0])\t\(.[1])")' 2>&1); then
    printf 'wait-checks: couldn'\''t parse PR %s: %s\n' "$PR" "$read_out" >&2
    exit 2
  fi
  head=$(printf '%s\n' "$read_out" | awk -F'\t' '$1 == "head" && NR == 1 { print $2 }')
  checks=$(printf '%s\n' "$read_out" | sed 1d)
  total=0
  running=0
  failed=""
  while IFS="$(printf '\t')" read -r name state; do
    [ -n "$name" ] || continue
    total=$((total + 1))
    case "$state" in
      SUCCESS|NEUTRAL|SKIPPED) ;;
      # Still to finish: queued, in progress, waiting, requested or pending.
      QUEUED|IN_PROGRESS|WAITING|REQUESTED|PENDING|EXPECTED) running=$((running + 1)) ;;
      *) failed="$failed${failed:+, }$name" ;;
    esac
  done <<CHECKS_EOF
$checks
CHECKS_EOF

  if [ -n "$failed" ]; then
    echo "checks $PR $head failed $total: $failed"
    exit 1
  fi
  if [ "$total" -gt 0 ] && [ "$running" = 0 ]; then
    echo "checks $PR $head passed $total"
    exit 0
  fi
  now=$(date +%s)
  if [ $((now - start + INTERVAL)) -gt "$TIMEOUT" ]; then
    if [ "$total" = 0 ]; then left=none; else left="$running running"; fi
    echo "checks $PR $head waiting $total $left after $(((now - start) / 60))m"
    exit 3
  fi
  sleep "$INTERVAL"
done
