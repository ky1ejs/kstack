#!/usr/bin/env bash
# Checks that a PR may merge (LOOP.md step 9) and lists every check that fails.
#
#   - the PR isn't a draft
#   - its branch merges into the base branch without conflicts, as the repo
#     host reports it; a branch behind the base is fine (the loop merges on
#     green and watches main). Where GOAL.md says "- require-up-to-date: yes",
#     the branch must also have every commit on the base (rebased on current
#     main). CI on its head commit and a review of its current changes are
#     required below either way. A branch behind main that the host reports
#     as BEHIND (mergeStateStatus) is refused too: main's own rules still
#     require an up-to-date branch, so the host would refuse the merge.
#   - every check on its head commit passed, and at least one ran besides the
#     loop-review status and its job, which only mirror the review
#     (unless GOAL.md says "- require-ci: no"). A failing loop-review status
#     beside a review that clears the PR gets its own reason, since only the
#     human can fix that job.
#   - the base branch's latest commit has no failed checks among those that
#     speak for its own code (lib.sh: al_main_check_runs), unless the PR is
#     the fix for a red main: it carries the main-fix label and every check
#     failing on main has passed on the PR's head, matched by check name
#     (LOOP.md: Watching main). Only checks a pull request could have caught
#     count here: those main's rules require on pull requests, those that
#     also show on this PR, and those a "- gate-main-check:" line names. Other
#     failed checks on main, such as a release job, are printed as
#     report-only and don't refuse (lib.sh: al_main_split). Where the
#     required checks can't be read, every failed check counts.
#   - the latest review's loop-review line says "ok to merge" with 0 blocking,
#     and covers the PR's current changes (review-verdict.sh)
#   - no review thread is unresolved
#   - the PR changes no gate workflow or other CI system's config, and every
#     workflow it adds or changes passes lib.sh's workflow checks
#   - if GOAL.md says "- merging-deploys: yes", it also says "- may-merge-deploys: yes"
#
# It also prints, without refusing, a "main moved:" line when the branch is
# behind main and main changed files the PR touches after the PR's CI started,
# so CI never ran on the merge that would land (issue 119; LOOP.md step 5).
#
# What it can't see: follow-up tasks in the tracker, the task's acceptance
# checks, and whether the PR's head branch is the branch the parent recorded
# in the task's loop state. Those stay with the agent (LOOP.md step 9).
#
# Needs gh's GraphQL API (gh pr view and the review-threads query). Where
# GraphQL is refused, every merge is refused, and the human merges by hand.
#
# Usage: merge-gate.sh <pr|CURRENT> [repo-dir] [owner/repo]. Exit 0 to allow,
# 1 to refuse. AGENT_LOOP_MERGEABLE_WAIT sets the seconds between reads of a
# mergeability the repo host hasn't worked out yet (default 3; tests use 0).
# Needs: gh, signed in; jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

PR=${1:-}
DIR=${2:-$PWD}
REPO_ARG=${3:-}
if [ -z "$PR" ]; then
  echo "usage: merge-gate.sh <pr|CURRENT> [repo-dir] [owner/repo]" >&2
  exit 64
fi
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "- $tool is not installed, so the merge gate can't run." >&2; exit 1; }
done
cd "$DIR" || exit 1
al_find_run_dir "$DIR" || true

FAILS=""
fail() {
  FAILS="$FAILS- $1
"
}

pr_args=()
[ "$PR" = CURRENT ] || pr_args+=("$PR")
[ -z "$REPO_ARG" ] || pr_args+=(--repo "$REPO_ARG")

if ! info=$(gh pr view ${pr_args[@]+"${pr_args[@]}"} --json number,url,isDraft,state,baseRefName,headRefOid,statusCheckRollup,labels,mergeable,mergeStateStatus 2>&1); then
  echo "- Couldn't read PR $PR: $info" >&2
  exit 1
fi

