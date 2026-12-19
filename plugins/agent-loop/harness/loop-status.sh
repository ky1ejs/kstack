#!/usr/bin/env bash
# Prints the repo host's side of the STATUS block (LOOP.md: Starting a run)
# from live data, and exits 0 when that side is done.
#
# Done here means: no open PR on a loop branch, and the main branch's latest
# commit has no running checks and no failed checks that hold merges among
# those that speak for its own code (lib.sh: al_main_check_runs,
# al_main_split). A failed report-only check, such as a release job, is
# printed apart and doesn't count against done: the loop raises a decision for
# it (LOOP.md: Watching main). The tracker's side (every task
# merged or cancelled by a decision, no decision open, none in flight) and
# the goal's "Done when" checks stay with the agent, which adds them to the
# STATUS block.
#
# Usage: loop-status.sh [repo-dir]. Exit 0 when done, 1 when not, 2 on error.
# Needs: gh, signed in; jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

DIR=${1:-$PWD}
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "loop-status: $tool is not installed" >&2; exit 2; }
done
cd "$DIR" || exit 2
al_find_run_dir "$DIR" || true
prefix=$(al_setting branch-prefix "loop/")
main=$(al_setting main-branch "")
if [ -z "$main" ]; then
  main=$(gh repo view --json defaultBranchRef --jq '.defaultBranchRef.name' 2>/dev/null)
  [ -n "$main" ] || main=main
fi

done=1
# Failed checks and statuses on main, one name per line, sorted below into
# those that hold merges and those that are only reported (issue 95).
failed=""

echo "STATUS $(date -u +%Y-%m-%dT%H:%M:%SZ) agent-loop $(al_version)"
echo
echo "\$ main branch ($main) checks"
# The same runs the merge gate counts (lib.sh: al_main_check_runs).
if al_main_check_runs "" "{owner}/{repo}" "$main"; then
  runs=$AL_MAIN_RUNS
  if [ -z "$runs" ]; then
    echo "  (no checks)"
  else
    printf '%s\n' "$runs" | sed 's/^/  /'
    # A check still running means main isn't done, whichever group it is in.
    if printf '%s\n' "$runs" | awk -F'\t' 'NF && $2 != "completed" { bad = 1 } END { exit !bad }'; then
      done=0
    fi
    failed=$(printf '%s\n' "$runs" | awk -F'\t' 'NF && $2 == "completed" && $3 != "success" && $3 != "neutral" && $3 != "skipped" { print $1 }')
  fi
  [ "$AL_MAIN_EVENTS_READ" = yes ] || echo "  (couldn't read the workflow runs, so checks that other events started count too)"
else
  echo "  error: couldn't read $main's check runs"
  exit 2
fi
# Commit statuses count too, as in the merge gate: a pending one means main
# isn't done, and a failed one is sorted with the failed checks.
if al_main_statuses "" "{owner}/{repo}" "$main"; then
  if [ -n "$AL_MAIN_STATUSES" ]; then
    echo "  statuses:"
    printf '%s\n' "$AL_MAIN_STATUSES" | sed 's/^/    /'
    if printf '%s\n' "$AL_MAIN_STATUSES" | awk -F'\t' 'NF && $2 != "success" && $2 != "failure" && $2 != "error" { bad = 1 } END { exit !bad }'; then
      done=0
    fi
    failed=$(printf '%s\n%s\n' "$failed" "$(printf '%s\n' "$AL_MAIN_STATUSES" | awk -F'\t' '$2 == "failure" || $2 == "error" { print $1 }')" | awk 'NF')
  fi
else
  echo "  error: couldn't read $main's commit statuses"
  exit 2
