#!/usr/bin/env bash
# Tests for affected.sh, the map from changed paths to test suites.
# Run from anywhere: .github/scripts/affected-test.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
pass=0
fail=0

# check <name> <changed paths, one per line> <suites that should run>
check() {
  local got
  got=$(printf '%s\n' "$2" | "$HERE/affected.sh" | sed -n 's/=true$//p' | tr '\n' ' ' | sed 's/ $//')
  if [ "$got" = "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: $1: want \"$3\", got \"$got\""
  fi
}

ALL="agent_loop orca_schema evals cold_review engineering pr_review_handler"

check "nothing changed" "" ""
check "docs only" "docs/decisions/0015-engineering-required-rules.md
README.md
AGENTS.md" ""
check "a cold-review change" "plugins/cold-review/skills/cold-review/build-review.sh" "evals cold_review"
check "a cold-review skill text change" "plugins/cold-review/skills/cold-review/SKILL.md" "evals cold_review"
check "an agent-loop change" "plugins/agent-loop/harness/hard-stops.sh" "agent_loop evals"
check "the Orca wait script" "plugins/agent-loop/skills/agent-loop/trackers/orca-wait-changes.sh" "agent_loop orca_schema evals"
check "the Orca schema copy" "tests/orca-schema/schema.graphql" "orca_schema"
check "the Node pin" "tests/orca-schema/.node-version" "$ALL"
check "an engineering change" "plugins/engineering/checks/check-actions-pinned.sh" "evals engineering"
check "a concise change" "plugins/concise/skills/concise/rules.md" "evals"
check "a pr-review-handler change" "plugins/pr-review-handler/skills/pr-review-handler/fetch-comments.sh" "pr_review_handler"
check "an evals change" "evals/lib/common.sh" "evals"
check "the reviewer model script" "scripts/reviewer-models.sh" "cold_review"
check "validate.sh" "scripts/validate.sh
scripts/tests/run.sh" ""
check "a plugin with no suite" "plugins/rebase-main/skills/rebase-main/SKILL.md" ""
check "a catalog" ".claude-plugin/marketplace.json" ""
check "the workflow" ".github/workflows/version-check.yml" "$ALL"
check "a CI script" ".github/scripts/check-versions.sh" "$ALL"
check "an unmapped path" "Makefile" "$ALL"
check "a new script beside validate.sh" "scripts/new.sh" "$ALL"
check "two plugins" "plugins/cold-review/tests/run.sh
plugins/pr-review-handler/tests/run.sh" "evals cold_review pr_review_handler"

got=$("$HERE/affected.sh" --all | sed -n 's/=true$//p' | tr '\n' ' ' | sed 's/ $//')
if [ "$got" = "$ALL" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: --all: got \"$got\""; fi

if "$HERE/affected.sh" --bogus >/dev/null 2>&1; then
  fail=$((fail + 1)); echo "FAIL: an unknown option should exit non-zero"
else
  pass=$((pass + 1))
fi

echo "affected.sh: $pass passed, $fail failed"
[ "$fail" = 0 ]
