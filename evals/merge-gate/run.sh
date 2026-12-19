#!/usr/bin/env bash
# Replays a recorded kstack pull request through agent-loop's merge gate, then
# changes one check at a time and asks whether the gate lets the PR merge.
#
# The recording (recorded/, see its SOURCE) is PR 60 and main as GitHub
# returned them while PR 60 was open and green, so the first case is real
# data and must pass. Every other case adds one check named "probe", built
# from a recorded run so it carries the fields GitHub sends, and checks the
# gate against the rules written out below. Those rules are written here from
# GitHub's documented states, not read from the gate, so a change to the gate
# that disagrees with them fails here.
#
# Run from anywhere: evals/merge-gate/run.sh
# shellcheck disable=SC2016 # the jq filters are single-quoted on purpose
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
REC="$HERE/recorded"
PR=60
MAIN_SHA=64190422518c324255c715755db2950e4d7921a4
HEAD_SHA=fde7819c59a008d7a7639feab93ece4f19d9dda2

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export PATH="$EVALS_DIR/lib:$PATH"

# --- The rules, written from GitHub's documentation ------------------------

# Main's check runs speak for main's own code when a push, a schedule or a
# manual dispatch started them. Runs that other events attach to main's head
# (workflow_run, pull_request_target and the rest) don't.
main_event_counts() {
  case "$1" in push|schedule|workflow_dispatch|repository_dispatch) echo yes ;; *) echo no ;; esac
}
# A finished run is red unless it passed, was neutral or was skipped. A run
# that hasn't finished isn't red yet.
main_run_red() { # <status> <conclusion>
  [ "$1" = completed ] || { echo no; return; }
  case "$2" in success|neutral|skipped) echo no ;; *) echo yes ;; esac
}
# On the PR's own head, only a finished check that passed, was neutral or was
# skipped lets it merge. Anything still running holds it.
pr_state_ok() {
  case "$1" in SUCCESS|NEUTRAL|SKIPPED) echo yes ;; *) echo no ;; esac
}

# --- Running the gate --------------------------------------------------------

# fresh: a new copy of the recording and an active loop run with no settings.
fresh() {
  rm -rf "$T/case"
  cp -R "$REC" "$T/case"
  mkdir -p "$T/case/run"
  printf '# Goal\n\nGreen main.\n' > "$T/case/run/GOAL.md"
}
# edit <api-file-or-pr-view> <jq filter> [jq args...]: changes one recorded file.
edit() {
  local f=$1; shift
  case "$f" in pr-view.json) f="$T/case/$f" ;; *) f="$T/case/api/$f" ;; esac
  jq "$@" "$f" > "$f.new" && mv "$f.new" "$f"
}
setting() { printf -- '- %s: %s\n' "$1" "$2" >> "$T/case/run/GOAL.md"; }
# route <request> <file>: records <file> as GitHub's answer to <request>
# (evals/lib/gh: api/INDEX).
route() { printf 'github.com %s\t%s\n' "$1" "$2" >> "$T/case/api/INDEX"; }
# gate: runs the merge gate on the case; prints its exit code, keeps stderr.
gate() {
  GH_REPLAY_DIR="$T/case" AGENT_LOOP_RUN_DIR="$T/case/run" AGENT_LOOP_MERGEABLE_WAIT=0 \
    "$HARNESS/merge-gate.sh" "$PR" "$T/case" >"$T/out" 2>"$T/err"
  echo $?
}
# verdict: "merge", or the gate's reasons on one line.
verdict() {
  local code
  code=$(gate)
  if [ "$code" = 0 ]; then echo merge; else tr '\n' ' ' < "$T/err" | sed 's/ $//'; fi
}
# says <verdict> <text>: "refused: <text>" when the gate refused and said
# <text>, "merge" when it let the PR merge.
says() {
  local v=$1 text=$2
  if [ "$v" = merge ]; then echo merge
  elif printf '%s' "$v" | grep -qF -- "$text"; then echo "refused: $text"
  else echo "refused for something else: $v"
  fi
}

