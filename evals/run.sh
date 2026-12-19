#!/usr/bin/env bash
# Runs every eval suite and fails if any fails. CI runs it when a pull request
# changes a file the evals read (see AGENTS.md).
#
#   evals/run.sh            all suites
#   evals/run.sh <suite>    one suite: merge-gate, review-rounds or hook-inputs
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
suites=${1:-"merge-gate review-rounds hook-inputs"}
failed=""
out=$(mktemp)
trap 'rm -f "$out"' EXIT
for s in $suites; do
  echo "== $s"
  # Only what isn't a pass is shown: failures, known gaps and the count.
  if "$HERE/$s/run.sh" >"$out" 2>&1; then code=0; else code=1; fi
  grep -v '^ok ' "$out"
  [ "$code" = 0 ] || failed="$failed $s"
  echo
done
if [ -n "$failed" ]; then
  echo "Failed:$failed"
  exit 1
fi
echo "All eval suites passed."