number=$(printf '%s' "$info" | jq -r '.number')
url=$(printf '%s' "$info" | jq -r '.url')
base=$(printf '%s' "$info" | jq -r '.baseRefName')
head=$(printf '%s' "$info" | jq -r '.headRefOid')
# https://<host>/<owner>/<repo>/pull/<n>
host=$(printf '%s' "$url" | sed -E 's#^https?://([^/]+)/.*#\1#')
repo=$(printf '%s' "$url" | sed -E 's#^https?://[^/]+/([^/]+/[^/]+)/pull/.*#\1#')
owner=${repo%%/*}
name=${repo#*/}
api() { gh api --hostname "$host" "$@"; }

[ "$(printf '%s' "$info" | jq -r '.state')" = OPEN ] || fail "PR $number isn't open."
[ "$(printf '%s' "$info" | jq -r '.isDraft')" = false ] || fail "PR $number is a draft."

# Mergeable into main without conflicts. Only a plain "yes" also requires the
# branch to be rebased on current main (docs/decisions/0007).
require_up_to_date=$(al_setting require-up-to-date no | tr '[:upper:]' '[:lower:]')
# The repo host works out mergeability in the background and says UNKNOWN
# until it has, often on the first read after main moves. Read it again a
# couple of times before giving up. Prints the mergeable answer, a space and
# the merge state status (BEHIND when main's rules require an up-to-date
# branch and this one isn't). The merge state can lag the mergeable answer,
# so a MERGEABLE with an UNKNOWN state is read again too.
mergeable_now() {
  local m tries=0
  m=$(printf '%s' "$info" | jq -r '"\(.mergeable // "UNKNOWN") \(.mergeStateStatus // "UNKNOWN")"')
  while case "$m" in "UNKNOWN "*|"MERGEABLE UNKNOWN") true ;; *) false ;; esac && [ "$tries" -lt 2 ]; do
    sleep "${AGENT_LOOP_MERGEABLE_WAIT:-3}"
    tries=$((tries + 1))
    m=$(gh pr view "$number" --repo "$host/$repo" --json mergeable,mergeStateStatus 2>/dev/null \
      | jq -r '"\(.mergeable // "UNKNOWN") \(.mergeStateStatus // "UNKNOWN")"' 2>/dev/null) || m="UNKNOWN UNKNOWN"
    case "$m" in *" "*) ;; *) m="UNKNOWN UNKNOWN" ;; esac
  done
  printf '%s' "$m"
}
if behind=$(api "repos/$repo/compare/$base...$head" --jq '.behind_by' 2>/dev/null) \
  && case "$behind" in ''|*[!0-9]*) false ;; *) true ;; esac; then
  if [ "$behind" = 0 ]; then
    :
  elif [ "$require_up_to_date" = yes ]; then
    fail "The branch is $behind commits behind $base. Rebase it and let CI run again."
  else
    case "$(mergeable_now)" in
      "MERGEABLE BEHIND") fail "The branch is $behind commits behind $base, and $base's rules still require an up-to-date branch, so the repo host won't merge it. Rebase it and let CI run again. GOAL.md doesn't ask for this rule (require-up-to-date: yes), so raise it with the human: turn the rule off, or set require-up-to-date: yes (LOOP.md step 9)." ;;
      "MERGEABLE UNKNOWN") fail "The branch is $behind commits behind $base, and the repo host hasn't said yet whether $base's rules let it merge. Run the gate again in a minute." ;;
      "MERGEABLE "*) ;;
      "CONFLICTING "*) fail "The branch is $behind commits behind $base and conflicts with it. Rebase it and let CI run again." ;;
      *) fail "The branch is $behind commits behind $base, and the repo host hasn't said yet whether it merges without conflicts. Run the gate again in a minute." ;;
    esac
  fi
else
  fail "Couldn't compare the branch with $base."
fi