# add_main_run <status> <conclusion|null> <app> <suite|null> [completed_at] [name]
add_main_run() {
  edit "commits~main~check-runs.json" --arg s "$1" --argjson c "$( [ "$2" = null ] && echo null || printf '"%s"' "$2")" \
    --arg app "$3" --argjson suite "$4" --arg at "${5:-2026-12-13T09:05:00Z}" --arg n "${6:-probe}" '
    .check_runs += [.check_runs[0] + {id: (.check_runs | map(.id) | max + 1), name: $n, status: $s, conclusion: $c,
      completed_at: (if $s == "completed" then $at else null end), app: {slug: $app}, check_suite: {id: $suite}}]
    | .total_count = (.check_runs | length)'
}
# add_workflow_run <suite> <event>
add_workflow_run() {
  edit "actions~runs.json" --argjson suite "$1" --arg e "$2" '
    .workflow_runs += [.workflow_runs[0] + {id: (.workflow_runs | map(.id) | max + 1), name: "Probe", event: $e, check_suite_id: $suite}]
    | .total_count = (.workflow_runs | length)'
}
# add_pr_check <status> <conclusion|""> [name]
add_pr_check() {
  edit pr-view.json --arg s "$1" --arg c "$2" --arg n "${3:-probe}" '
    .statusCheckRollup += [.statusCheckRollup[0] + {name: $n, status: $s, conclusion: $c}]'
}
# add_pr_status <state> [context]
add_pr_status() {
  edit pr-view.json --arg s "$1" --arg n "${2:-probe}" '
    .statusCheckRollup += [{__typename: "StatusContext", context: $n, state: $s,
      startedAt: "2026-12-13T09:12:38Z", targetUrl: "https://ci.example.com/probe"}]'
}

# --- The replay answers only what was recorded -------------------------------

fresh
asks() { GH_REPLAY_DIR="$T/case" gh "$@" >/dev/null 2>&1 && echo answered || echo 404; }
R=repos/ky1ejs/kstack
expect "replay: main's workflow runs at main's sha" "$(asks api "$R/actions/runs?per_page=100&head_sha=$MAIN_SHA")" answered
expect "replay: main's workflow runs at another sha" "$(asks api "$R/actions/runs?head_sha=0000000000000000000000000000000000000000&per_page=100")" 404
expect "replay: another page size" "$(asks api "$R/commits/main/check-runs?per_page=30")" 404
expect "replay: another repo" "$(asks api "repos/ky1ejs/other/commits/main/check-runs?per_page=100")" 404
expect "replay: another host" "$(asks api --hostname github.example.com "$R/commits/main/check-runs?per_page=100")" 404
# shellcheck source=evals/lib/query-key.sh
. "$EVALS_DIR/lib/query-key.sh"
Q=$(gate_query "$HARNESS/merge-gate.sh")
threads() { asks api graphql -F owner=ky1ejs -F name=kstack -F number="$1" -f query="$2"; }
expect "replay: the gate's review-thread query" "$(threads 60 "$Q")" answered
expect "replay: the same query indented differently" "$(threads 60 "$(printf '%s' "$Q" | tr -s ' \n' ' ')")" answered
expect "replay: another PR's review threads" "$(threads 61 "$Q")" 404
expect "replay: a query that reads another field" "$(threads 60 "$(printf '%s' "$Q" | sed 's/isResolved/isResolved: isOutdated/')")" 404
expect "replay: a query that asks for no threads" "$(threads 60 "$(printf '%s' "$Q" | sed 's/first: 100/first: 0/')")" 404
expect "replay: pr view of another PR" "$(asks pr view 61 --json number)" 404
expect "replay: pr view in another repo" "$(asks pr view 60 --repo ky1ejs/other --json number)" 404

# --- The recording itself -----------------------------------------------------

fresh
expect "the recorded PR 60 on the recorded main may merge" "$(verdict)" merge

# --- Main: every event, status and conclusion ---------------------------------

