#!/usr/bin/env bash
# Shared helpers for the agent-loop harness scripts.
#
# Every script reads the hook's JSON on stdin, decides with no model involved,
# and blocks a step by printing the reason to stderr and exiting 2. Claude Code,
# Codex and Cursor all treat exit 2 as "deny". With --cursor, scripts also print
# Cursor's JSON permission, because Cursor reads stdout for permission hooks.
#
# The harness does nothing unless a loop run is active in the repo the agent
# works in, so the plugin is safe to leave installed:
#   - AGENT_LOOP_RUN_DIR names the run folder, or
#   - <git-common-dir>/loop/active holds the run folder's path on its first line.
# The run folder holds GOAL.md, whose "- key: value" lines are read below.

AL_CURSOR=0
AL_INPUT=""
AL_RUN_DIR=""
AL_REASONS=""

al_parse_args() {
  for arg in "$@"; do
    case "$arg" in
      --cursor) AL_CURSOR=1 ;;
    esac
  done
}

al_read_input() {
  AL_INPUT=$(cat)
}

al_has_jq() {
  command -v jq >/dev/null 2>&1
}

# al_json <jq filter>: prints the filter's result from the hook input, or nothing.
al_json() {
  printf '%s' "$AL_INPUT" | jq -r "($1) // empty" 2>/dev/null
}

# al_cwd_given: the cwd the hook input names, which may be empty.
al_cwd_given() {
  if al_has_jq; then
    al_json '.cwd'
  else
    # Rough read so that a missing jq still finds the run and fails closed.
    printf '%s' "$AL_INPUT" | sed -nE 's/.*"cwd"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -n 1
  fi
}