# The PR's own checks.
loop_review_failing=
loop_review_running=
loop_review_at=$(printf '%s' "$info" | jq -r '[(.statusCheckRollup // [])[] | select(.__typename == "StatusContext" and .context == "loop-review") | .startedAt // ""] | max // ""')
require_ci=$(al_setting require-ci yes)
checks=$(printf '%s' "$info" | jq -r '
  (.statusCheckRollup // [])[]
  | if .__typename == "StatusContext"
    then "\(.context)\t\(.state)"
    else "\(.name)\t\(if .status == "COMPLETED" then .conclusion else .status end)"
    end')
# The loop-review status, the job that sets it and the job that hands a left
# commit back (templates/ci/loop-review.yml) only mirror the review, so they
# don't count as CI having run.
ci_checks=$(printf '%s' "$checks" | awk -F'\t' 'NF && $1 != "loop-review" && $1 != "loop-review-verdict" && $1 != "loop-review-handback"')
if [ -z "$ci_checks" ] && [ "$require_ci" != no ]; then
  fail "No CI checks ran on the PR's head commit."
fi
if [ -z "$checks" ]; then
  :
else
  while IFS="$(printf '\t')" read -r check_name state; do
    # The job only sets the loop-review status, which is checked here, and
    # its runs are cancelled as new review events arrive.
    if [ "$check_name" = loop-review-verdict ]; then
      case "$state" in
        QUEUED|IN_PROGRESS|PENDING|WAITING|REQUESTED) loop_review_running=1 ;;
      esac
      continue
    fi
    # The hand-back job writes only to a commit this PR left, never its head.
    [ "$check_name" != loop-review-handback ] || continue
    case "$check_name:$state" in
      *:SUCCESS|*:NEUTRAL|*:SKIPPED) ;;
      # A failing loop-review status mirrors the review: the verdict check
      # below says why, or, when the review clears the PR, says this status
      # disagrees with it.
      loop-review:FAILURE|loop-review:ERROR) loop_review_failing=$state ;;
      *) fail "Check \"$check_name\" is $state on the PR." ;;
    esac
  done <<CHECKS_EOF
$checks
CHECKS_EOF
fi

# CI files. The PR changes no gate workflow (loop-review.yml and every
# gate-workflow in GOAL.md) and no other CI system's config, and every
# workflow it adds or changes passes the same content checks as the hook.
# A workflow runs from the PR's branch before review, so the hook is the first
# guard and this is the second; the human's ruleset is the one that holds.
# gh prints an error body on stdout, so a failed read must not pass as an
# empty list: every page has to be a list of files.
head_file() { api -H "Accept: application/vnd.github.raw" "repos/$repo/contents/$1?ref=$head" 2>/dev/null; }
if pages_raw=$(api --paginate "repos/$repo/pulls/$number/files?per_page=100" 2>/dev/null) \
  && files=$(printf '%s' "$pages_raw" | jq -se 'if length > 0 and all(.[]; type == "array") then add else error("not a file list") end' 2>/dev/null); then
  while IFS="$(printf '\t')" read -r st f prev; do
    [ -n "$f" ] || continue
    for p in "$f" "$prev"; do
      [ -n "$p" ] || continue
      if printf '%s' "$p" | grep -Eq -- "$AL_OTHER_CI_RE"; then
        fail "The PR changes $p, another CI system's config. Only the human changes it."
      elif al_is_gate_path "$p"; then
        fail "The PR changes $p, a gate workflow. Only the human changes it."
      fi
    done
    if ! al_is_workflow_path "$f" || al_is_gate_path "$f"; then continue; fi
    [ "$st" != removed ] || continue
    patch=$(printf '%s' "$files" | jq -r --arg f "$f" 'first(.[] | select(.filename == $f)) | if .patch == null and (.changes // 1) > 0 then "\u0001" else (.patch // "") end')
    if [ "$patch" = "$(printf '\001')" ]; then
      fail "The PR changes $f, a workflow the API won't show a diff for. Ask the human to check it."
      continue
    fi
    added=$(printf '%s\n' "$patch" | sed -n 's/^+//p')
    # A file renamed or copied from outside the workflows folder is new as a
    # workflow, so it is judged whole, as the hook's push check does.
    case "$st" in renamed|copied)
      if ! al_is_workflow_path "$prev"; then
        st=added
        added=$(head_file "$f") || { fail "Couldn't read $f at the PR's head."; continue; }
      fi ;;
    esac
    case "$st" in
      added|copied) risks=$(printf '%s\n' "$added" | al_workflow_file_risks) ;;
      *) risks=$( { printf '%s\n' "$added" | al_workflow_risks
                   if printf '%s\n' "$patch" | grep -Eq '^-permissions:'; then
                     whole=$(head_file "$f") || whole=""
                     printf '%s\n' "$whole" | grep -Eq '^permissions:' || echo "removes its top-level permissions:"
                   fi; } ) ;;
    esac
    # A changed file, or one renamed within the folder, is judged by its new
    # lines: the rest is already on the base branch.
    while IFS= read -r r; do
      [ -n "$r" ] && fail "The PR's workflow $f $r. Ask the human."
    done <<RISK_EOF