PROBE_SUITE=900000000001
EVENTS="push schedule workflow_dispatch repository_dispatch workflow_run pull_request_target pull_request issue_comment merge_group dynamic"
for event in $EVENTS; do
  for status in queued in_progress waiting requested pending completed; do
    if [ "$status" = completed ]; then
      conclusions="success failure neutral cancelled skipped timed_out action_required stale startup_failure"
    else
      conclusions=null
    fi
    for conclusion in $conclusions; do
      fresh
      add_main_run "$status" "$conclusion" github-actions "$PROBE_SUITE"
      add_workflow_run "$PROBE_SUITE" "$event"
      if [ "$(main_event_counts "$event")" = yes ] && [ "$(main_run_red "$status" "$conclusion")" = yes ]; then
        want="refused: main is red: probe."
      else
        want=merge
      fi
      label=$status; [ "$conclusion" = null ] || label="$status, $conclusion"
      expect "main: a $event run, $label" "$(says "$(verdict)" "main is red: probe.")" "$want"
    done
  done
done

# --- Main: runs whose event the gate can't see ---------------------------------

fresh
add_main_run completed failure buildkite null
expect "main: another app's failed check counts" "$(says "$(verdict)" "main is red: probe.")" "refused: main is red: probe."

fresh
add_main_run completed failure github-actions 900000000002
expect "main: an Actions run whose suite isn't listed counts" "$(says "$(verdict)" "main is red: probe.")" "refused: main is red: probe."

fresh
add_main_run completed cancelled github-actions "$PROBE_SUITE"
add_workflow_run "$PROBE_SUITE" workflow_run
rm "$T/case/api/actions~runs.json"
v=$(verdict)
expect "main: with the workflow runs unreadable, a workflow_run run counts" "$(says "$v" "main is red: probe.")" "refused: main is red: probe."
expect "main: and the refusal says the workflow runs couldn't be read" "$(says "$v" "Couldn't read main's workflow runs")" "refused: Couldn't read main's workflow runs"

fresh
add_main_run completed failure github-actions null
expect "main: an Actions run with no suite counts" "$(says "$(verdict)" "main is red: probe.")" "refused: main is red: probe."

# --- Main: a cancelled run and a later one of the same name ---------------------

fresh
add_main_run completed cancelled github-actions 132710994186 2026-12-13T09:05:00Z
add_main_run completed success github-actions 132710994186 2026-12-13T09:06:00Z
expect "main: a cancelled run that passed later" "$(verdict)" merge

fresh
add_main_run completed cancelled github-actions 132710994186 2026-12-13T09:05:00Z
add_main_run completed failure github-actions 132710994186 2026-12-13T09:06:00Z
expect "main: a cancelled run that failed later" "$(says "$(verdict)" "main is red: probe")" "refused: main is red: probe"

fresh
add_main_run completed success github-actions 132710994186 2026-12-13T09:04:00Z
add_main_run completed cancelled github-actions 132710994186 2026-12-13T09:05:00Z
expect "main: a pass before the cancel doesn't cover it" "$(says "$(verdict)" "main is red: probe.")" "refused: main is red: probe."

# --- Main: settings, pages and statuses ----------------------------------------

fresh
add_main_run completed failure github-actions 132710994186
setting ignore-main-check probe
expect "main: ignore-main-check drops a check" "$(verdict)" merge

fresh
cp "$T/case/api/commits~main~check-runs.json" "$T/case/api/commits~main~check-runs.2.json"
edit "commits~main~check-runs.2.json" '.check_runs = [.check_runs[0] + {id: 1, name: "probe", conclusion: "failure"}]'
expect "main: a failure on the second page counts" "$(says "$(verdict)" "main is red: probe.")" "refused: main is red: probe."

fresh
rm "$T/case/api/commits~main~check-runs.json"
expect "main: unreadable check runs refuse" "$(says "$(verdict)" "Couldn't read main's checks.")" "refused: Couldn't read main's checks."

