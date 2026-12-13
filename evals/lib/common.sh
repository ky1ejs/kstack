# Shared by the eval suites. Source it; it sets pass, fail, expect and summary.
# shellcheck shell=bash

EVALS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REPO_ROOT=$(cd "$EVALS_DIR/.." && pwd)
# shellcheck disable=SC2034 # read by the suites that source this
HARNESS="$REPO_ROOT/plugins/agent-loop/harness"

pass=0
fail=0
# expect <name> <actual> <wanted>
expect() {
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1)); echo "ok   $1"
  else
    fail=$((fail + 1)); echo "FAIL $1: got '$2', wanted '$3'"
  fi
}
# known_gap <name> <actual> <wanted> <why>: a case the code gets wrong today,
# for a reason <why> names. It is reported but doesn't fail the run while the
# code still gets it wrong, and fails once the code gets it right, so the
# marker comes off in the PR that fixes it.
gaps=0
known_gap() {
  if [ "$2" = "$3" ]; then
    fail=$((fail + 1)); echo "FAIL $1: now right, so make it a plain expect ($4)"
  else
    gaps=$((gaps + 1)); echo "gap  $1: got '$2', wanted '$3' ($4)"
  fi
}
summary() {
  echo
  if [ "$gaps" -gt 0 ]; then
    echo "$pass passed, $fail failed, $gaps known gaps"
  else
    echo "$pass passed, $fail failed"
  fi
  [ "$fail" = 0 ]
}