$risks
RISK_EOF
  done <<FILES_EOF
$(printf '%s' "$files" | jq -r '.[] | [.status, .filename, (.previous_filename // "")] | @tsv')
FILES_EOF
else
  fail "Couldn't read the PR's changed files."
  files=""
fi

# Main moved under the PR's CI (issue 119). A branch behind main merges on
# green (docs/decisions/0007), but its CI tested the PR merged with main as
# main stood when that CI started. Where main has since changed files the PR
# also touches, the merge that lands was never tested, so say so: the parent
# rebases before the review rather than after (LOOP.md step 5). Only a
# warning, never a refusal, and best-effort: a read that fails says nothing.
# It assumes CI ran on the host's merge of the PR with main (GitHub Actions'
# pull_request event does); CI that runs only on the head is tested against
# none of main's newer commits, and the warning can miss those.
main_moved_note() {
  local since pr_files cmp candidates newer n sha touched="" one shown more
  [ -n "$files" ] || return 0
  # When the PR's CI started: its earliest check, the loop-review mirror aside.
  since=$(printf '%s' "$info" | jq -r '[(.statusCheckRollup // [])[]
    | select((.name // .context // "") as $n | $n != "loop-review" and $n != "loop-review-verdict" and $n != "loop-review-handback")
    | .startedAt // empty | select(. != "" and . != "0001-01-01T00:00:00Z")] | min // empty' 2>/dev/null) || return 0
  [ -n "$since" ] || return 0
  pr_files=$(printf '%s' "$files" | jq -c '[.[] | .filename, (.previous_filename // empty)] | unique' 2>/dev/null) || return 0
  # Main's commits since the branch point, with what they changed together.
  cmp=$(api "repos/$repo/compare/$head...$base" --jq '{files: [.files[] | .filename, (.previous_filename // empty)], commits: [.commits[] | {sha, at: (.commit.committer.date // "")}]}' 2>/dev/null) || return 0
  candidates=$(printf '%s' "$cmp" | jq -r --argjson pr "$pr_files" '.files | unique | map(select(. as $f | $pr | index($f))) | .[]' 2>/dev/null) || return 0
  [ -n "$candidates" ] || return 0
  # The commits that reached main after the PR's CI started. A merge commit's
  # files are its changes against its first parent, so it speaks for the
  # branch it brought in.
  newer=$(printf '%s' "$cmp" | jq -r --arg s "$since" '.commits[] | select(.at > $s) | .sha' 2>/dev/null) || return 0
  [ -n "$newer" ] || return 0
  n=$(printf '%s\n' "$newer" | awk 'NF' | wc -l | tr -d ' ')
  if [ "$n" -le 20 ]; then
    while IFS= read -r sha; do
      [ -n "$sha" ] || continue
      one=$(api "repos/$repo/commits/$sha" --jq '.files[] | .filename, (.previous_filename // empty)' 2>/dev/null) || return 0
      touched=$(printf '%s\n%s\n' "$touched" "$one")
    done <<NEWER_EOF
$newer
NEWER_EOF
    candidates=$(printf '%s\n' "$candidates" | while IFS= read -r f; do
      printf '%s\n' "$touched" | grep -qxF -- "$f" && printf '%s\n' "$f"
    done)
    [ -n "$candidates" ] || return 0
  fi
  # Past 20 newer commits, every file main changed since the branch point counts.
  shown=$(printf '%s\n' "$candidates" | awk 'NF' | head -n 5 | join_lines)
  more=$(printf '%s\n' "$candidates" | awk 'NF' | wc -l | tr -d ' ')
  more=$((more - 5))
  [ "$more" -le 0 ] || shown="$shown and $more more"
  echo "main moved: $shown changed on $base after the PR's CI started ($since), so CI hasn't tested the merge with current $base. Rebase before the review so CI runs on it (LOOP.md step 5). This doesn't refuse the merge."
}

# Main itself is green, or this PR is the fix for it: labelled main-fix, with
# every check and status that fails on main passing on the PR's head. The
# gate can't see the tracker, so the parent checks the task has the label too
# (LOOP.md step 9): anyone with access can label a PR.
main_fix=$(printf '%s' "$info" | jq -r '[(.labels // [])[].name] | index("main-fix") != null')
passed_on_pr=$(printf '%s' "$checks" | awk -F'\t' '$2 == "SUCCESS" { print $1 }')
# One name per line: matrix jobs like "test (ubuntu-latest, 20)" hold commas.
main_bad=""
# Both lists page, so a failure past the first page still counts. Only runs
# that speak for main's own code count (lib.sh: al_main_check_runs).
if al_main_check_runs "$host" "$repo" "$base"; then
  main_bad=$(printf '%s\n' "$AL_MAIN_RUNS" | awk -F'\t' 'NF && $2 == "completed" && $3 != "success" && $3 != "neutral" && $3 != "skipped" { print $1 }')
else
  fail "Couldn't read $base's checks."
fi
if al_main_statuses "$host" "$repo" "$base"; then
  statuses=$(printf '%s\n' "$AL_MAIN_STATUSES" | awk -F'\t' '$2 == "failure" || $2 == "error" { print $1 }')
  main_bad=$(printf '%s\n%s\n' "$main_bad" "$statuses" | awk 'NF')
else
  fail "Couldn't read $base's commit statuses."
fi
join_lines() { awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }'; }
# Only a check a pull request could have caught holds merges (issue 95): one
# main's rules require on pull requests, one that also ran on this PR or on
# the PR whose merge made main's latest commit, or one a "- gate-main-check:"
# line names. A check skipped on a PR didn't run there, so it doesn't count. Any other failed check on main, such as a
# release, deploy or upload job that runs only after a merge, is reported and
# doesn't hold merges; LOOP.md ("Watching main") raises a decision for it.
# Where the required checks can't be read, every failed check holds merges,
# as before, and the refusal says so. So does a failed read of the checks on
# the PR merged into main: it can't show that a check is report-only.
rules_note=""
report_only=""
if [ -n "$main_bad" ]; then
  on_pr=$(printf '%s' "$checks" | awk -F'\t' 'NF && $2 != "SKIPPED" { print $1 }')
  merged_read=yes
  if al_main_merged_checks "$host" "$repo" "$base"; then
    on_pr=$(printf '%s\n%s\n' "$on_pr" "$AL_MAIN_MERGED_CHECKS")
  elif [ $? = 2 ]; then
    merged_read=no
  fi
  al_main_required "$host" "$repo" "$base" \
    || rules_note=" Couldn't read the checks $base's rules require on pull requests, or they require none, so every failed check on $base holds merges."
  al_main_split "$main_bad" "$on_pr"
  main_bad=$AL_MAIN_GATING
  report_only=$AL_MAIN_REPORT
  if [ "$merged_read" = no ] && [ -n "$report_only" ]; then
    main_bad=$(printf '%s\n%s\n' "$main_bad" "$report_only" | awk 'NF')
    report_only=""
    rules_note="$rules_note Couldn't read the checks that ran on the PR merged into $base, so every failed check on $base holds merges."
  fi
fi
if [ -n "$main_bad" ]; then
  if [ "$main_fix" = true ]; then
    not_fixed=$(printf '%s\n' "$main_bad" | while IFS= read -r bad_check; do
      printf '%s\n' "$passed_on_pr" | grep -qxF -- "$bad_check" || printf '%s\n' "$bad_check"
    done | join_lines)
    [ -z "$not_fixed" ] || fail "$base is red, and this main-fix PR hasn't passed: $not_fixed.$rules_note"
  else
    unread=""
    [ "$AL_MAIN_EVENTS_READ" = yes ] || unread=" Couldn't read $base's workflow runs, so checks that other events started on $base, such as workflow_run, counted too."
    fail "$base is red: $(printf '%s\n' "$main_bad" | join_lines). Fix main first (LOOP.md: Watching main).$unread$rules_note"
  fi
fi
# Report-only checks print on stdout whether the gate passes or refuses, so a
# caller sees them without reading them as a red main.
if [ -n "$report_only" ]; then
  echo "$base: report-only check failing: $(printf '%s\n' "$report_only" | join_lines) (not required on PRs; LOOP.md: Watching main)"
fi
# The main-moved warning, also printed on stdout whether the gate passes or
# refuses. Only a branch behind main can miss main's changes; with
# require-up-to-date: yes the gate already asks for the rebase.
case "${behind:-}" in
  ''|0|*[!0-9]*) ;;
  *) [ "$require_up_to_date" = yes ] || main_moved_note ;;
esac

# The cold review's verdict.
if verdict=$("$HARNESS_DIR/review-verdict.sh" "$number" "$DIR" "$repo" 2>&1); then
  v=$(printf '%s' "$verdict" | jq -r '.verdict')
  b=$(printf '%s' "$verdict" | jq -r '.blocking')
  if [ "$v" != "ok to merge" ] || [ "$b" != 0 ]; then
    fail "The latest review says \"$v\" with $b blocking findings."
  fi
  if [ "$(printf '%s' "$verdict" | jq -r '.current')" != true ]; then
    fail "The latest review was on $(printf '%s' "$verdict" | jq -r '.commit'), and the PR's changes are different now. Run the cold review again."
  elif [ "$v" = "ok to merge" ] && [ "$b" = 0 ] && [ -n "$loop_review_failing" ]; then
    reviewed_at=$(printf '%s' "$verdict" | jq -r '.submitted_at // ""')
    # The job runs on each review, so a status from before the latest one, or
    # a job still queued or running, is waiting on it, for a while. Past 10
    # minutes from the review, with no run or a run that hasn't finished (a
    # runner outage, or a run the host leaves queued), or with a status set
    # after the review, only the human can fix the job. A status set after the
    # review shows the job did run on it, so a run still going then gets the
    # older-workflow reason, not the stuck-job one. The gate knows only that the
    # run is going now, not since when (each review event starts a new run).
    stale=
    if [ -z "$loop_review_at" ] || [ -z "$reviewed_at" ] || [[ "$loop_review_at" < "$reviewed_at" ]]; then stale=1; fi
    recent=
    if jq -en --arg t "$reviewed_at" '(now - ($t | fromdateiso8601)) < 600' > /dev/null 2>&1; then recent=1; fi
    if { [ -n "$loop_review_running" ] || [ -n "$stale" ]; } && [ -n "$recent" ]; then
      fail "Check \"loop-review\" is $loop_review_failing on the PR, but its job hasn't finished on the latest review, which clears the PR's current changes. Run the gate again in a minute."
    elif [ -n "$loop_review_running" ] && [ -n "$stale" ]; then
      fail "Check \"loop-review\" is $loop_review_failing on the PR from before the latest review, and its job is still queued or running, more than 10 minutes after that review, which clears its current changes. The human re-runs or cancels the loop-review job and checks the repo's runners, or checks the repo's loop-review workflow against agent-loop's templates/ci/loop-review.yml; it's a gate file the loop can't change."
    elif [ -n "$stale" ]; then
      fail "Check \"loop-review\" is $loop_review_failing on the PR from before the latest review, which clears its current changes, and its job hasn't run on that review in 10 minutes. The human re-runs the loop-review job, or checks the repo's loop-review workflow against agent-loop's templates/ci/loop-review.yml; it's a gate file the loop can't change."
    else
      # The template itself fails a commit after a clearing review when a pass
      # it set there for another PR may sit over a loop PR's verdict: the
      # verdict job's second read and the hand-back (decisions 0051, 0054).
      # Those failures say in their description to re-run a loop-review job
      # (loop-review-verdict, or loop-review-handback after a list that won't
      # read), and only this PR's own verdict run sets its status again. Any
      # other failure set after a clearing review is one the template doesn't
      # set. The description is read, never printed: anyone who can set a
      # status can write it.
      if lr_desc=$(api --paginate "repos/$repo/commits/$head/status?per_page=100" \
        --jq '.statuses[] | select(.context == "loop-review") | "d:" + (.description // "")' 2>/dev/null); then
        lr_desc=$(printf '%s\n' "$lr_desc" | awk 'NR == 1')
      else
        lr_desc=unread
      fi
      case "$lr_desc" in
        d:*"re-run loop-review-"*|d:*"may be on this commit"*)
          fail "Check \"loop-review\" is $loop_review_failing on the PR, set after the latest review, which clears its current changes. The repo's loop-review workflow set it when it couldn't rule out that another PR's pass on this commit sat over this PR's verdict. The human re-runs the loop-review-verdict job on this PR (or pushes to it), which sets its verdict again; copying the workflow template in again won't clear it." ;;
        unread)
          fail "Check \"loop-review\" is $loop_review_failing on the PR, set after the latest review, which clears its current changes, and the gate couldn't read the status's description. If it says to re-run a loop-review job, the human re-runs the loop-review-verdict job on this PR (or pushes to it). Otherwise the repo's loop-review workflow is likely older than agent-loop's templates/ci/loop-review.yml: the human copies the template in again, since it's a gate file the loop can't change." ;;
        *)
          fail "Check \"loop-review\" is $loop_review_failing on the PR, set after the latest review, which clears its current changes. The repo's loop-review workflow is likely older than agent-loop's templates/ci/loop-review.yml: the human copies the template in again, since it's a gate file the loop can't change." ;;
      esac
    fi
  fi