for state in success pending failure error; do
  fresh
  edit "commits~main~status.json" --arg s "$state" '.statuses += [{context: "probe", state: $s, target_url: "https://ci.example.com/probe", created_at: "2026-12-13T09:05:00Z"}]'
  case "$state" in failure|error) want="refused: main is red: probe." ;; *) want=merge ;; esac
  expect "main: a commit status that is $state" "$(says "$(verdict)" "main is red: probe.")" "$want"
done

fresh
rm "$T/case/api/commits~main~status.json"
expect "main: unreadable commit statuses refuse" "$(says "$(verdict)" "Couldn't read main's commit statuses.")" "refused: Couldn't read main's commit statuses."

# --- Main red, and a PR that fixes it --------------------------------------------

fresh
add_main_run completed failure github-actions 132710994186
edit pr-view.json '.labels += [{id: "LA_probe", name: "main-fix", description: "", color: "d73a4a"}]'
add_pr_check COMPLETED SUCCESS
expect "main-fix: a PR that passes main's failing check" "$(verdict)" merge

fresh
add_main_run completed failure github-actions 132710994186
edit pr-view.json '.labels += [{id: "LA_probe", name: "main-fix", description: "", color: "d73a4a"}]'
expect "main-fix: a PR that hasn't run main's failing check" "$(says "$(verdict)" "this main-fix PR hasn't passed: probe.")" "refused: this main-fix PR hasn't passed: probe."

# --- The PR's own checks ---------------------------------------------------------

for status in REQUESTED QUEUED IN_PROGRESS WAITING PENDING COMPLETED; do
  if [ "$status" = COMPLETED ]; then
    conclusions="SUCCESS FAILURE NEUTRAL CANCELLED SKIPPED TIMED_OUT ACTION_REQUIRED STALE STARTUP_FAILURE"
  else
    conclusions="-"
  fi
  for conclusion in $conclusions; do
    fresh
    if [ "$conclusion" = - ]; then add_pr_check "$status" ""; state=$status; else add_pr_check "$status" "$conclusion"; state=$conclusion; fi
    if [ "$(pr_state_ok "$state")" = yes ]; then want=merge; else want="refused: Check \"probe\" is $state on the PR."; fi
    label=$status; [ "$conclusion" = - ] || label="$status, $conclusion"
    expect "PR: a check run $label" "$(says "$(verdict)" "Check \"probe\" is $state on the PR.")" "$want"
  done
done

for state in SUCCESS PENDING FAILURE ERROR EXPECTED; do
  fresh
  add_pr_status "$state"
  if [ "$(pr_state_ok "$state")" = yes ]; then want=merge; else want="refused: Check \"probe\" is $state on the PR."; fi
  expect "PR: a commit status $state" "$(says "$(verdict)" "Check \"probe\" is $state on the PR.")" "$want"
done

# The job that mirrors the review into a status is cancelled as reviews come
# in, so its state never holds the PR. The status it sets does.
fresh
add_pr_check COMPLETED CANCELLED loop-review-verdict
expect "PR: a cancelled loop-review-verdict job doesn't hold it" "$(verdict)" merge

fresh
add_pr_status PENDING loop-review
expect "PR: a pending loop-review status holds it" "$(says "$(verdict)" "Check \"loop-review\" is PENDING on the PR.")" "refused: Check \"loop-review\" is PENDING on the PR."

# A failing loop-review status beside a review that clears the PR. Set after
# the review, the CI job disagrees with the gate, as an old copy of
# templates/ci/loop-review.yml would. Set before it, the job hasn't run on the
# review yet: a wait, until 10 minutes have passed.
# The gate reads that status's description from the head's combined status
# (issue 206): the template's own failures after a pass on a shared commit
# say to re-run a loop-review job, and only a re-run of loop-review-verdict on
# this PR clears them, so the gate names that instead of a new template copy.
# head_status <description>: records the head's combined status with a
# failing loop-review status that says <description>.
head_status() {
  jq -n --arg d "$1" --arg sha "$HEAD_SHA" '{state: "failure", sha: $sha, total_count: 1,
    statuses: [{context: "loop-review", state: "failure", description: $d,
      created_at: "2026-12-13T09:30:00Z", updated_at: "2026-12-13T09:30:00Z", target_url: null}]}' > "$T/case/api/commits~head~status.json"
  route "GET repos/ky1ejs/kstack/commits/$HEAD_SHA/status?per_page=100" "commits~head~status.json"
}
after_review() {
  fresh
  add_pr_status FAILURE loop-review
  edit pr-view.json '(.statusCheckRollup[] | select(.context == "loop-review") | .startedAt) = "2026-12-13T09:30:00Z"'
}
after_review
head_status "The review was on fde7819; the PR's changes are different now"
expect "PR: a failing loop-review status set after a review that clears the PR" "$(says "$(verdict)" "set after the latest review, which clears its current changes. The repo's loop-review workflow is likely older")" "refused: set after the latest review, which clears its current changes. The repo's loop-review workflow is likely older"