fi
# The merge gate's split: a failed check main's rules require on pull
# requests, one that ran on the PR whose merge made main's latest commit or on
# an open PR on a loop branch, or one a "- gate-main-check:" line names, makes
# main red. Any other is report-only: printed apart, raised as a decision by
# the loop, and not a red main (LOOP.md: Watching main).
if [ -n "$failed" ]; then
  rules_read=yes
  al_main_required "" "{owner}/{repo}" "$main" || rules_read=no
  on_prs=""
  # A check skipped on a PR didn't run there. A failed read, of the PR merged
  # into main or of the open PRs, can't show that a check is report-only, so
  # then every failed check makes main red, as the merge gate does (issue 97).
  merged_read=yes
  if al_main_merged_checks "" "{owner}/{repo}" "$main"; then
    on_prs=$AL_MAIN_MERGED_CHECKS
  elif [ $? = 2 ]; then
    merged_read=no
  fi
  open_read=yes
  if ! open_raw=$(gh pr list --state open --limit 100 --json headRefName,statusCheckRollup 2>/dev/null) \
    || ! open_checks=$(printf '%s' "$open_raw" | jq -r --arg p "$prefix" '.[] | select(.headRefName | startswith($p)) | (.statusCheckRollup // [])[]
        | if .__typename == "StatusContext" then .context
          elif .conclusion == "SKIPPED" then empty else .name end' 2>/dev/null); then
    open_read=no
    open_checks=""
  fi
  al_main_split "$failed" "$(printf '%s\n%s\n' "$on_prs" "$open_checks")"
  if [ "$open_read" = no ] || [ "$merged_read" = no ]; then
    AL_MAIN_GATING=$(printf '%s\n' "$failed" | awk 'NF')
    AL_MAIN_REPORT=""
  fi
  join_lines() { awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 } END { if (n) print "" }'; }
  if [ -n "$AL_MAIN_GATING" ]; then
    echo "  $main is red: $(printf '%s\n' "$AL_MAIN_GATING" | join_lines)"
    done=0
  fi
  if [ -n "$AL_MAIN_REPORT" ]; then
    echo "  report-only, failing (not required on PRs, doesn't hold merges): $(printf '%s\n' "$AL_MAIN_REPORT" | join_lines)"
  fi
  [ "$rules_read" = yes ] || echo "  (couldn't read the checks $main's rules require on pull requests, or they require none, so every failed check makes main red)"
  [ "$merged_read" = yes ] || echo "  (couldn't read the checks of the PR merged into $main, so every failed check makes main red)"
  [ "$open_read" = yes ] || echo "  (couldn't read the open PRs' checks, so every failed check makes main red)"
fi

echo
echo "\$ run settings"
# GOAL.md is locked once the run starts, so a change merged to
# .loop/settings.md, or a new harness default, doesn't reach this run. The
# differences are printed for the loop to raise with the human, who edits
# GOAL.md (LOOP.md: Keeping settings current). They don't count against done.
marker_line() {
  if [ -n "${AGENT_LOOP_RUN_DIR:-}" ]; then
    echo "  named by AGENT_LOOP_RUN_DIR"
  elif common=$(al_common_dir "$DIR") && [ -n "$common" ]; then
    echo "  marker: $common/loop/active (stays after the run stops; the human removes it)"
  fi
}
if [ -z "$AL_RUN_DIR" ]; then
  echo "  (no run: no loop/active marker in this clone)"
elif [ ! -f "$AL_RUN_DIR/GOAL.md" ]; then
  echo "  run folder: $AL_RUN_DIR has no GOAL.md, but the hooks stay on while it is named"
  marker_line
else
  echo "  run folder: $AL_RUN_DIR"
  marker_line
  repo_settings=""; settings_seen=""
  if settings=$(gh api -H "Accept: application/vnd.github.raw" "repos/{owner}/{repo}/contents/.loop/settings.md?ref=$main" 2>&1); then
    repo_settings=$(mktemp) || exit 2
    settings_seen=1
    printf '%s\n' "$settings" > "$repo_settings"
  else
    echo "  couldn't read .loop/settings.md on $main, so only defaults are compared: $(printf '%s' "$settings" | head -n 1)"
  fi
  report=$(al_settings_report "$AL_RUN_DIR/GOAL.md" "$repo_settings")
  [ -z "$repo_settings" ] || rm -f "$repo_settings"
  if [ -z "$report" ]; then
    echo "  GOAL.md is current"
  else
    printf '%s\n' "$report" | sed 's/^/  /'
    # Every commit to .loop/settings.md on main since the run started (the
    # marker's time), each with the PR it came from and whether that PR's
    # branch is a loop branch, so a loosening a loop PR merged is seen as one
    # before the human copies it into GOAL.md. A later commit can't hide it.
    if [ -n "$settings_seen" ]; then
      since=""
      if [ -z "${AGENT_LOOP_RUN_DIR:-}" ] && common=$(al_common_dir "$DIR") && [ -f "$common/loop/active" ]; then
        since=$(date -u -r "$common/loop/active" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || since=""
      fi
      # A failed read is said as one: an empty list would read as "nothing
      # changed since the run started", which LOOP.md treats as an override.
      jq_commit='.[] | "\(.sha) \(.commit.author.date) \(.commit.message | split("\n")[0])"'
      if [ -n "$since" ]; then
        if ! changes=$(gh api "repos/{owner}/{repo}/commits?path=.loop/settings.md&sha=$main&since=$since&per_page=30" --jq "$jq_commit" 2>&1); then
          echo "  couldn't read .loop/settings.md's commits on $main since the run started ($since), so whether these lines changed since then is unknown: $(printf '%s' "$changes" | head -n 1)"
          changes=""
        elif [ -z "$changes" ]; then
          echo "  .loop/settings.md hasn't changed on $main since the run started ($since)"
        else
          echo "  .loop/settings.md commits on $main since the run started ($since):"
        fi
      else
        if ! changes=$(gh api "repos/{owner}/{repo}/commits?path=.loop/settings.md&sha=$main&per_page=5" --jq "$jq_commit" 2>&1); then
          echo "  couldn't read .loop/settings.md's commits on $main or when the run started: $(printf '%s' "$changes" | head -n 1)"
          changes=""
        elif [ -n "$changes" ]; then
          echo "  .loop/settings.md's newest commits on $main (couldn't read when the run started):"
        fi
      fi
      printf '%s\n' "$changes" | while read -r sha when subject; do
        [ -n "$sha" ] || continue
        if ! pr=$(gh api "repos/{owner}/{repo}/commits/$sha/pulls" --jq '.[0] | "\(.number) \(.head.ref)"' 2>/dev/null); then
          pr="unread"
        fi
        case "$pr" in
          unread) from="couldn't read its PR" ;;
          ""|null*) from="no PR found" ;;
          *" $prefix"*) from="PR #${pr%% *} from ${pr#* }, a loop branch" ;;
          *) from="PR #${pr%% *} from ${pr#* }" ;;
        esac
        echo "    ${sha:0:7} $when $subject ($from)"
      done
    fi
    echo "  GOAL.md is locked: these reach the run only when the human edits it"
  fi
fi

echo
echo "\$ open PRs on $prefix branches"
if prs=$(gh pr list --state open --limit 100 --json number,headRefName,isDraft,title --jq ".[] | select(.headRefName | startswith(\"$prefix\")) | \"#\(.number)\t\(.headRefName)\t\(if .isDraft then \"draft\" else \"ready\" end)\t\(.title)\"" 2>&1); then
  if [ -z "$prs" ]; then
    echo "  (none)"
  else
    printf '%s\n' "$prs" | sed 's/^/  /'
    done=0
  fi
else
  echo "  error: $prs"
  exit 2
fi

echo
echo "\$ PRs merged from $prefix branches (latest 20)"
gh pr list --state merged --limit 100 --json number,headRefName,mergedAt,title \
  --jq "[.[] | select(.headRefName | startswith(\"$prefix\"))][:20][] | \"#\(.number)\t\(.mergedAt)\t\(.title)\"" 2>/dev/null | sed 's/^/  /'

echo
if [ "$done" = 1 ]; then al_event status repo_host "done"; else al_event status repo_host "not done"; fi
if [ "$done" = 1 ]; then
  echo "Repo host: done. Check the tracker and the Done when list before calling the goal done."
  exit 0
fi
echo "Repo host: not done."
exit 1
