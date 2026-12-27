#!/usr/bin/env bash
# Prints which test suites a change affects, one name=true|false line per
# suite, for the Checks workflow's `changes` job. The engineering rules' CI
# rule (any-tech.md, CI) has a pull request run only the suites its change
# can reach, and a push to main run them all.
#
#   git diff --name-only --no-renames <base> HEAD | affected.sh
#   affected.sh --all
#
# Each suite lists the files it reads, its own plugin's and any shared ones.
# A change to CI (.github/), a toolchain pin or any path the map doesn't name
# runs every suite: a missed dependency then costs runner time, not a broken
# merge. The version check, validate.sh, shellcheck and the action pin check
# aren't here: they run on every pull request.

set -u

agent_loop=false   # plugins/agent-loop/harness/tests/run.sh
orca_schema=false  # tests/orca-schema: npm run check
evals=false        # evals/run.sh
cold_review=false  # plugins/cold-review/tests/run.sh
engineering=false  # plugins/engineering/tests/run.sh
pr_review_handler=false # plugins/pr-review-handler/tests/run.sh

all() {
  agent_loop=true; orca_schema=true; evals=true
  cold_review=true; engineering=true; pr_review_handler=true
}

case "${1:-}" in
  --all) all ;;
  "")
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      case "$f" in
        # CI itself: the workflows and their scripts, this map included.
        .github/*) all ;;
        # The one toolchain pin: the Orca check and the review gate's tests in
        # the engineering suite both run on this Node version.
        tests/orca-schema/.node-version) all ;;
        # The Orca check reads this script's query.
        plugins/agent-loop/skills/agent-loop/trackers/orca-wait-changes.sh)
          agent_loop=true; orca_schema=true; evals=true ;;
        # The evals run agent-loop's harness, cold-review's fetch script and the
        # hooks of agent-loop, engineering and concise.
        plugins/agent-loop/*) agent_loop=true; evals=true ;;
        plugins/cold-review/*) cold_review=true; evals=true ;;
        plugins/engineering/*) engineering=true; evals=true ;;
        plugins/concise/*) evals=true ;;
        plugins/pr-review-handler/*) pr_review_handler=true ;;
        # No suite of their own; the version check and validate.sh cover them.
        plugins/ios-engineer/*|plugins/rebase-main/*|plugins/spec-workflow/*) ;;
        tests/orca-schema/*) orca_schema=true ;;
        evals/*) evals=true ;;
        # cold-review's tests copy this script.
        scripts/reviewer-models.sh) cold_review=true ;;
        # The engineering tests run these scripts.
        scripts/template-repo.sh|scripts/pack-kstack.sh) engineering=true ;;
        # validate.sh and its tests run on every pull request.
        scripts/validate.sh|scripts/tests/*) ;;
        # Catalogs, checked by the version check and validate.sh.
        .claude-plugin/*|.agents/plugins/*|.cursor-plugin/*) ;;
        # Read by shellcheck alone, which runs on every pull request.
        .shellcheckrc) ;;
        # Documentation outside the plugins runs nothing.
        *.md|docs/*) ;;
        *) all ;;
      esac
    done
    ;;
  *) echo "Usage: affected.sh [--all] (changed paths on stdin)" >&2; exit 2 ;;
esac

echo "agent_loop=$agent_loop"
echo "orca_schema=$orca_schema"
echo "evals=$evals"
echo "cold_review=$cold_review"
echo "engineering=$engineering"
echo "pr_review_handler=$pr_review_handler"