RERUN="The human re-runs the loop-review-verdict job on this PR (or pushes to it), which sets its verdict again"
after_review
head_status "Loop PR #60 may be on this commit: re-run loop-review-verdict on it"
expect "PR: a failing loop-review status the verdict job's second read set after a clearing review" "$(says "$(verdict)" "$RERUN")" "refused: $RERUN"

after_review
head_status "The PRs on this commit won't read after the hand-back: re-run loop-review-handback"
expect "PR: a failing loop-review status the hand-back set after a clearing review" "$(says "$(verdict)" "$RERUN")" "refused: $RERUN"

after_review
expect "PR: a failing loop-review status set after a clearing review, its description unread" "$(says "$(verdict)" "the gate couldn't read the status's description")" "refused: the gate couldn't read the status's description"

fresh
add_pr_status FAILURE loop-review
expect "PR: a failing loop-review status the job left 10 minutes after the review" "$(says "$(verdict)" "its job hasn't run on that review in 10 minutes")" "refused: its job hasn't run on that review in 10 minutes"

fresh
add_pr_status FAILURE loop-review
edit "pulls~60~reviews.json" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '(.[] | select(.id == 6319015460) | .submitted_at) = $t'
expect "PR: a failing loop-review status from before a review a minute old" "$(says "$(verdict)" "its job hasn't finished on the latest review")" "refused: its job hasn't finished on the latest review"

# A job still queued or running is a wait too, for the same 10 minutes from
# the review (issue 143): one stuck in the queue, through a runner outage or a
# check run GitHub leaves queued, goes to the human after that.
fresh
add_pr_status FAILURE loop-review
edit "pulls~60~reviews.json" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '(.[] | select(.id == 6319015460) | .submitted_at) = $t'
edit pr-view.json --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '(.statusCheckRollup[] | select(.context == "loop-review") | .startedAt) = $t'
add_pr_check IN_PROGRESS "" loop-review-verdict
expect "PR: a failing loop-review status while its job runs again on a review a minute old" "$(says "$(verdict)" "its job hasn't finished on the latest review, which clears the PR's current changes. Run the gate again in a minute.")" "refused: its job hasn't finished on the latest review, which clears the PR's current changes. Run the gate again in a minute."

fresh
add_pr_status FAILURE loop-review
edit "pulls~60~reviews.json" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '(.[] | select(.id == 6319015460) | .submitted_at) = $t'
add_pr_check QUEUED "" loop-review-verdict
expect "PR: a failing loop-review status from before a review a minute old, its job queued" "$(says "$(verdict)" "Run the gate again in a minute.")" "refused: Run the gate again in a minute."

for job in QUEUED IN_PROGRESS; do
  fresh
  add_pr_status FAILURE loop-review
  add_pr_check "$job" "" loop-review-verdict
  v=$(verdict)
  # The stuck-job reason shares no words with the wait's, so a parent reading
  # LOOP.md step 5 can't take it for "Mergeability not known yet".
  expect "PR: a failing loop-review status, its job $job 10 minutes after the review" "$(says "$v" "its job is still queued or running, more than 10 minutes after that review, which clears its current changes.") $(printf '%s' "$v" | grep -c -e 'Run the gate again in a minute' -e "hasn't finished on the latest review")" "refused: its job is still queued or running, more than 10 minutes after that review, which clears its current changes. 0"