# al_cwd_candidates: the folders the input or environment names when the cwd
# is empty, one a line: each workspace root, then the project folder that
# Cursor or Claude Code puts in the environment.
al_cwd_candidates() {
  local list
  if al_has_jq; then
    printf '%s' "$AL_INPUT" | jq -r '(.workspace_roots // [])[] | strings' 2>/dev/null
  else
    list=$(printf '%s' "$AL_INPUT" | sed -nE 's/.*"workspace_roots"[[:space:]]*:[[:space:]]*\[([^]]*)\].*/\1/p' | head -n 1)
    # Each quoted string in the list, one a line, with nothing but bash.
    while :; do
      case "$list" in *\"*\"*) ;; *) break ;; esac
      list=${list#*\"}
      printf '%s\n' "${list%%\"*}"
      list=${list#*\"}
    done
  fi
  printf '%s\n%s\n' "${CURSOR_PROJECT_DIR:-}" "${CLAUDE_PROJECT_DIR:-}"
}

# al_cwd: the folder the agent works in. The hook's own cwd is that folder
# whenever it names one. Cursor can send an empty cwd and name the folder only
# in workspace_roots, and cursor-agent does the same for Claude Code hooks it
# imports. Then the hook's own working folder is kept whenever it finds a run,
# as it was before, including a run named by AGENT_LOOP_RUN_DIR. Only when it
# finds none is the first of these taken whose repo has an active loop marker:
# each workspace root, then the project folder that Cursor or Claude Code puts
# in the environment. So a hook started in a loop worktree keeps checking that
# worktree, and a guess can only add a refusal, never lift one. al_cwd_others
# names the folders that hard-stops.sh also checks when AGENT_LOOP_RUN_DIR
# keeps the hook's own folder.
al_cwd() {
  local cwd dir
  cwd=$(al_cwd_given)
  if [ -n "$cwd" ] && [ -d "$cwd" ]; then
    printf '%s' "$cwd"
    return 0
  fi
  # The hook's own folder keeps the run it finds today, AGENT_LOOP_RUN_DIR
  # included, so no guess below can take a refusal away from it.
  if al_find_run_dir "$PWD"; then
    printf '%s' "$PWD"
    return 0
  fi
  while IFS= read -r dir; do
    # The folder's own loop marker, not al_find_run_dir: with AGENT_LOOP_RUN_DIR
    # set, that finds a run from any folder, and the checks that read the repo
    # would then look in one with no loop.
    if [ -n "$dir" ] && [ -d "$dir" ] && al_has_loop_marker "$dir"; then
      printf '%s' "$dir"
      return 0
    fi
  done <<EOF
$(al_cwd_candidates)
EOF
  printf '%s' "$PWD"
}

# al_cwd_others: the other folders to check, one a line, when AGENT_LOOP_RUN_DIR
# names the run and the cwd is empty. al_cwd keeps the hook's own folder
# because the variable names the run, but that folder may be outside the repo
# the agent works in, so the checks that read the repo would find nothing or
# the wrong repo there. Each workspace root or project folder that is inside a
# git repo is named here, wherever the run folder is, and hard-stops.sh refuses
# if the check from any of them refuses. A check from an extra folder can only
# add a refusal.
# Prints nothing when the hook's own repo is the loop's: its marker names this
# run, or its git common dir holds the run folder, as for a loop worktree. That repo
# is already checked from the more specific folder. Otherwise it skips a
# candidate in the hook's own repo, for the same reason. A hook started in
# another repo can't tell which repo the step runs in, so it checks both.
# Prints nothing when the cwd is given, or in the second check itself
# (AL_RECHECK), so the hook never calls itself more than once a folder.
al_cwd_others() {
  local cwd dir own common run marked seen="
"
  [ -n "${AGENT_LOOP_RUN_DIR:-}" ] || return 0
  [ -z "${AL_RECHECK:-}" ] || return 0
  cwd=$(al_cwd_given)
  if [ -n "$cwd" ] && [ -d "$cwd" ]; then return 0; fi
  own=$(al_common_dir "$PWD")
  if [ -n "$own" ]; then
    own=$(cd "$own" && pwd -P) || own=
    run=$(cd "$AGENT_LOOP_RUN_DIR" 2>/dev/null && pwd -P) || run=
    if [ -n "$own" ] && [ -n "$run" ]; then
      case "$run/" in "$own"/*) return 0 ;; esac
      # A marker counts only when it names this run: a marker for another
      # run in the hook's own repo says nothing about where this run's repo is.
      if [ -f "$own/loop/active" ]; then
        marked=$(head -n 1 "$own/loop/active")
        marked=$(cd "$marked" 2>/dev/null && pwd -P) || marked=
        [ "$marked" = "$run" ] && return 0
      fi
    fi
  fi
  while IFS= read -r dir; do
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    dir=$(cd "$dir" && pwd -P) || continue
    case "$seen" in *"
$dir
"*) continue ;; esac
    seen="$seen$dir
"
    common=$(al_common_dir "$dir")
    [ -n "$common" ] || continue
    common=$(cd "$common" && pwd -P) || continue
    [ "$common" = "$own" ] && continue
    printf '%s\n' "$dir"
  done <<EOF
$(al_cwd_candidates)
EOF
  return 0
}

# al_has_loop_marker <dir>: the repo that holds <dir> has an active loop marker.
al_has_loop_marker() {
  local common
  common=$(al_common_dir "$1") && [ -n "$common" ] && [ -f "$common/loop/active" ]
}

al_common_dir() {
  git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
}

AL_MARKER=""
AL_COMMON=""

# al_find_run_dir <cwd>: sets AL_RUN_DIR, AL_MARKER and AL_COMMON, the git
# common dir that holds the marker; returns 1 when no loop run is active. A
# folder in a repo of its own under another repo's loop/ folder, such as a cold
# reviewer's clone in <run-dir>/work/ (REVIEW.md step 4), finds that repo's run
# (al_enclosing_loop_dir), so the hard stops hold inside the clone too. With
# AGENT_LOOP_RUN_DIR, AL_COMMON stays empty.
al_find_run_dir() {
  local cwd=$1 common marker
  AL_COMMON=""
  if [ -n "${AGENT_LOOP_RUN_DIR:-}" ]; then
    AL_RUN_DIR=$AGENT_LOOP_RUN_DIR
    return 0
  fi
  common=$(al_common_dir "$cwd") || common=""
  if [ -z "$common" ] || [ ! -f "$common/loop/active" ]; then
    common=$(al_enclosing_loop_dir "$cwd") || return 1
  fi
  marker="$common/loop/active"
  AL_MARKER=$marker
  # shellcheck disable=SC2034 # read by hard-stops.sh
  AL_COMMON=$common
  AL_RUN_DIR=$(head -n 1 "$marker")
  [ -n "$AL_RUN_DIR" ] || AL_RUN_DIR="$common/loop"
  return 0
}

# al_enclosing_loop_dir <dir>: prints the git common dir whose loop/ folder
# holds <dir> and has an active marker, going up one loop/ folder at a time
# (issue 169). The folder above loop/ must be that repo's own git common dir,
# so a work tree with a loop/active file of its own doesn't count. Returns 1
# when there is none, or when <dir>'s path holds no loop/ folder, so a repo
# elsewhere costs no git call. A run folder outside its repo's git common dir
# isn't found this way: AGENT_LOOP_RUN_DIR names that one. Each step keeps a
# trailing slash, so a run folder that is itself named loop (goal slug loop,
# <common>/loop/loop/) still leaves <common>/loop/ for the next step.
al_enclosing_loop_dir() {
  local up dir common
  up=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  up="$up/"
  while :; do
    case "$up" in */loop/*) ;; *) return 1 ;; esac
    up="${up%/loop/*}/"
    dir=${up%/}
    dir=${dir:-/}
    [ -f "${up}loop/active" ] || continue
    common=$(al_common_dir "$dir") && [ -n "$common" ] || continue
    common=$(cd "$common" 2>/dev/null && pwd -P) || continue
    if [ "$common" = "$dir" ]; then
      printf '%s' "$dir"
      return 0
    fi
  done
}

# al_clean_value <key>: turns "- key: value [source]" lines into bare values.
# Drops the key, a trailing source note in square brackets, and backticks
# around the value.
al_clean_value() {
  sed -E "s/^[[:space:]]*[-*][[:space:]]+$1:[[:space:]]*//; s/[[:space:]]+\[[^]]*\][[:space:]]*\$//; s/[[:space:]]+\$//; s/^\`(.*)\`\$/\\1/"
}

# al_setting <key> [default]: the value of the first "- key: value" line in GOAL.md.
al_setting() {
  local key=$1 default=${2:-} value=""
  if [ -f "$AL_RUN_DIR/GOAL.md" ]; then
    value=$(grep -E "^[[:space:]]*[-*][[:space:]]+${key}:" "$AL_RUN_DIR/GOAL.md" | head -n 1 \
      | al_clean_value "$key")
  fi
  if [ -n "$value" ]; then printf '%s' "$value"; else printf '%s' "$default"; fi
}

# al_settings <key>: every value of "- key: value" lines in GOAL.md, one per line.
al_settings() {
  local key=$1
  [ -f "$AL_RUN_DIR/GOAL.md" ] || return 0
  grep -E "^[[:space:]]*[-*][[:space:]]+${key}:" "$AL_RUN_DIR/GOAL.md" \
    | al_clean_value "$key"
}

# al_main_check_runs <host> <owner/repo> <ref>: the check runs on <ref>'s
# latest commit that speak for that commit's own code, in AL_MAIN_RUNS, one
# per line as name<TAB>status<TAB>conclusion. It sets variables rather than
# printing, so call it directly, not in $(...). An empty host leaves gh's default, and
# "{owner}/{repo}" lets gh fill in the current repo.
#
# GitHub attaches runs of workflows started by workflow_run,
# pull_request_target, issue_comment and similar events to the default
# branch's latest commit, whichever PR started them: a review gate or a
# labeller then shows on main, often cancelled by its own concurrency group.
# Those runs say nothing about main's code, so a GitHub Actions run counts
# only when its event is push, schedule, workflow_dispatch or
# repository_dispatch. Runs with the event "dynamic" come from setups the host
# manages, such as code scanning's default setup, not the repo's workflows, so
# they don't count either (issue 63). Runs from other apps, and Actions runs
# whose event can't be found, always count. Also left out:
#   - checks named by "- ignore-main-check: <name>" lines in GOAL.md
#   - a cancelled run, when a counted run of the same name finished later on
#     the same commit and passed
# If the workflow runs can't be read, every run counts, as before this
# filter, and AL_MAIN_EVENTS_READ is set to no. Returns 1 if the check runs
# can't be read.
AL_MAIN_EVENTS_READ=yes
AL_MAIN_RUNS=""
al_main_check_runs() {
  local host=$1 repo=$2 ref=$3 runs sha ev_raw events ignore
  local host_args=()
  [ -z "$host" ] || host_args=(--hostname "$host")
  AL_MAIN_EVENTS_READ=yes
  AL_MAIN_RUNS=""
  runs=$(gh api ${host_args[@]+"${host_args[@]}"} --paginate "repos/$repo/commits/$ref/check-runs?per_page=100" \
    --jq '.check_runs[] | {name, status, conclusion, completed_at, head_sha, suite: (.check_suite.id // null), app: (.app.slug // "")}' 2>/dev/null) || return 1
  # Every page must read as JSON, or the list isn't trusted.
  runs=$(printf '%s' "$runs" | jq -sc '.' 2>/dev/null) || return 1
  events='[]'
  if printf '%s' "$runs" | jq -e 'any(.[]; .app == "github-actions")' >/dev/null 2>&1; then
    sha=$(printf '%s' "$runs" | jq -r 'first(.[] | .head_sha // empty) // ""')
    if [ -n "$sha" ] \
      && ev_raw=$(gh api ${host_args[@]+"${host_args[@]}"} --paginate "repos/$repo/actions/runs?head_sha=$sha&per_page=100" \
        --jq '.workflow_runs[] | {suite: .check_suite_id, event}' 2>/dev/null) \
      && events=$(printf '%s' "$ev_raw" | jq -sce 'if all(.[]; type == "object") then . else error("not a run list") end' 2>/dev/null); then
      :
    else
      events='[]'
      AL_MAIN_EVENTS_READ=no
    fi
  fi
  ignore=$(al_settings ignore-main-check | jq -Rsc 'split("\n") | map(select(length > 0))')
  # shellcheck disable=SC2034 # read by the scripts that source lib.sh
  AL_MAIN_RUNS=$(printf '%s' "$runs" | jq -r --argjson events "$events" --argjson ignore "$ignore" --arg read "$AL_MAIN_EVENTS_READ" '
    def passed: . == "success" or . == "neutral" or . == "skipped";
    ($events | map({key: (.suite | tostring), value: .event}) | from_entries) as $ev
    | [ .[]
        | select(.name as $n | any($ignore[]; . == $n) | not)
        | select(
            $read != "yes" or .app != "github-actions" or .suite == null
            or (($ev[.suite | tostring] // "push") as $e
                | any(["push", "schedule", "workflow_dispatch", "repository_dispatch"][]; . == $e))) ]
    | . as $all
    | .[]
    | select(
        (.conclusion == "cancelled"
         and (. as $r | any($all[]; .name == $r.name and .status == "completed"
                                    and (.conclusion | passed)
                                    and (.completed_at // "") > ($r.completed_at // ""))))
        | not)
    | "\(.name)\t\(.status)\t\(.conclusion // "-")"') || return 1
}

# al_main_statuses <host> <owner/repo> <ref>: the commit statuses on <ref>'s
# latest commit, in AL_MAIN_STATUSES, one per line as context<TAB>state,
# leaving out contexts that "- ignore-main-check:" lines in GOAL.md name.
# Call it directly, not in $(...). Returns 1 if they can't be read.
AL_MAIN_STATUSES=""
al_main_statuses() {
  local host=$1 repo=$2 ref=$3 raw ignore
  local host_args=()
  [ -z "$host" ] || host_args=(--hostname "$host")
  AL_MAIN_STATUSES=""
  raw=$(gh api ${host_args[@]+"${host_args[@]}"} --paginate "repos/$repo/commits/$ref/status?per_page=100" \
    --jq '.statuses[] | "\(.context)\t\(.state)"' 2>/dev/null) || return 1
  ignore=$(al_settings ignore-main-check)
  # shellcheck disable=SC2034 # read by the scripts that source lib.sh
  # The names go through the environment: some awks refuse a newline in -v.
  AL_MAIN_STATUSES=$(printf '%s\n' "$raw" | AL_IGNORE="$ignore" awk -F'\t' '
    BEGIN { n = split(ENVIRON["AL_IGNORE"], names, "\n"); for (i = 1; i <= n; i++) skip[names[i]] = 1 }
    NF && !($1 in skip)')
}

# al_main_required <host> <owner/repo> <branch>: the checks that <branch>'s
# rules require on pull requests, in AL_MAIN_REQUIRED, one name per line, read
# from the rulesets that apply to the branch and from classic branch
# protection where the token can see it (only admins can). Call it directly,
# not in $(...). Returns 1, with AL_MAIN_REQUIRED empty, when the rules can't
# be read or require no check: the caller then counts every failed check on
# the branch, as before issue 95, and says so.
AL_MAIN_REQUIRED=""
al_main_required() {
  local host=$1 repo=$2 branch=$3 rules prot req
  local host_args=()
  [ -z "$host" ] || host_args=(--hostname "$host")
  AL_MAIN_REQUIRED=""
  # The list is paged (30 rules a page by default), so read every page and
  # join them; a page that isn't a list means the read can't be trusted.
  rules=$(gh api ${host_args[@]+"${host_args[@]}"} --paginate "repos/$repo/rules/branches/$branch?per_page=100" 2>/dev/null) || return 1
  rules=$(printf '%s' "$rules" | jq -sce 'if length > 0 and all(.[]; type == "array") then add else error("not a rule list") end' 2>/dev/null) || return 1
  # GitHub answers 404 when there is no classic protection, and hides it from
  # anyone but an admin, so a failed read adds nothing.
  prot=$(gh api ${host_args[@]+"${host_args[@]}"} "repos/$repo/branches/$branch/protection" 2>/dev/null) || prot='{}'
  printf '%s' "$prot" | jq -e 'type == "object"' >/dev/null 2>&1 || prot='{}'
  req=$( { printf '%s' "$rules" | jq -r '.[] | select(.type == "required_status_checks") | (.parameters.required_status_checks // [])[] | .context // empty'
    printf '%s' "$prot" | jq -r '.required_status_checks | objects | (.contexts // [])[], ((.checks // [])[] | .context // empty)'
  } 2>/dev/null | awk 'NF && !seen[$0]++')
  [ -n "$req" ] || return 1
  # shellcheck disable=SC2034 # read by the scripts that source lib.sh
  AL_MAIN_REQUIRED=$req
}

# al_main_merged_checks <host> <owner/repo> <branch>: the checks and commit
# statuses that ran on the pull request whose merge made <branch>'s latest
# commit, in AL_MAIN_MERGED_CHECKS, one name per line. A skipped check didn't
# run, so it isn't listed. These are checks a pull request runs, so the same
# check failing on <branch> is one a pull request could have caught (issue
# 95). Call it directly, not in $(...). Returns 1, with the list empty, when
# the commit came from no merged pull request or nothing ran on it, and 2,
# with the list empty, when a read fails: the caller can't then tell which
# failed checks ran on that pull request, so it counts every one, as it does
# when the open PRs can't be read (issue 97).
AL_MAIN_MERGED_CHECKS=""
al_main_merged_checks() {
  local host=$1 repo=$2 branch=$3 sha head runs statuses
  local host_args=()
  [ -z "$host" ] || host_args=(--hostname "$host")
  AL_MAIN_MERGED_CHECKS=""
  sha=$(gh api ${host_args[@]+"${host_args[@]}"} "repos/$repo/commits/$branch" --jq '.sha' 2>/dev/null) || return 2
  [ -n "$sha" ] || return 2
  head=$(gh api ${host_args[@]+"${host_args[@]}"} "repos/$repo/commits/$sha/pulls" \
    --jq '[.[] | select(.merged_at != null) | .head.sha][0] // empty' 2>/dev/null) || return 2
  [ -n "$head" ] || return 1
  runs=$(gh api ${host_args[@]+"${host_args[@]}"} --paginate "repos/$repo/commits/$head/check-runs?per_page=100" \
    --jq '.check_runs[] | select(.conclusion != "skipped") | .name' 2>/dev/null) || return 2
  statuses=$(gh api ${host_args[@]+"${host_args[@]}"} --paginate "repos/$repo/commits/$head/status?per_page=100" \
    --jq '.statuses[] | .context' 2>/dev/null) || return 2
  # shellcheck disable=SC2034 # read by the scripts that source lib.sh
  AL_MAIN_MERGED_CHECKS=$(printf '%s\n%s\n' "$runs" "$statuses" | awk 'NF && !seen[$0]++')
  [ -n "$AL_MAIN_MERGED_CHECKS" ]
}

# al_main_split <failed names> [names on the PR]: sorts the failed checks and
# statuses on main into two lists, one name per line (issue 95):
#   AL_MAIN_GATING: checks a pull request could have caught, which hold
#     merges. These are the ones main's rules require on pull requests
#     (AL_MAIN_REQUIRED, from al_main_required), those whose name also shows
#     on the PR being merged, and those a "- gate-main-check: <name>" line in
#     GOAL.md names.
#   AL_MAIN_REPORT: every other failed check, such as a release, deploy or
#     upload job that runs only after a merge. These are reported, not gated.
# With AL_MAIN_REQUIRED empty (the rules couldn't be read, or require no
# check), every failed check gates, as before.
AL_MAIN_GATING=""
AL_MAIN_REPORT=""
al_main_split() {
  local bad=$1 on_pr=${2:-} gating
  AL_MAIN_GATING=""
  AL_MAIN_REPORT=""
  if [ -z "$AL_MAIN_REQUIRED" ]; then
    AL_MAIN_GATING=$(printf '%s\n' "$bad" | awk 'NF')
    return 0
  fi
  gating=$(printf '%s\n%s\n%s\n' "$AL_MAIN_REQUIRED" "$on_pr" "$(al_settings gate-main-check)")
  # The names go through the environment: some awks refuse a newline in -v.
  # shellcheck disable=SC2034 # read by the scripts that source lib.sh
  AL_MAIN_GATING=$(printf '%s\n' "$bad" | AL_GATING="$gating" awk '
    BEGIN { n = split(ENVIRON["AL_GATING"], names, "\n"); for (i = 1; i <= n; i++) if (names[i] != "") g[names[i]] = 1 }
    NF && ($0 in g)')
  # shellcheck disable=SC2034 # read by the scripts that source lib.sh
  AL_MAIN_REPORT=$(printf '%s\n' "$bad" | AL_GATING="$gating" awk '
    BEGIN { n = split(ENVIRON["AL_GATING"], names, "\n"); for (i = 1; i <= n; i++) if (names[i] != "") g[names[i]] = 1 }
    NF && !($0 in g)')
}

al_add_reason() {
  # The same reason once, though more than one check may find it.
  case "
$AL_REASONS
" in *"
- $1
"*) return 0 ;; esac
  if [ -z "$AL_REASONS" ]; then
    AL_REASONS="- $1"
  else
    AL_REASONS="$AL_REASONS
- $1"
  fi
}

al_allow() {
  if [ "$AL_CURSOR" = 1 ]; then
    printf '{"permission":"allow"}\n'
  fi
  exit 0
}

# al_version: this plugin's version, read from the plugin.json beside the
# harness folder. A refusal and the status name it, so the loop can tell which
# copy of the harness its hooks run when an older copy is still installed
# (LOOP.md: Starting a run).
al_version() {
  local dir v
  dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd) || dir=""
  v=$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$dir/plugin.json" 2>/dev/null | head -n 1)
  printf '%s\n' "${v:-unknown}"
}

# --- Run data (LOOP.md: Run data) ---------------------------------------------
#
# A run's id and its event log live in the run folder, which is never
# committed. Both are written only by the harness: the hard stops refuse an
# agent's write to either, to an earlier run's moved-aside copies
# (run-id*, events*.jsonl) and to the run id's lock (.run-id.lock). Nothing here may change what a script decides,
# so every failure is ignored.

# al_run_id: prints this run's id, writing it to <run-dir>/run-id on first use:
# the run folder's name, the UTC time and a random suffix, so two clones that
# run a goal of the same name get different ids. Prints nothing with no run.
# A run-id older than the loop/active marker belongs to an earlier run that
# used the same folder (intake writes a new marker), so it and that run's event
# log are moved aside to <name>.<old id> and a new id is made.
al_run_id() {
  local f id rand tmp
  [ -n "$AL_RUN_DIR" ] && [ -d "$AL_RUN_DIR" ] || return 0
  f="$AL_RUN_DIR/run-id"
  if [ -s "$f" ] && al_run_id_current "$f"; then
    head -n 1 "$f"
    return 0
  fi
  # Only the script holding the lock moves the old run aside; the others wait
  # for it, then read the new id. The lock is .run-id.lock, a name an export's
  # run-id.* glob for earlier runs' ids doesn't match. Earlier
  # versions used run-id.lock (a folder, then a file) and, without perl or
  # flock, a run-id.lock.d folder; one left is empty.
  [ ! -d "$f.lock" ] || rmdir "$f.lock" 2>/dev/null
  [ ! -d "$f.lock.d" ] || rmdir "$f.lock.d" 2>/dev/null
  [ ! -f "$f.lock" ] || [ -s "$f.lock" ] || rm -f "$f.lock" 2>/dev/null
  [ ! -s "$f" ] || al_locked "$AL_RUN_DIR/.run-id.lock" sh -c "$AL_ROTATE_SH" sh "$f" "$AL_RUN_DIR" "${AL_MARKER:-}"
  if [ -s "$f" ] && al_run_id_current "$f"; then
    head -n 1 "$f"
    return 0
  fi
  rand=$(od -An -N3 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
  id="$(basename "$AL_RUN_DIR")-$(date -u +%Y%m%dT%H%M%SZ)-${rand:-0}"
  # Write a new file, then link it into place: ln fails when run-id already
  # exists, so when two scripts race the first id stays and the other script
  # prints it too. A reader never sees half an id. mktemp, not $$, names the
  # new file: subshells share $$.
  tmp=$(mktemp "$f.XXXXXX" 2>/dev/null) || tmp=""
  if [ -n "$tmp" ] && printf '%s\n' "$id" > "$tmp" 2>/dev/null; then
    # Where the file system has no hard links, fall back to a rename.
    ln "$tmp" "$f" 2>/dev/null || [ -e "$f" ] || mv -f "$tmp" "$f" 2>/dev/null
  fi
  [ -z "$tmp" ] || rm -f "$tmp"
  if [ -s "$f" ]; then head -n 1 "$f"; else printf '%s\n' "$id"; fi
}

# AL_ROTATE_SH <run-id file> <run dir> <marker>: run under the lock. If the
# run-id is older than the marker, links that run's event log and id to
# events.<old id>.jsonl and run-id.<old id>, never over an existing file, then
# removes the originals. Where the file system has no hard links it renames,
# still never over an existing file. A move cut short between link and remove
# (the script was killed) is finished by the next call. The event log goes first, so a script
# that finds no run-id finds no earlier run's log either.
# shellcheck disable=SC2016
AL_ROTATE_SH='f=$1 d=$2 m=$3
[ -s "$f" ] && [ -n "$m" ] && [ -f "$m" ] && [ "$m" -nt "$f" ] || exit 0
old=$(head -n 1 "$f")
aside() {
  [ -e "$1" ] || return 0
  if [ "$1" -ef "$2" ] || ln "$1" "$2" 2>/dev/null; then rm -f "$1"
  elif [ ! -e "$2" ]; then mv "$1" "$2" 2>/dev/null
  fi
}
aside "$d/events.jsonl" "$d/events.$old.jsonl"
aside "$f" "$d/run-id.$old"'

# al_locked <lock file> <command>...: runs the command holding an exclusive
# lock on the file, waiting up to 2 seconds for it. The lock is the operating
# system's (perl's flock), so it is freed when its holder exits, even when
# killed: a lock is never left behind and never needs clearing. Without perl
# it uses the flock command where there is one, with the same guarantee, and
# otherwise a lock folder (<lock file>.d) that is never cleared: a script
# killed holding it leaves later calls the earlier run's id until someone
# removes the folder. Returns 75 when the lock isn't taken.
al_locked() {
  local lock=$1 n=0
  shift
  if command -v perl >/dev/null 2>&1; then
    # $^F keeps the lock's file open through exec, so the command holds it.
    perl -MFcntl=:flock -e 'BEGIN { $^F = 255 } my $l = shift; open(my $fh, ">>", $l) or exit 75;
      for (1 .. 20) { if (flock($fh, LOCK_EX | LOCK_NB)) { exec { $ARGV[0] } @ARGV; exit 75 } select(undef, undef, undef, 0.1) } exit 75' "$lock" "$@"
    return
  fi
  if command -v flock >/dev/null 2>&1; then
    flock -w 2 -E 75 "$lock" "$@"
    return
  fi
  while ! mkdir "$lock.d" 2>/dev/null; do
    [ "$n" -lt 20 ] || return 75
    sleep 0.1 2>/dev/null || sleep 1
    n=$((n + 1))
  done
  "$@"
  n=$?
  rmdir "$lock.d" 2>/dev/null
  return "$n"
}

# al_run_id_current <run-id file>: the id was made in this run, not before the
# marker was last written. With no marker (AGENT_LOOP_RUN_DIR) it is current.
al_run_id_current() {
  [ -n "${AL_MARKER:-}" ] && [ -f "$AL_MARKER" ] || return 0
  ! [ "$AL_MARKER" -nt "$1" ]
}

# al_event <event> [<key> <value>]...: appends one JSON line to
# <run-dir>/events.jsonl with the time, the run id, this harness's version,
# the script and the event, then each key and value as a string. Needs jq;
# does nothing without it or without a run.
al_event() {
  local ev line i=0
  local ev_args=()
  [ -n "$AL_RUN_DIR" ] && [ -d "$AL_RUN_DIR" ] || return 0
  al_has_jq || return 0
  ev=$1
  shift
  # Each key and value goes in as its own --arg, which jq never reads as an
  # option, whatever the value starts with.
  while [ $# -gt 0 ]; do
    ev_args+=(--arg "k$i" "$1" --arg "v$i" "${2-}")
    i=$((i + 1))
    shift
    [ $# -gt 0 ] && shift
  done
  line=$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg run "$(al_run_id)" \
    --arg v "$(al_version)" --arg script "$(basename "$0")" --arg ev "$ev" \
    --argjson n "$i" ${ev_args[@]+"${ev_args[@]}"} \
    '{ts: $ts, run_id: $run, harness: $v, script: $script, event: $ev}
     + ([range(0; $n) as $i
         | {($ARGS.named["k\($i)"]): ($ARGS.named["v\($i)"] | .[0:2000])}] | add // {})' \
    2>/dev/null) || return 0
  printf '%s\n' "$line" >> "$AL_RUN_DIR/events.jsonl" 2>/dev/null || true
}

# al_deny <message>: blocks the step. The message goes to the agent.
al_deny() {
  local msg version
  version=$(al_version)
  msg="agent-loop harness $version blocked this step.
$1
If the step is needed, stop and ask the human (LOOP.md: When to ask)."
  # Name the run that turned the hooks on, since its marker outlives it: a
  # session outside the loop, or one after a done run, sees the cause.
  if [ -n "${AL_MARKER:-}" ]; then
    msg="$msg
The hooks are on because $AL_MARKER names the run folder $AL_RUN_DIR. The marker stays after a run stops: if the round log's newest entry says the run stopped as done, or no loop run should be going on in this clone, the human removes it: rm \"$AL_MARKER\""
  elif [ -n "${AGENT_LOOP_RUN_DIR:-}" ]; then
    msg="$msg
The hooks are on because AGENT_LOOP_RUN_DIR names the run folder $AGENT_LOOP_RUN_DIR."
  fi
  al_event refused reason "$1"
  if [ "$AL_CURSOR" = 1 ] && al_has_jq; then
    jq -cn --arg m "$msg" '{permission:"deny", user_message:$m, agent_message:$m}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

al_finish() {
  if [ -n "$AL_REASONS" ]; then
    al_deny "$AL_REASONS"
  fi
  al_allow
}


# --- CI workflows (LOOP.md: Hard stops) ----------------------------------------
#
# The loop may add and change GitHub Actions workflows, except the gate
# workflows: loop-review.yml (templates/ci/loop-review.yml) and each file a
# "- gate-workflow:" line in GOAL.md names. Workflow content it writes may not
# reach for the powers that could pass its own gate: a write token, the base
# repo's trigger context, commit statuses or check runs, the loop-review check,
# repo secrets, or a PR review or merge. Other CI systems keep a full stop,
# since their gate jobs share one file or folder with the rest.

# shellcheck disable=SC2034 # read by hard-stops.sh and merge-gate.sh
AL_OTHER_CI_RE='(^|/)\.gitlab-ci\.yml$|(^|/)\.circleci(/|$)|(^|/)\.buildkite(/|$)'

# al_gate_workflows: the gate workflows' file names, one per line. Besides
# loop-review.yml, the engineering plugin's review gate (review-gate.yml, and
# pr-events.yml, whose runs start it) is protected by default, so a repo that
# swapped loop-review for that gate keeps it protected without listing it.
al_gate_workflows() {
  printf '%s\n' loop-review.yml loop-review.yaml review-gate.yml review-gate.yaml pr-events.yml pr-events.yaml
  al_settings gate-workflow | sed -E 's#.*/##' | grep -v '^$'
}

# AL_GATE_SCRIPT_RE: files outside .github/workflows that a gate workflow runs
# from the default branch: the engineering review gate's script. A change to
# it changes who gets approved once it merges, so it is a gate file too.
# shellcheck disable=SC2034 # read by al_is_gate_path
AL_GATE_SCRIPT_RE='(^|/)\.github/scripts/review-gate\.c?js$'


# al_is_workflow_path <path>: the path is a GitHub Actions workflow file.
al_is_workflow_path() {
  case "$(al_norm_path "$1")" in .github/workflows/?*|*/.github/workflows/?*) return 0 ;; esac
  return 1
}

# al_norm_path <path>: folds // and /./, so a//b and a/./b read as a/b.
al_norm_path() {
  printf '%s' "$1" | sed -e 's#//*#/#g' -e ':a' -e 's#/\./#/#g' -e 'ta' -e 's#^\./##'
}

# al_is_gate_path <path>: the path is a gate workflow or gate script, a pattern
# that may match one, or a folder that holds them.
al_is_gate_path() {
  local p name g
  p=$(al_norm_path "$1")
  while :; do case "$p" in */) p=${p%/} ;; *) break ;; esac; done
  case "$p" in .github|*/.github|.github/workflows|*/.github/workflows) return 0 ;; esac
  if printf '%s' "$p" | grep -Eq -- "$AL_GATE_SCRIPT_RE"; then return 0; fi
  # A pattern in the gate script's folder may match the script.
  case "$p" in
    .github/scripts/*|*/.github/scripts/*)
      case "${p##*/}" in *'*'*|*'?'*|*'['*|*'{'*) return 0 ;; esac ;;
  esac
  al_is_workflow_path "$p" || return 1
  name=${p##*/}
  case "$name" in *'*'*|*'?'*|*'['*|*'{'*) return 0 ;; esac
  while IFS= read -r g; do
    [ -n "$g" ] && [ "$name" = "$g" ] && return 0
  done <<GATES_EOF
$(al_gate_workflows)
GATES_EOF
  return 1
}

# al_workflow_risks: reads workflow text on stdin, such as the lines a change
# adds, and prints one reason for each kind of content the loop may not write.
al_workflow_risks() {
  local t
  t=$(cat)
  printf '%s\n' "$t" | grep -Eq 'pull_request_target|workflow_run' \
    && echo "runs on pull_request_target or workflow_run, with the base repo's token and secrets"
  printf '%s\n' "$t" | grep -Eiq "write-all|:[[:space:]]*[\"']?write([\"'[:space:],}#]|\$)" \
    && echo "grants a write permission"
  printf '%s\n' "$t" | grep -Eq 'loop-review' \
    && echo "names the loop-review check"
  printf '%s\n' "$t" | grep -Eiq 'statuses|commit[-_]?status|check[-_]?runs?|check[-_]?suites?' \
    && echo "posts or reads commit statuses or check runs"
  printf '%s\n' "$t" | sed -E 's/secrets\.GITHUB_TOKEN//g' | grep -Eiq 'secrets' \
    && echo "reads a repo secret other than GITHUB_TOKEN"
  { printf '%s\n' "$t" | grep -Eq -- '--approve|APPROVE|mergePullRequest|PullRequestReview' \
    || printf '%s\n' "$t" | grep -Eiq 'gh[[:space:]]+pr[[:space:]]+(review|merge)|pulls/[^[:space:]]*/(merge|reviews)|repos/[^[:space:]]*/merges([^[:alnum:]_]|$)'; } \
    && echo "reviews, approves or merges a PR"
  return 0
}

# al_workflow_file_risks: reads a whole workflow file on stdin. As
# al_workflow_risks, and the file must set its token's permissions at the top,
# since without them it gets the repo's default token, which may write.
al_workflow_file_risks() {
  local t
  t=$(cat)
  printf '%s\n' "$t" | al_workflow_risks
  printf '%s\n' "$t" | grep -Eq '^permissions:' \
    || echo "sets no top-level permissions:, so it gets the repo's default token, which may write"
  return 0
}

# --- Run settings against the repo's (LOOP.md: Keeping settings current) ------
#
# GOAL.md is written at intake from .loop/settings.md and then locked, so a
# change merged to the repo's settings later doesn't reach a running goal.
# Reading the repo's file live would let a loop PR that changes it loosen the
# hook, so the harness reports the difference and the human edits GOAL.md.

# AL_SETTING_KEYS: every "- key:" line the harness reads, with the value it
# uses when the line is missing. Keys with no default have nothing after "=".
# Keep in step with GOAL.template.md's "Harness settings".
# shellcheck disable=SC2034 # read by al_settings_report
AL_SETTING_KEYS='main-branch=
branch-prefix=loop/
worktree-prefix=loop-
media-branch=loop-media
merging-deploys=no
may-merge-deploys=no
require-ci=yes
require-up-to-date=no
reviewer-login=
deny=
ignore-main-check=
gate-main-check=
gate-workflow='

# Keys that may appear on many lines; the rest are read from their first line.
AL_LIST_KEYS='deny ignore-main-check gate-main-check gate-workflow'

# al_file_settings <file> <key>: every value of "- key: value" lines in a file.
al_file_settings() {
  [ -f "$1" ] || return 0
  grep -E "^[[:space:]]*[-*][[:space:]]+$2:" "$1" | al_clean_value "$2"
}

# al_default_pins <file> <label> <key> <default>: reports the key's first line
# in the file when it is marked as a default. Its value is either today's
# default, pinned so a new one never reaches it, or an older default that has
# changed since, such as require-up-to-date before decision 0007.
al_default_pins() {
  local first value
  first=$(grep -E "^[[:space:]]*[-*][[:space:]]+$3:" "$1" 2>/dev/null | head -n 1)
  printf '%s' "$first" | grep -q '\[default' || return 0
  value=$(printf '%s\n' "$first" | al_clean_value "$3")
  if [ "$value" = "$4" ]; then
    printf 'pins a default: %s: %s: %s (leave the line out to follow the harness default)\n' "$2" "$3" "$value"
  else
    printf 'stale default: %s: %s: "%s" is marked [default], but the harness default is now "%s"\n' "$2" "$3" "$value" "$4"
  fi
}

# al_setting_direction <key> <goal-value> <repo-value>, or <key> added|dropped
# for a list key's line that only .loop/settings.md on main has (added) or
# only GOAL.md has (dropped): says whether main's line would loosen the run's
# rules if copied into GOAL.md, so the loop never recommends a loosening that
# a loop PR may have merged (LOOP.md: Keeping settings current).
AL_LOOSER=' (looser on main: keep GOAL.md'"'"'s line unless the human meant the change)'
AL_STRICTER=' (stricter on main)'
AL_NAMES=' (changes a name the hard stops guard: the human decides)'
al_setting_direction() {
  local key=$1 g r gy ry
  case "$key:$2" in
    deny:added|gate-workflow:added|gate-main-check:added|ignore-main-check:dropped)
      printf '%s' "$AL_STRICTER"; return 0 ;;
    deny:dropped|gate-workflow:dropped|gate-main-check:dropped|ignore-main-check:added)
      printf '%s' "$AL_LOOSER"; return 0 ;;
  esac
  g=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  r=$(printf '%s' "${3:-}" | tr '[:upper:]' '[:lower:]')
  # Each rule as on or off, the way the merge gate reads it; on is stricter,
  # except may-merge-deploys, where on lets a deploy merge.
  case "$key" in
    require-ci|merging-deploys)
      gy=yes; [ "$g" != no ] || gy=no
      ry=yes; [ "$r" != no ] || ry=no ;;
    require-up-to-date)
      gy=no; [ "$g" != yes ] || gy=yes
      ry=no; [ "$r" != yes ] || ry=yes ;;
    may-merge-deploys)
      gy=yes; [ "$g" != yes ] || gy=no
      ry=yes; [ "$r" != yes ] || ry=no ;;
    *)
      printf '%s' "$AL_NAMES"; return 0 ;;
  esac
  if [ "$gy" = "$ry" ]; then
    printf ' (same effect)'
  elif [ "$gy" = yes ]; then
    printf '%s' "$AL_LOOSER"
  else
    printf '%s' "$AL_STRICTER"
  fi
}

# al_settings_report <goal-file> [<repo-settings-file>]: one line per finding,
# nothing when GOAL.md is current. Findings:
#   differs: a harness key whose value in GOAL.md isn't the one in the repo's
#     .loop/settings.md (a missing line counts as the harness default), which
#     is either this goal's own override or a stale copy;
#   pins a default / stale default: a line marked [default], in GOAL.md or
#     .loop/settings.md, whose value is today's harness default (so a later
#     one never reaches it) or an older default that has since changed.
al_settings_report() {
  local goal=$1 repo=${2:-} entry key def g r first tmp
  tmp=$(mktemp -d) || return 1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    key=${entry%%=*}; def=${entry#*=}
    case " $AL_LIST_KEYS " in
      *" $key "*)
        [ -n "$repo" ] || continue
        al_file_settings "$goal" "$key" | sort -u > "$tmp/g"
        al_file_settings "$repo" "$key" | sort -u > "$tmp/r"
        comm -23 "$tmp/g" "$tmp/r" | while IFS= read -r g; do
          printf 'differs: %s: only GOAL.md has "%s"%s\n' "$key" "$g" "$(al_setting_direction "$key" dropped)"
        done
        comm -13 "$tmp/g" "$tmp/r" | while IFS= read -r r; do
          printf 'differs: %s: only .loop/settings.md on main has "%s"%s\n' "$key" "$r" "$(al_setting_direction "$key" added)"
        done
        continue
        ;;
    esac
    g=$(al_file_settings "$goal" "$key" | head -n 1)
    [ -n "$g" ] || g=$def
    if [ -n "$repo" ]; then
      r=$(al_file_settings "$repo" "$key" | head -n 1)
      [ -n "$r" ] || r=$def
      if [ "$g" != "$r" ]; then
        printf 'differs: %s: GOAL.md has "%s", .loop/settings.md on main has "%s"%s\n' "$key" "${g:-(none)}" "${r:-(none)}" "$(al_setting_direction "$key" "$g" "$r")"
      fi
    fi
    [ -z "$def" ] || al_default_pins "$goal" GOAL.md "$key" "$def"
    [ -z "$def" ] || [ -z "$repo" ] || al_default_pins "$repo" ".loop/settings.md on main" "$key" "$def"
  done <<KEYS_EOF
$AL_SETTING_KEYS
KEYS_EOF
  rm -rf "$tmp"
}