else
  fail "$verdict"
fi

# Every thread resolved, across every page of threads: one count per page,
# summed. A failed or odd page leaves the count empty, so the gate refuses.
# The call names the PR's repo in GH_REPO: a GraphQL call names no repo, and a
# gh wrapper that picks a token per repo would otherwise go by the folder's
# origin, which can be another repo's (plain gh ignores it here). It is
# <owner>/<repo> on github.com, the form such a wrapper reads, and
# <host>/<owner>/<repo> elsewhere, gh's own form for another host.
gql_repo=$repo
[ "$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')" = github.com ] || gql_repo="$host/$repo"
# shellcheck disable=SC2016
pages=$(GH_REPO="$gql_repo" gh api --hostname "$host" graphql --paginate -F owner="$owner" -F name="$name" -F number="$number" -f query='
  query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
    repository(owner: $owner, name: $name) {
      pullRequest(number: $number) {
        reviewThreads(first: 100, after: $endCursor) {
          nodes { isResolved }
          pageInfo { hasNextPage endCursor }
        }
      }
    }
  }' --jq '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not)] | length' 2>/dev/null) || pages=""
open_threads=$(printf '%s\n' "$pages" | awk 'NF { if ($0 !~ /^[0-9]+$/) bad = 1; s += $0; n++ } END { if (!bad && n) print s }')
case "$open_threads" in
  0) ;;
  ''|*[!0-9]*) fail "Couldn't read the PR's review threads." ;;
  *) fail "$open_threads review threads are unresolved. Each needs an outcome and a reply (ACTION.md), then resolving." ;;
esac

# A merge that deploys waits for the human.
# Anything but a plain "no" counts as deploying, so a typo fails safe.
deploys=$(al_setting merging-deploys no | tr '[:upper:]' '[:lower:]')
may=$(al_setting may-merge-deploys no | tr '[:upper:]' '[:lower:]')
if [ "$deploys" != no ] && [ "$may" != yes ]; then
  fail "Merging deploys (GOAL.md: merging-deploys). Ask the human before this merge."
fi

if [ -n "$FAILS" ]; then
  al_event merge_gate pr "$number" head "$(printf '%s' "$info" | jq -r '.headRefOid')" result refused reasons "$FAILS"
  printf '%s' "$FAILS" >&2
  exit 1
fi
al_event merge_gate pr "$number" head "$(printf '%s' "$info" | jq -r '.headRefOid')" result passed
echo "Merge gate passed for PR $number (agent-loop $(al_version))."