done

# A status set after the review shows the job ran on it, so a run still going
# 10 minutes on, even one that started a minute ago on a later review event,
# points to an old copy of the workflow, not a stuck job.
for job in QUEUED IN_PROGRESS; do
  fresh
  add_pr_status FAILURE loop-review
  edit pr-view.json '(.statusCheckRollup[] | select(.context == "loop-review") | .startedAt) = "2026-12-13T09:30:00Z"'
  add_pr_check "$job" "" loop-review-verdict
  edit pr-view.json --arg t "$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)" '(.statusCheckRollup[] | select(.name == "loop-review-verdict") | .startedAt) = $t'
  expect "PR: a failing loop-review status set after the review, its job $job 10 minutes after it" "$(says "$(verdict)" "is likely older than agent-loop's templates/ci/loop-review.yml")" "refused: is likely older than agent-loop's templates/ci/loop-review.yml"
done

fresh
edit pr-view.json '.statusCheckRollup = [{__typename: "StatusContext", context: "loop-review", state: "SUCCESS", startedAt: null, targetUrl: null}]'
expect "PR: only the review's own status isn't CI" "$(says "$(verdict)" "No CI checks ran")" "refused: No CI checks ran"
setting require-ci no
expect "PR: unless GOAL.md says require-ci: no" "$(verdict)" merge

# --- The rest of the gate, on the recording ----------------------------------------

# Issue 73 and docs/decisions/0007. GitHub's pull request "mergeable" field
# says whether a PR merges into its base without conflicts: MERGEABLE,
# CONFLICTING, or UNKNOWN while GitHub is still working it out. By default a
# branch behind main merges when GitHub says MERGEABLE; the rest of the gate
# still applies. "- require-up-to-date: yes" refuses any branch behind main.
behind_case() { fresh; edit "compare~main...$HEAD_SHA.json" '.behind_by = 2'; edit pr-view.json --arg m "$1" '.mergeable = $m'; }
behind_case MERGEABLE
expect "behind main, clean, setting unset" "$(verdict)" merge
behind_case MERGEABLE; setting require-up-to-date "yes [given]"
expect "behind main, clean, require-up-to-date: yes" "$(says "$(verdict)" "2 commits behind main")" "refused: 2 commits behind main"
behind_case CONFLICTING
expect "behind main, conflicting" "$(says "$(verdict)" "conflicts with it")" "refused: conflicts with it"
behind_case UNKNOWN
expect "behind main, mergeability unknown" "$(says "$(verdict)" "hasn't said yet")" "refused: hasn't said yet"
# Issue 81: when main's own rules still require an up-to-date branch, GitHub
# says BEHIND in mergeStateStatus and refuses the merge, so the gate refuses
# it too and names the rule.
behind_case MERGEABLE; edit pr-view.json '.mergeStateStatus = "BEHIND"'
expect "behind main, main's rules require an up-to-date branch" "$(says "$(verdict)" "rules still require an up-to-date branch")" "refused: rules still require an up-to-date branch"
behind_case MERGEABLE; edit pr-view.json '.mergeStateStatus = "UNKNOWN"'
expect "behind main, merge state not worked out yet" "$(says "$(verdict)" "hasn't said yet whether main's rules let it merge")" "refused: hasn't said yet whether main's rules let it merge"
behind_case MERGEABLE; add_pr_check COMPLETED FAILURE
expect "behind main, clean, a failed check" "$(says "$(verdict)" "is FAILURE on the PR")" "refused: is FAILURE on the PR"

fresh
edit pr-view.json '.isDraft = true'
expect "a draft" "$(says "$(verdict)" "is a draft")" "refused: is a draft"

fresh
edit pr-view.json '.state = "MERGED"'
expect "a PR that isn't open" "$(says "$(verdict)" "isn't open")" "refused: isn't open"

fresh
edit graphql.json '.data.repository.pullRequest.reviewThreads.nodes[1].isResolved = false'
expect "an unresolved review thread" "$(says "$(verdict)" "1 review threads are unresolved")" "refused: 1 review threads are unresolved"

fresh
edit "pulls~60~reviews.json" '(.[] | select(.id == 6319015460) | .body) |= sub("\"ok to merge\", \"blocking\": 0"; "\"changes needed\", \"blocking\": 1")'
expect "a latest review that wants changes" "$(says "$(verdict)" "says \"changes needed\" with 1 blocking")" "refused: says \"changes needed\" with 1 blocking"

NEW_HEAD=1111111111111111111111111111111111111111
fresh
edit pr-view.json --arg h "$NEW_HEAD" '.headRefOid = $h'
cp "$T/case/api/compare~main...$HEAD_SHA.json" "$T/case/api/compare~main...$NEW_HEAD.json"
route "GET repos/ky1ejs/kstack/compare/main...$NEW_HEAD" "compare~main...$NEW_HEAD.json"
edit "compare~main...$NEW_HEAD.json" '.files += [{filename: "README.md", status: "modified", sha: "2222222222222222222222222222222222222222", additions: 1, deletions: 0, changes: 1}]'
expect "a push after the review" "$(says "$(verdict)" "Run the cold review again.")" "refused: Run the cold review again."

fresh
edit pr-view.json --arg h "$NEW_HEAD" '.headRefOid = $h'
cp "$T/case/api/compare~main...$HEAD_SHA.json" "$T/case/api/compare~main...$NEW_HEAD.json"
route "GET repos/ky1ejs/kstack/compare/main...$NEW_HEAD" "compare~main...$NEW_HEAD.json"
expect "a rebase after the review that changed nothing" "$(verdict)" merge

# A rebase onto a main that changed lines above the PR's own: the merge base
# moves, and so do the patch's hunk headers (and the file's blob ID), but not
# its lines. On the same merge base, a moved hunk is the author's own change.
moved_case() { # <the new head's merge base> <the new head's patch>
  fresh
  edit pr-view.json --arg h "$NEW_HEAD" '.headRefOid = $h'
  edit "compare~main...$HEAD_SHA.json" '.merge_base_commit = {sha: "4444444444444444444444444444444444444444"} | .files[0].patch = "@@ -10,3 +10,4 @@ intro\n a\n+b\n c\n d"'
  cp "$T/case/api/compare~main...$HEAD_SHA.json" "$T/case/api/compare~main...$NEW_HEAD.json"
  route "GET repos/ky1ejs/kstack/compare/main...$NEW_HEAD" "compare~main...$NEW_HEAD.json"
  edit "compare~main...$NEW_HEAD.json" --arg mb "$1" --arg p "$2" '.merge_base_commit.sha = $mb | .files[0].patch = $p | .files[0].sha = "3333333333333333333333333333333333333333"'
}
moved_case 5555555555555555555555555555555555555555 $'@@ -14,3 +14,4 @@ intro\n a\n+b\n c\n d'
expect "a rebase that only moved the PR's lines" "$(verdict)" merge

moved_case 5555555555555555555555555555555555555555 $'@@ -14,3 +14,4 @@ intro\n a\n+B\n c\n d'
expect "a rebase that moved the PR's lines and changed one" "$(says "$(verdict)" "Run the cold review again.")" "refused: Run the cold review again."

moved_case 4444444444444444444444444444444444444444 $'@@ -14,3 +14,4 @@ intro\n a\n+b\n c\n d'
expect "a push on the same merge base that moved an edit" "$(says "$(verdict)" "Run the cold review again.")" "refused: Run the cold review again."

# A loop-review status failing because the review is stale gives the review's
# reason, not the one about an old copy of the CI job.
moved_case 4444444444444444444444444444444444444444 $'@@ -14,3 +14,4 @@ intro\n a\n+b\n c\n d'
add_pr_status FAILURE loop-review
v=$(verdict)
expect "a failing loop-review status beside a stale review" "$(says "$v" "Run the cold review again.") $(printf '%s' "$v" | grep -c 'Check "loop-review"')" "refused: Run the cold review again. 0"

summary
