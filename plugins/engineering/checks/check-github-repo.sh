#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/check-github-repo.sh. check-copies.sh compares a repo's copy with it.
# Audits a GitHub repository's settings against the GitHub rules (github.md in
# the engineering skill). Read-only: it never changes a setting.
#
# Usage: check-github-repo.sh [--repo owner/repo] [--check name]... [--approver-app] [--plan]
#        check-github-repo.sh --print-ruleset [--check name]...
#        check-github-repo.sh --repo owner/repo --update-ruleset id [--check name]... [--drop-check name]...
#
# Each --check names a status check the default branch must require besides
# review-gate, as the repo host shows it (a CI job's name). --approver-app also
# checks that the approver app is set up, for a repo whose admins' pull
# requests it approves. --plan also prints, for each thing missing, the gh
# command that would fix it, for a person to read and run; nothing is run. A
# comment that starts "# By hand:" is a step no command does; any other comment
# is about the command under it.
# --plan also warns about each --check that no workflow on the default branch
# seems to produce. --print-ruleset prints
# templates/github/ruleset-default-branch.json with the checks added.
# --update-ruleset prints the repo's ruleset <id> with the template's rules and
# bypass list merged in, for a PUT: it keeps the ruleset's name, enforcement,
# branches, other rules and required checks, and any pull request setting
# stricter than the template's. Each --drop-check names a required check to
# remove in the same write, so one check can replace another with no window in
# which neither is required. It prints a line to stderr for each value it
# changes or keeps, and warns about a required check no workflow produces.
#
# Prints one line per rule: "ok: ...", "missing: ..." or "unknown: ..." (it
# couldn't read the setting, usually because only an admin can), "note: ..." for
# a paid feature a private repo goes without (github.md), which doesn't change
# the exit code, and "warning: ..." for a required check that no workflow on the
# default branch seems to produce (a guess from the workflows' text; it doesn't
# change the exit code). Exit 0 when everything is ok, 1 when something is missing, 3 when
# nothing is missing but something couldn't be read or the script can't run.
# Needs gh and jq.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
TEMPLATES="$HERE/../templates/github"
ACTIONS_APP=15368 # the GitHub Actions app, which sets review-gate
TAB=$(printf '\t')

REPO=""
CHECKS=""
PLAN=0
PRINT=0
APPROVER=0
UPDATE=""
DROPS=""
need_value() {
  if [ $# -lt 2 ] || [ -z "$2" ]; then echo "check-github-repo: $1 needs a value" >&2; exit 3; fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--check|--drop-check|--update-ruleset) need_value "$@" ;;
  esac
  case "$1" in
    --repo) REPO=$2; shift 2 ;;
    --check) CHECKS="$CHECKS${CHECKS:+
}$2"; shift 2 ;;
    --drop-check) DROPS="$DROPS${DROPS:+
}$2"; shift 2 ;;
    --plan) PLAN=1; shift ;;
    --approver-app) APPROVER=1; shift ;;
    --print-ruleset) PRINT=1; shift ;;
    --update-ruleset) UPDATE=$2; shift 2 ;;
    *) echo "check-github-repo: unknown argument $1" >&2; exit 3 ;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "check-github-repo: needs jq" >&2; exit 3; }

if [ -n "$DROPS" ]; then
  [ -n "$UPDATE" ] || { echo "check-github-repo: --drop-check works only with --update-ruleset" >&2; exit 3; }
  while IFS= read -r d; do
    if [ "$d" = review-gate ] || printf '%s\n' "$CHECKS" | grep -Fqx -- "$d"; then
      echo "check-github-repo: --drop-check $d: the ruleset must require it (review-gate, or a --check)" >&2
      exit 3
    fi
  done <<DROPS_EOF
$DROPS
DROPS_EOF
fi

# The template with the --check names added to its required checks.
template() {
  jq --argjson c "$(printf '%s\n' "$CHECKS" | jq -R 'select(length > 0) | {context: .}' | jq -s .)" \
    '(.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks) += $c' \
    "$TEMPLATES/ruleset-default-branch.json"
}
if [ "$PRINT" = 1 ]; then
  template
  exit $?
fi

command -v gh >/dev/null 2>&1 || { echo "check-github-repo: needs gh" >&2; exit 3; }
if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) \
    || { echo "check-github-repo: can't tell which repo; pass --repo owner/repo" >&2; exit 3; }
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ERR="$WORK/err"
FIXES="$WORK/fixes"
: >"$FIXES"

# get <path>: the JSON at the API path. Fails when it can't be read; then
# not_found tells a 404 from any other failure.
get() { gh api "$1" 2>"$ERR"; }
not_found() { grep -q 'HTTP 404' "$ERR"; }
# get_all <path with ?> [<jq path to the list>]: every page of a list, as one
# array. Fails when a page can't be read.
get_all() {
  local page=1 all='[]' one
  while :; do
    one=$(get "$1&per_page=100&page=$page") || return 1
    one=$(printf '%s' "$one" | jq -c "${2:-.}")
    all=$(jq -cn --argjson a "$all" --argjson b "$one" '$a + $b')
    [ "$(printf '%s' "$one" | jq length)" -lt 100 ] && break
    page=$((page + 1))
  done
  printf '%s' "$all"
}

MISSING=0
UNKNOWN=0
ok() { echo "ok: $1"; }
missing() { # missing <rule> [<fix command or # comment>]...
  echo "missing: $1"
  MISSING=1
  shift
  for fix in "$@"; do [ -z "$fix" ] || printf '%s\n' "$fix" >>"$FIXES"; done
}
unknown() { echo "unknown: $1"; UNKNOWN=1; }
# is <json> <jq test>: whether the test holds for the JSON.
is() { printf '%s' "$1" | jq -e "$2" >/dev/null 2>&1; }

# file_text <path> [<ref>]: the file's text on the ref, by default the default branch.
file_text() {
  local json
  json=$(get "repos/$REPO/contents/$1?ref=${2:-$BRANCH}") || return 1
  printf '%s' "$json" | jq -er '.content | gsub("\\s"; "") | @base64d'
}

# fetch_workflows: reads every workflow on the default branch into $WORK/wf/,
# listing their paths in $WORK/wf.list and those it couldn't read in
# $WORK/wf.bad. Returns 0 when it listed them, 2 when there are none, 1 when it
# couldn't list them.
fetch_workflows() {
  local list f text
  rm -rf "$WORK/wf"
  mkdir -p "$WORK/wf"
  : >"$WORK/wf.list"
  : >"$WORK/wf.bad"
  if ! list=$(get "repos/$REPO/contents/.github/workflows?ref=$BRANCH"); then
    not_found && return 2
    return 1
  fi
  printf '%s' "$list" | jq -r '.[] | select(.type == "file" and (.name | test("\\.ya?ml$"))) | .path' >"$WORK/wf.list"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if text=$(file_text "$f"); then
      printf '%s\n' "$text" | tr -d '\r' >"$WORK/wf/${f##*/}"
    else
      printf '%s\n' "$f" >>"$WORK/wf.bad"
    fi
  done <"$WORK/wf.list"
  return 0
}

# Prints "job<TAB>id" and "name<TAB>name" for each job in a workflow: what the
# repo host names its check. Block style only; a flow-style jobs map shows none.
JOBS_AWK=$(cat <<'AWK'
function indent(s) { match(s, /^[ ]*/); return RLENGTH }
function unq(s) {
  gsub(/^[ \t]+|[ \t]+$/, "", s)
  if (s ~ /^".*"$/ || s ~ /^'.*'$/) s = substr(s, 2, length(s) - 2)
  return s
}
{ line = $0; sub(/(^|[ \t])#.*$/, "", line) }
line ~ /^[ \t]*$/ { next }
indent(line) == 0 { injobs = (line ~ /^["']?jobs["']?[ \t]*:[ \t]*$/); jind = -1; next }
!injobs { next }
jind < 0 { jind = indent(line) }
indent(line) < jind { injobs = 0; next }
indent(line) == jind { k = line; sub(/:.*$/, "", k); print "job\t" unq(k); pind = -1; next }
pind < 0 { pind = indent(line) }
indent(line) == pind && line ~ /^[ \t]*["']?name["']?[ \t]*:/ { v = line; sub(/^[^:]*:/, "", v); print "name\t" unq(v) }
AWK
)
# unproduced_hint <context> <rulesets>: what to do about a required check
# nothing produces. <rulesets> lists the rulesets that require it, as
# space-separated "<source type>:<id>" pairs, such as "Repository:1
# Organization:77". --update-ruleset merges the whole template into the ruleset
# it names, so it's offered only for $HINT_OWN, the repository ruleset the
# template lives in. A check another repository ruleset requires is dropped in
# the repo's ruleset settings, and one an organization or enterprise ruleset
# requires in that owner's.
HINT_OWN=""
unproduced_hint() {
  local r id kind out=""
  if [ "$1" = review-gate ]; then
    echo "copy the review gate's workflows into the repo (github-setup.md, step 4)"
    return
  fi
  [ -n "$2" ] || { echo "if its workflow is gone, drop it with --update-ruleset ID --drop-check \"$1\""; return; }
  case " $2 " in
    *" Repository:$HINT_OWN "*) out="if its workflow is gone, drop it with --update-ruleset $HINT_OWN --drop-check \"$1\"" ;;
  esac
  for r in $2; do
    id=${r#*:}
    case "$r" in
      Repository:*)
        [ "$id" != "$HINT_OWN" ] || continue
        out="${out:+$out; }repository ruleset $id requires it${out:+ too}, and --update-ruleset would merge the whole template into it: if its workflow is gone, drop it there, in the repo's ruleset settings"
        ;;
      *)
        kind=$(printf '%s' "${r%%:*}" | tr '[:upper:]' '[:lower:]')
        out="${out:+$out; }$kind ruleset $id requires it${out:+ too}, which --update-ruleset can't change: if its workflow is gone, drop it there, in the $kind's ruleset settings"
        ;;
    esac
  done
  echo "$out"
}

# unproduced_warning <context> <source> <rulesets> <"waits" or "would wait">:
# the warning for a required check no workflow seems to produce. A check open to
# any source ("any") may be set by another app or service, such as CircleCI,
# Codecov or Vercel, so its warning doesn't claim that every pull request waits.
unproduced_warning() {
  if [ "$2" = any ]; then
    echo "warning: required check $1: no workflow on $BRANCH seems to produce it; unless another app or service sets it, every pull request $4 for it; $(unproduced_hint "$1" "$3")"
  else
    echo "warning: required check $1: no workflow on $BRANCH seems to produce it, so every pull request $4 for it; $(unproduced_hint "$1" "$3")"
  fi
}

# Whether a word appears in a file on its own, not as part of a longer name.
# shellcheck disable=SC2016 # awk's own variables
WORD_AWK='{ s = $0; while ((i = index(s, w)) > 0) { b = substr(s, i - 1, 1); a = substr(s, i + length(w), 1); if ((i == 1 || b !~ /[[:alnum:]_.-]/) && (a == "" || a !~ /[[:alnum:]_.-]/)) { found = 1; exit } s = substr(s, i + 1) } } END { exit !found }'

# A permissions entry that lets a workflow write statuses or check runs, in
# block style (statuses: write), flow style ({ statuses: write }) or with a
# quoted key or value ('write', "write"), or permissions: write-all. The key must
# open its line or sit in a flow mapping that opens the line or follows
# permissions:, so a key inside a string (run: echo "checks: write") or a name
# that holds write-all (rewrite-all-docs) doesn't count.
STATUS_Q="[\"']?"
STATUS_PERM="${STATUS_Q}permissions${STATUS_Q}[[:space:]]*:[[:space:]]*"
STATUS_WRITE_RE="^[[:space:]]*((${STATUS_PERM})?[{]([^}]*,)?[[:space:]]*)?${STATUS_Q}(statuses|checks)${STATUS_Q}[[:space:]]*:[[:space:]]*${STATUS_Q}write([^-[:alnum:]_]|\$)|^[[:space:]]*${STATUS_PERM}${STATUS_Q}write-all${STATUS_Q}[[:space:]]*\$"

# unproduced_checks <required checks JSON>: the contexts of required checks that
# no workflow in $WORK/wf/ seems to produce, one per line, each followed by a tab
# and "any" when any app may set it or "actions" when a ruleset pins it to
# GitHub Actions, then a tab and the rulesets that require it, for
# unproduced_hint. Each check object may carry the ruleset_id and
# ruleset_source_type of the rule it came from. A check counts as
# produced when a job's id or name gives it, whole or after cutting what a matrix
# job adds (" (...)") or a reusable workflow's job adds (" / ..."), since a job's
# own name may hold either, or when a workflow that can write statuses
# or check runs names it. Checks pinned to an app other than GitHub Actions are
# left out: something else sets them.
unproduced_checks() {
  local names c src base f
  names="$WORK/wf.names"
  : >"$names"
  for f in "$WORK"/wf/*; do
    [ -f "$f" ] && awk "$JOBS_AWK" "$f" >>"$names"
  done
  printf '%s' "$1" | jq -r --argjson app "$ACTIONS_APP" '
      [.[] | select(.integration_id == null or .integration_id == $app)]
      | reduce .[] as $c ([]; if any(.[]; .context == $c.context)
                              then map(if .context == $c.context then .items += [$c] else . end)
                              else . + [{context: $c.context, items: [$c]}] end)
      | .[]
      | "\(.context)\t\(if any(.items[]; .integration_id != null) then "actions" else "any" end)\t\([.items[] | select(.ruleset_id != null) | [.ruleset_source_type // "Repository", .ruleset_id]] | unique | map("\(.[0]):\(.[1])") | join(" "))"' \
    | while IFS="$TAB" read -r c src rs; do
      [ -n "$c" ] || continue
      base=$c
      case "$base" in *" ("*")") base=${base% (*} ;; esac
      base=${base%% / *}
      if awk -F '\t' -v c="$c" -v n="$base" '$2 == c || $2 == n { f = 1 } $1 == "name" && index($2, "${{") > 1 && index(c, substr($2, 1, index($2, "${{") - 1)) == 1 { f = 1 } END { exit !f }' "$names"; then
        continue
      fi
      for f in "$WORK"/wf/*; do
        [ -f "$f" ] || continue
        sed 's/#.*//' "$f" | grep -Eq "$STATUS_WRITE_RE" || continue
        if sed 's/#.*//' "$f" | awk -v w="$c" "$WORD_AWK"; then continue 2; fi
      done
      printf '%s\t%s\t%s\n' "$c" "$src" "$rs"
    done
}

if [ -n "$UPDATE" ]; then
  CUR=$(get "repos/$REPO/rulesets/$UPDATE") || { echo "check-github-repo: can't read ruleset $UPDATE of $REPO" >&2; exit 3; }
  DROP_JSON=$(printf '%s\n' "$DROPS" | jq -R 'select(length > 0)' | jq -s .)
  # Template rules replace the ruleset's rules of the same type, except that a
  # pull request setting stricter than the template's stays: a higher approval
  # count, an on switch the template has off, fewer merge methods. The pull
  # request rule keeps any setting the template doesn't name, and the required
  # checks keep every check the ruleset already requires but those dropped.
  # Each value that changes or stays stricter gets a note on stderr.
  RESULT=$(template | jq --argjson cur "$CUR" --argjson drop "$DROP_JSON" '
    def show: if . == null then "unset" else tojson end;
    def actor: (if .actor_type == "RepositoryRole" and .actor_id == 5 then "the repository admin role"
                else "\(.actor_type) \(.actor_id)" end)
               + (if .bypass_mode == "pull_request" then ", for pull requests only" else ", \(.bypass_mode)" end);
    def actors: if . == null then "unreadable" elif length == 0 then "none" else map(actor) | join("; ") end;
    def byactor: sort_by(.actor_type, .actor_id, .bypass_mode);
    . as $t
    | ($cur.rules // []) as $old
    | ($old | map(.type)) as $oldtypes
    | ($t.rules | map(.type)) as $types
    | ($old | map(select(.type == "pull_request")) | .[0].parameters // {}) as $oldpr
    | ($old | map(select(.type == "required_status_checks")) | .[0].parameters // {}) as $oldsc
    | ($t.rules | map(select(.type == "pull_request")) | .[0].parameters) as $tpr
    | ($t.rules | map(select(.type == "required_status_checks")) | .[0].parameters) as $tsc
    | ($oldtypes | any(.[]; . == "pull_request")) as $hadpr
    | ($oldtypes | any(.[]; . == "required_status_checks")) as $hadsc
    | (reduce ($tpr | keys_unsorted[]) as $k ({params: $oldpr, notes: []};
        $tpr[$k] as $tv | $oldpr[$k] as $ov
        | if $hadpr and $k == "required_approving_review_count" and ($ov | type) == "number" and $ov > $tv then
            .notes += ["keep: pull_request.\($k) stays \($ov), stricter than the template'"'"'s \($tv)"]
          elif $hadpr and $tv == false and $ov == true then
            .notes += ["keep: pull_request.\($k) stays true, stricter than the template'"'"'s false"]
          elif $hadpr and $k == "allowed_merge_methods" and ($ov | type) == "array" and ($ov | length) > 0
               and ($ov - $tv | length) == 0 and ($ov | length) < ($tv | length) then
            .notes += ["keep: pull_request.\($k) stays \($ov | tojson), narrower than the template'"'"'s \($tv | tojson)"]
          else
            .params[$k] = $tv
            | if $hadpr and $ov != $tv then .notes += ["change: pull_request.\($k): \($ov | show) -> \($tv | tojson)"] else . end
          end)) as $pr
    | (reduce ($tsc | keys_unsorted[] | select(. != "required_status_checks")) as $k ({params: $oldsc, notes: []};
        $tsc[$k] as $tv | $oldsc[$k] as $ov
        | .params[$k] = $tv
        | if $hadsc and $ov != $tv then
            .notes += ["change: required_status_checks.\($k): \($ov | show) -> \($tv | tojson)"
              + (if $k == "strict_required_status_checks_policy" and $tv == false
                 then " (intended: github.md says not to require branches to be up to date before merging, so pull requests merge on green)"
                 else "" end)]
          else . end)) as $sc
    | (($oldsc.required_status_checks // []) | map(.context)) as $oldctx
    | (($oldsc.required_status_checks // []) | map(select(.context as $c | $drop | any(.[]; . == $c) | not))
        + $tsc.required_status_checks
        | reduce .[] as $c ([]; if any(.[]; .context == $c.context) then . else . + [$c] end)) as $checks
    | ($cur.bypass_actors) as $ob
    | {
        ruleset: {
          name: $cur.name,
          target: $cur.target,
          enforcement: $cur.enforcement,
          conditions: $cur.conditions,
          bypass_actors: $t.bypass_actors,
          rules: (
            ($old | map(select(.type as $x | $types | index($x) | not)))
            + ($t.rules | map(
                if .type == "pull_request" then .parameters = $pr.params
                elif .type == "required_status_checks" then
                  .parameters = ($sc.params + {required_status_checks: $checks})
                else . end))
          )
        },
        notes: (
          [$types[] | select(. as $x | $oldtypes | any(.[]; . == $x) | not) | "add: rule \(.)"]
          + $pr.notes + $sc.notes
          + [$checks[] | select(.context as $c | $oldctx | any(.[]; . == $c) | not) | "add: required check \(.context)"]
          + [$drop[] | if (. as $d | $oldctx | any(.[]; . == $d))
                       then "drop: required check \(.)"
                       else "warning: --drop-check \(.): the ruleset doesn'"'"'t require it, so nothing is dropped" end]
          + (if $ob != null and ($ob | byactor) == ($t.bypass_actors | byactor) then []
             elif $ob != null and ($ob | length) == 0 then
               ["change: bypass_actors: none -> \($t.bypass_actors | actors) (adds bypass actors where there were none: admins can then merge a pull request that fails a rule, and still can'"'"'t push straight to the branch)"]
             else ["change: bypass_actors: \($ob | actors) -> \($t.bypass_actors | actors)"] end)
        )
      }') || exit 3
  printf '%s\n' "$RESULT" | jq '.ruleset'
  printf '%s\n' "$RESULT" | jq -r '.notes[]' >&2
  # Warn about required checks no workflow on the default branch produces.
  if REPO_JSON=$(get "repos/$REPO") && BRANCH=$(printf '%s' "$REPO_JSON" | jq -er .default_branch); then
    fetch_workflows
    wf_state=$?
  else
    wf_state=1
  fi
  if [ "$wf_state" = 1 ] || [ -s "$WORK/wf.bad" ]; then
    echo "warning: couldn't read every workflow on the default branch, so required checks weren't compared with them" >&2
  else
    HINT_OWN=$UPDATE
    unproduced_checks "$(printf '%s\n' "$RESULT" | jq -c --arg id "$UPDATE" '[.ruleset.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | . + {ruleset_id: ($id | tonumber? // $id), ruleset_source_type: "Repository"}]')" \
      | while IFS="$TAB" read -r c src rs; do
        unproduced_warning "$c" "$src" "$rs" "would wait" >&2
      done
  fi
  exit 0
fi

if ! REPO_JSON=$(get "repos/$REPO"); then
  echo "check-github-repo: can't read $REPO" >&2
  exit 3
fi
BRANCH=$(printf '%s' "$REPO_JSON" | jq -r .default_branch)
ADMIN=0
is "$REPO_JSON" '.permissions.admin == true' && ADMIN=1
PRIVATE=0
is "$REPO_JSON" '.private == true' && PRIVATE=1
PERSONAL=0
is "$REPO_JSON" '.owner.type == "User"' && PERSONAL=1
ADMIN_ONLY="only an admin can read it"

# Repository settings.
if is "$REPO_JSON" '.delete_branch_on_merge == true'; then
  ok "merged branches are deleted"
else
  missing "merged branches are deleted" "gh api -X PATCH repos/$REPO -F delete_branch_on_merge=true"
fi
if is "$REPO_JSON" '.allow_auto_merge == true'; then
  ok "auto-merge is allowed"
else
  missing "auto-merge is allowed" "gh api -X PATCH repos/$REPO -F allow_auto_merge=true"
fi

for feature in secret_scanning secret_scanning_push_protection; do
  rule="$(printf '%s' "$feature" | tr _ ' ') is on"
  if is "$REPO_JSON" ".security_and_analysis.$feature.status == \"enabled\""; then
    ok "$rule"
  elif [ "$ADMIN" = 0 ] && ! is "$REPO_JSON" '.security_and_analysis != null'; then
    unknown "$rule ($ADMIN_ONLY)"
  elif [ "$PRIVATE" = 1 ]; then
    echo "note: ${rule% is on} is off (on a private repo it is part of GitHub Secret Protection, a paid product)"
  else
    missing "$rule" "gh api -X PATCH repos/$REPO -f 'security_and_analysis[$feature][status]=enabled'"
  fi
done

if [ "$ADMIN" = 0 ]; then
  unknown "Dependabot alerts are on ($ADMIN_ONLY)"
elif get "repos/$REPO/vulnerability-alerts" >/dev/null; then
  ok "Dependabot alerts are on"
elif not_found; then
  missing "Dependabot alerts are on" "gh api -X PUT repos/$REPO/vulnerability-alerts"
else
  unknown "Dependabot alerts are on (couldn't read it)"
fi

if [ "$ADMIN" = 0 ]; then
  unknown "Dependabot security updates are on ($ADMIN_ONLY)"
elif ! FIX_JSON=$(get "repos/$REPO/automated-security-fixes"); then
  if not_found; then
    missing "Dependabot security updates are on" "gh api -X PUT repos/$REPO/automated-security-fixes"
  else
    unknown "Dependabot security updates are on (couldn't read it)"
  fi
elif is "$FIX_JSON" '.enabled == true and .paused != true'; then
  ok "Dependabot security updates are on"
else
  missing "Dependabot security updates are on" "gh api -X PUT repos/$REPO/automated-security-fixes"
fi

if [ "$PRIVATE" = 0 ]; then
  if ! PVR=$(get "repos/$REPO/private-vulnerability-reporting"); then
    unknown "private vulnerability reporting is on (couldn't read it)"
  elif is "$PVR" '.enabled == true'; then
    ok "private vulnerability reporting is on"
  else
    missing "private vulnerability reporting is on" "gh api -X PUT repos/$REPO/private-vulnerability-reporting"
  fi
fi

# A repo that publishes releases keeps them immutable.
if RELEASES=$(get "repos/$REPO/releases?per_page=1") && is "$RELEASES" 'length > 0'; then
  if [ "$ADMIN" = 0 ]; then
    unknown "releases are immutable ($ADMIN_ONLY)"
  elif ! IMM=$(get "repos/$REPO/immutable-releases"); then
    if not_found; then
      missing "releases are immutable" "gh api -X PUT repos/$REPO/immutable-releases"
    else
      unknown "releases are immutable (couldn't read it)"
    fi
  elif is "$IMM" '.enabled == true'; then
    ok "releases are immutable"
  else
    missing "releases are immutable" "gh api -X PUT repos/$REPO/immutable-releases"
  fi
fi

# GitHub Actions settings.
if ! WF=$(get "repos/$REPO/actions/permissions/workflow"); then
  unknown "workflows get a read-only token by default ($ADMIN_ONLY)"
  unknown "GitHub Actions can't approve pull requests ($ADMIN_ONLY)"
else
  fix="gh api -X PUT repos/$REPO/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false"
  if is "$WF" '.default_workflow_permissions == "read"'; then
    ok "workflows get a read-only token by default"
  else
    missing "workflows get a read-only token by default" "$fix"
    fix=""
  fi
  if is "$WF" '.can_approve_pull_request_reviews == false'; then
    ok "GitHub Actions can't approve pull requests"
  elif [ -n "$fix" ]; then
    missing "GitHub Actions can't approve pull requests" "$fix"
  else
    missing "GitHub Actions can't approve pull requests"
  fi
fi

if ! AP=$(get "repos/$REPO/actions/permissions"); then
  unknown "actions must be pinned to a commit SHA ($ADMIN_ONLY)"
elif is "$AP" '.sha_pinning_required == true'; then
  ok "actions must be pinned to a commit SHA"
elif is "$AP" '.enabled == false'; then
  ok "actions must be pinned to a commit SHA (GitHub Actions is off)"
elif ! allowed=$(printf '%s' "$AP" | jq -er '.allowed_actions'); then
  unknown "actions must be pinned to a commit SHA (couldn't read which actions are allowed)"
else
  missing "actions must be pinned to a commit SHA" \
    "# Run checks/check-actions-pinned.sh first: unpinned workflows fail once this is on." \
    "gh api -X PUT repos/$REPO/actions/permissions -F enabled=true -f allowed_actions=$allowed -F sha_pinning_required=true"
fi

if [ "$PRIVATE" = 0 ]; then
  if ! FORK=$(get "repos/$REPO/actions/permissions/fork-pr-contributor-approval"); then
    unknown "workflows from every outside contributor's fork wait for approval ($ADMIN_ONLY)"
  elif is "$FORK" '.approval_policy == "all_external_contributors"'; then
    ok "workflows from every outside contributor's fork wait for approval"
  else
    missing "workflows from every outside contributor's fork wait for approval" \
      "gh api -X PUT repos/$REPO/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors"
  fi
else
  if ! FORK=$(get "repos/$REPO/actions/permissions/fork-pr-workflows-private-repos"); then
    unknown "fork pull requests get no write token and no secrets ($ADMIN_ONLY)"
  elif is "$FORK" '.run_workflows_from_fork_pull_requests == false or (.send_write_tokens_to_workflows != true and .send_secrets_and_variables != true and .require_approval_for_fork_pr_workflows == true)'; then
    ok "fork pull requests get no write token and no secrets"
  else
    missing "fork pull requests get no write token and no secrets" \
      "gh api -X PUT repos/$REPO/actions/permissions/fork-pr-workflows-private-repos -F run_workflows_from_fork_pull_requests=false"
  fi
fi

# Who can write. The review gate trusts admins' pushes, and a workflow on any
# branch someone can push to could set its status.
if ! COLLAB=$(get_all "repos/$REPO/collaborators?affiliation=all"); then
  unknown "only admins can push (couldn't list collaborators)"
else
  writers=$(printf '%s' "$COLLAB" | jq -r '.[] | select(.permissions.push == true and .permissions.admin != true) | .login')
  teams=""
  if is "$REPO_JSON" '.owner.type == "Organization"'; then
    if TEAMS=$(get_all "repos/$REPO/teams?"); then
      teams=$(printf '%s' "$TEAMS" | jq -r '.[] | select(.permission == "push" or .permission == "maintain") | .slug')
    else
      unknown "no team below admin can push (couldn't list teams)"
    fi
  fi
  if [ -z "$writers$teams" ]; then
    ok "only admins can push"
  else
    list=$(printf '%s\n%s\n' "$writers" "$teams" | grep -v '^$' | tr '\n' ' ')
    missing "only admins can push (also: ${list% })" \
      "# By hand: lower each of these to triage in Settings > Collaborators and teams: ${list% }"
  fi
fi

# The default branch's rules, from every ruleset that applies to it.
REQUIRED=""
if ! RULES=$(get "repos/$REPO/rules/branches/$BRANCH"); then
  RULES="" # gh prints the error's body
  unknown "rules on $BRANCH (couldn't read them)"
else
  # Each required check carries the ruleset it comes from, so a warning about it
  # names the ruleset to change.
  REQUIRED=$(printf '%s' "$RULES" | jq -c '[.[] | select(.type == "required_status_checks") | . as $r | .parameters.required_status_checks[] | . + {ruleset_id: $r.ruleset_id, ruleset_source_type: $r.ruleset_source_type}]')
  # Change the repo's own ruleset on the branch if it has one, so two don't overlap; otherwise create one.
  check_args=$(printf '%s\n' "$CHECKS" | grep -v '^$' | sed 's/.*/ --check "&"/' | tr -d '\n')
  own=$(printf '%s' "$RULES" | jq -r '[.[] | select(.ruleset_source_type == "Repository") | .ruleset_id | select(. != null)] | unique | .[0] // empty')
  HINT_OWN=$own
  if [ -n "$own" ]; then
    rules_note="# Merge the template's rules into ruleset $own, keeping its branches, other rules, required checks and any stricter pull request setting; it also limits its bypass list to admins through a pull request. Check the printed JSON and the changes it lists on stderr first:"
    rules_fix="checks/check-github-repo.sh --repo $REPO --update-ruleset $own$check_args | gh api -X PUT repos/$REPO/rulesets/$own --input -"
  else
    rules_note="# Create the ruleset, with a --check for each CI job $BRANCH must pass:"
    rules_fix="checks/check-github-repo.sh --print-ruleset$check_args | gh api -X POST repos/$REPO/rulesets --input -"
  fi
  rule_check() { # rule_check <description> <jq test on the rules list>
    if is "$RULES" "$2"; then
      ok "$1"
    else
      missing "$1" "${rules_fix:+$rules_note}" "$rules_fix"
      rules_fix=""
    fi
  }
  pr='.[] | select(.type == "pull_request") | .parameters'
  rule_check "changes to $BRANCH need a pull request with one approval" "any($pr; .required_approving_review_count >= 1)"
  rule_check "a push dismisses earlier approvals" "any($pr; .dismiss_stale_reviews_on_push == true)"
  rule_check "the most recent push needs someone else's approval" "any($pr; .require_last_push_approval == true)"
  rule_check "review threads must be resolved before a merge" "any($pr; .required_review_thread_resolution == true)"
  rule_check "force-pushes to $BRANCH are blocked" 'any(.[]; .type == "non_fast_forward")'
  rule_check "$BRANCH can't be deleted" 'any(.[]; .type == "deletion")'
  checks='[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]]'
  rule_check "review-gate is required, from GitHub Actions" "any(${checks}[]; .context == \"review-gate\" and .integration_id == $ACTIONS_APP)"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    rule_check "required check: $c" "any(${checks}[]; .context == $(printf '%s' "$c" | jq -R .))"
  done <<CHECKS_EOF
$CHECKS
CHECKS_EOF

  # Who can bypass them. Only admins, and only through a pull request.
  for id in $(printf '%s' "$RULES" | jq -r '[.[].ruleset_id | select(. != null)] | unique | .[]'); do
    if ! RS=$(get "repos/$REPO/rulesets/$id") || ! is "$RS" '.bypass_actors != null'; then
      unknown "ruleset $id lets only admins bypass it, through a pull request ($ADMIN_ONLY)"
    elif is "$RS" 'all(.bypass_actors[]; (.actor_type == "RepositoryRole" and .actor_id == 5) or .actor_type == "OrganizationAdmin") and all(.bypass_actors[]; .bypass_mode == "pull_request")'; then
      ok "ruleset $id lets only admins bypass it, through a pull request"
    else
      missing "ruleset $id lets only admins bypass it, through a pull request" \
        "# By hand: set ruleset $id's bypass list to the repository admin role, \"For pull requests only\"."
    fi
  done
fi
if get "repos/$REPO/branches/$BRANCH/protection" >/dev/null; then
  missing "$BRANCH uses a ruleset, not classic branch protection" \
    "# Remove classic protection, once a ruleset on $BRANCH requires a pull request and the checks:" \
    "gh api -X DELETE repos/$REPO/branches/$BRANCH/protection"
fi

# A tag ruleset on every tag. GitHub refuses the GitHub Actions app as a bypass
# actor on a repo a person owns, and without that bypass a rule against creating
# tags would stop the release job. So there the rule covers moving and deleting.
TAG_RULE="tags can't be created, moved or deleted except by admins and GitHub Actions"
TAG_TYPES='["creation", "update", "deletion"]'
TAG_FILE=ruleset-tags.json
if [ "$PERSONAL" = 1 ]; then
  TAG_RULE="tags can't be moved or deleted except by admins"
  TAG_TYPES='["update", "deletion"]'
  TAG_FILE=ruleset-tags-personal.json
fi
if ! SETS=$(get_all "repos/$REPO/rulesets?targets=tag"); then
  unknown "$TAG_RULE (couldn't list rulesets)"
else
  found=0
  tag_unknown=0
  no_release=""
  for id in $(printf '%s' "$SETS" | jq -r '.[] | select(.target == "tag" and .enforcement == "active") | .id'); do
    RS=$(get "repos/$REPO/rulesets/$id") || { tag_unknown=1; continue; }
    is "$RS" "(.conditions.ref_name.include | index(\"~ALL\")) and ([.rules[].type] | contains($TAG_TYPES))" || continue
    if ! is "$RS" '.bypass_actors != null'; then
      tag_unknown=1
    elif is "$RS" "all(.bypass_actors[]; (.actor_type == \"RepositoryRole\" and .actor_id == 5) or .actor_type == \"OrganizationAdmin\" or (.actor_type == \"Integration\" and .actor_id == $ACTIONS_APP))"; then
      found=1
      # No bypass GitHub accepts here lets the release job past this rule.
      if [ "$PERSONAL" = 1 ] && is "$RS" 'any(.rules[]; .type == "creation") and all(.bypass_actors[]; .actor_type != "Integration")'; then no_release=$id; fi
    fi
  done
  if [ -n "$no_release" ]; then
    missing "the release job can create a tag (tag ruleset $no_release blocks it)" \
      "# By hand: turn off \"Restrict creations\" in ruleset $no_release. On a repo a person owns, GitHub refuses the bypass the release job would need."
  elif [ "$found" = 1 ]; then
    ok "$TAG_RULE"
  elif [ "$tag_unknown" = 1 ]; then
    unknown "$TAG_RULE (couldn't read a tag ruleset's bypass list; $ADMIN_ONLY)"
  else
    missing "$TAG_RULE" "gh api -X POST repos/$REPO/rulesets --input templates/github/$TAG_FILE"
  fi
fi

# The approver app, when asked: its client ID is a variable and its key a secret
# of the approver-app environment. The loop below checks that the environment is
# limited to the default branch.
if [ "$APPROVER" = 1 ]; then
  APP_RULE="the approver app can approve admins' pull requests"
  if ! VARS=$(get_all "repos/$REPO/actions/variables?" .variables) && ! not_found; then
    unknown "$APP_RULE ($ADMIN_ONLY)"
  elif ! KEYS=$(get_all "repos/$REPO/environments/approver-app/secrets?" .secrets) && ! not_found; then
    unknown "$APP_RULE ($ADMIN_ONLY)"
  else
    lacking=""
    is "$VARS" 'any(.[]; .name == "APPROVER_APP_CLIENT_ID" and .value != "")' || lacking="the variable APPROVER_APP_CLIENT_ID"
    is "$KEYS" 'any(.[]; .name == "APPROVER_APP_PRIVATE_KEY")' \
      || lacking="$lacking${lacking:+, }the secret APPROVER_APP_PRIVATE_KEY in the environment approver-app"
    if [ -z "$lacking" ]; then
      ok "$APP_RULE"
    else
      missing "$APP_RULE (not set: $lacking)" "# By hand: set up the approver app: skills/engineering/github-setup.md, step 3."
    fi
    # The app merges Dependabot's updates the way MERGE_METHOD says, which the
    # repo's settings and its ruleset have to allow. Only an admin sees the settings.
    METHOD_RULE="the approver app's merge method is one the repo allows"
    method=$(printf '%s' "$VARS" | jq -r '[.[]? | select(.name == "MERGE_METHOD") | .value | ascii_downcase] | first // ""')
    method=${method:-merge}
    allowed=$(jq -cn --argjson r "$REPO_JSON" --argjson b "${RULES:-null}" '
      [["merge", $r.allow_merge_commit and ($b // [] | any(.[]; .type == "required_linear_history") | not)],
        ["squash", $r.allow_squash_merge], ["rebase", $r.allow_rebase_merge]]
      | if $b == null or $r.allow_merge_commit == null then null
        else map(select(.[1]) | .[0]) - (["merge", "squash", "rebase"] as $all
          | [$b[] | select(.type == "pull_request") | .parameters.allowed_merge_methods // empty | $all - .] | add // []) end')
    if [ "$allowed" = null ]; then
      unknown "$METHOD_RULE (couldn't read the settings or the rules; $ADMIN_ONLY)"
    elif is "$allowed" "index(\"$method\")"; then
      ok "$METHOD_RULE ($method)"
    elif is "$allowed" 'length > 0'; then
      first=$(printf '%s' "$allowed" | jq -r '.[0] | ascii_upcase')
      if is "$VARS" 'any(.[]; .name == "MERGE_METHOD")'; then
        fix="gh api -X PATCH repos/$REPO/actions/variables/MERGE_METHOD -f value=$first"
      else
        fix="gh api -X POST repos/$REPO/actions/variables -f name=MERGE_METHOD -f value=$first"
      fi
      missing "$METHOD_RULE (it is $method)" "$fix"
    else
      missing "$METHOD_RULE (none is)" "# By hand: allow the same merge method in the repo's settings and in its ruleset."
    fi
  fi
fi

# Environments that hold a secret: each limited to the default branch.
if ! ENVS=$(get_all "repos/$REPO/environments?" .environments); then
  unknown "environments with secrets are limited to $BRANCH (couldn't list them)"
else
  for env in $(printf '%s' "$ENVS" | jq -r '.[].name | @uri'); do
    name=$(printf '%s' "$ENVS" | jq -r --arg e "$env" '.[] | select((.name | @uri) == $e) | .name')
    if ! SECRETS=$(get "repos/$REPO/environments/$env/secrets?per_page=1"); then
      unknown "environment $name is limited to $BRANCH, if it holds a secret (couldn't list its secrets; $ADMIN_ONLY)"
      continue
    fi
    is "$SECRETS" '.total_count > 0' || continue
    policy=$(printf '%s' "$ENVS" | jq -c --arg e "$env" '.[] | select((.name | @uri) == $e) | .deployment_branch_policy')
    protections=$(printf '%s' "$ENVS" | jq -c --arg e "$env" '.[] | select((.name | @uri) == $e) | .protection_rules')
    fix1="gh api -X PUT repos/$REPO/environments/$env -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'"
    fix2="gh api -X POST repos/$REPO/environments/$env/deployment-branch-policies -f name=$BRANCH -f type=branch"
    if is "$policy" '.custom_branch_policies == true'; then
      if ! POL=$(get_all "repos/$REPO/environments/$env/deployment-branch-policies?" .branch_policies); then
        unknown "environment $name is limited to $BRANCH (couldn't read its branches)"
      elif printf '%s' "$POL" | jq -e --arg b "$BRANCH" 'length > 0 and all(.[]; .name == $b and (.type // "branch") == "branch")' >/dev/null; then
        ok "environment $name is limited to $BRANCH"
      else
        fix0=""
        printf '%s' "$POL" | jq -e --arg b "$BRANCH" 'all(.[]; .name == $b and (.type // "branch") == "branch")' >/dev/null \
          || fix0="# By hand: remove every branch and tag rule but $BRANCH from environment $name."
        if printf '%s' "$POL" | jq -e --arg b "$BRANCH" 'any(.[]; .name == $b and (.type // "branch") == "branch")' >/dev/null; then fix2=""; fi
        missing "environment $name is limited to $BRANCH" "$fix0" "$fix2"
      fi
    else
      # "Protected branches" lets every protected branch in, and every branch when none is protected.
      # The PUT may reset what it leaves out, so it is a fix only for an
      # environment that has no reviewers and no wait timer to lose.
      if is "$protections" 'type == "array" and all(.[]; .type == "branch_policy")'; then
        missing "environment $name is limited to $BRANCH" "$fix1" "$fix2"
      else
        missing "environment $name is limited to $BRANCH" \
          "# By hand: in Settings > Environments, limit environment $name to the selected branch $BRANCH. The command for it could drop the environment's reviewers and wait timer."
      fi
    fi
  done
fi

# Files on the default branch: Dependabot's config, the labeler's config and the workflows.
# Prints the entries of a dependabot.yml that propose a release before it has
# been out seven days, as "<ecosystem> (<why>); ...", or nothing. An entry needs
# cooldown.default-days of 7 or more (unset, Dependabot waits three days), no
# semver-*-days below 7, and no include or exclude list under cooldown: include
# limits the wait to the dependencies it lists (unless it lists "*"), exclude
# lets those skip it. An entry is one item of the top-level updates list, in
# any key order. Reads block and flow style; anchors and aliases aren't followed.
COOLDOWN_AWK=$(cat <<'AWK'
function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
function value(s,  t) { t = s; sub(/^[^:]*:[ \t]*["']?/, "", t); sub(/[^0-9].*$/, "", t); return t }
function add(list, item) { return list (list == "" ? "" : ", ") item }
function star(s) { return s ~ /(^|[ \t:\[,-])["']?\*["']?[ \t]*(\]|,|$)/ }
function flush(  why) {
  if (!started) return
  why = ""
  if (dd == "") why = "no cooldown.default-days"
  else if (dd + 0 < 7) why = "default-days " dd
  if (low != "") why = add(why, low)
  if (inc && !incstar) why = add(why, "an include list")
  if (exc) why = add(why, "an exclude list")
  if (why != "") out = out (out == "" ? "" : "; ") (eco == "" ? "entry " n : eco) " (" why ")"
  started = 0
}
{ line = $0; sub(/(^|[ \t])#.*$/, "", line) }
line ~ /^[ \t]*$/ { next }
indent(line) == 0 && line !~ /^-/ { flush(); inup = (line ~ /^updates:/); iind = -1; next }
!inup { next }
line ~ /^[ \t]*-/ && (iind < 0 || indent(line) == iind) {
  if (iind < 0) iind = indent(line)
  flush()
  started = 1; n++; eco = ""; dd = ""; low = ""; inc = 0; incstar = 0; exc = 0; incool = 0; inlist = ""
  sub(/-/, " ", line)
}
line ~ /^[ \t]*package-ecosystem:/ { eco = line; sub(/^[^:]*:[ \t]*/, "", eco); gsub(/["' \t]/, "", eco) }
incool && indent(line) <= cind { incool = 0 }
inlist != "" && (indent(line) < lind || (indent(line) == lind && line !~ /^[ \t]*-/)) { inlist = "" }
inlist == "include" && line ~ /^[ \t]*-/ && star(line) { incstar = 1 }
line ~ /(^|[ \t{,])cooldown:/ { incool = 1; cind = indent(line) }
incool {
  m = split(line, parts, /[{},]/)
  for (i = 1; i <= m; i++) {
    q = parts[i]
    if (q ~ /(^|[ \t])default-days:/) { sub(/^.*default-days/, "default-days", q); dd = value(q) }
    else if (q ~ /semver-(major|minor|patch)-days:/) {
      sub(/^.*semver-/, "semver-", q); v = value(q); k = q; sub(/:.*$/, "", k)
      if (v == "" || v + 0 < 7) low = add(low, k " " v)
    }
    else if (q ~ /(^|[ \t])include:/) {
      inc = 1; inlist = "include"; lind = indent(line)
      sub(/^.*include:/, "", q); if (star(q)) incstar = 1
    }
    else if (q ~ /(^|[ \t])exclude:/) {
      sub(/^.*exclude:/, "", q)
      if (q !~ /^[ \t]*\[[ \t]*\]?[ \t]*$/) exc = 1
    }
  }
}
END { flush(); print out }
AWK
)
if DEP=$(file_text .github/dependabot.yml) || DEP=$(file_text .github/dependabot.yaml); then
  if printf '%s\n' "$DEP" | grep -Eq '^[[:space:]]*-?[[:space:]]*package-ecosystem:[[:space:]]*["'\'']?github-actions'; then
    ok "Dependabot updates GitHub Actions"
  else
    missing "Dependabot updates GitHub Actions" "# By hand: add the github-actions entry from templates/github/dependabot.yml to .github/dependabot.yml."
  fi
  short=$(printf '%s\n' "$DEP" | tr -d '\r' | awk "$COOLDOWN_AWK")
  if [ -z "$short" ]; then
    ok "every Dependabot entry waits seven days before proposing a release"
  else
    missing "every Dependabot entry waits seven days before proposing a release (not: $short)" "# By hand: give every entry in .github/dependabot.yml 'cooldown: default-days: 7', as templates/github/dependabot.yml does, with no semver-*-days below 7 and no include or exclude list under cooldown."
  fi
elif not_found; then
  missing "Dependabot updates GitHub Actions" "# By hand: copy templates/github/dependabot.yml to .github/dependabot.yml and add the repo's package managers."
else
  unknown "Dependabot updates GitHub Actions (couldn't read .github/dependabot.yml)"
fi

# labels_exist <file> <color> <names, one per line>: whether the repo has every
# label the file names. GitHub matches label names without regard to case. The
# plan creates each label once, whichever files name it: a second try would fail
# and stop apply-github-settings.sh.
HAVE=""
PLANNED=""
labels_exist() {
  local rule="every label in $1 exists" label lacking="" fixes low
  fixes=()
  if [ -z "$3" ]; then ok "$rule (it names none)"; return; fi
  if [ -z "$HAVE" ] && ! HAVE=$(get_all "repos/$REPO/labels?"); then
    HAVE=""
    unknown "$rule (couldn't list the repo's labels)"
    return
  fi
  while IFS= read -r label; do
    [ -n "$label" ] || continue
    if ! printf '%s' "$HAVE" | jq -e --arg l "$label" 'any(.[]; (.name | ascii_downcase) == ($l | ascii_downcase))' >/dev/null; then
      lacking="$lacking${lacking:+, }$label"
      low=$(printf '%s' "$label" | tr '[:upper:]' '[:lower:]')
      printf '%s\n' "$PLANNED" | grep -Fxqe "$low" && continue
      PLANNED="$PLANNED$low
"
      fixes+=("gh api -X POST repos/$REPO/labels -f $(printf '%q' "name=$label") -f color=$2")
    fi
  done <<<"$3"
  if [ -z "$lacking" ]; then ok "$rule"; else missing "$rule (not: $lacking)" ${fixes[@]+"${fixes[@]}"}; fi
}

# Area labels: every label .github/labeler.yml names must exist, since the
# labeler's token can't create one, and one missing label leaves the pull
# request with none. Only .github/labeler.yml: the labeler reads no other name.
# A repo with no labeler config isn't checked: it may have one platform and one
# service.
if LAB=$(file_text .github/labeler.yml); then
  LAB=$(printf '%s\n' "$LAB" | tr -d '\r')
  # Top-level keys are the label names: "name:" alone on its line, maybe quoted.
  key='^([^[:space:]#-][^#]*[^[:space:]#]|[^[:space:]#-]):[[:space:]]*(#.*)?$'
  want=$(printf '%s\n' "$LAB" | sed -nE "s/$key/\\1/p" \
    | sed -E "s/^\"(.*)\"\$/\\1/; s/^'(.*)'\$/\\1/")
  # Any other top-level line, such as a flow mapping or a key with an anchor,
  # would hide labels from that reading.
  odd=$(printf '%s\n' "$LAB" | grep -E '^[^[:space:]#-]' | grep -Ev "$key" | grep -Ev '^\.\.\.[[:space:]]*$' || true)
  if [ -n "$odd" ]; then
    unknown "every label in .github/labeler.yml exists (couldn't read its label names: $(printf '%s' "$odd" | head -1))"
  else
    labels_exist .github/labeler.yml 1D76DB "$want"
  fi
elif ! not_found; then
  unknown "every label in .github/labeler.yml exists (couldn't read it)"
fi

# Release notes labels: a pull request can't be given a label the repo lacks, so
# its breaking change would sit under "Other Changes". GitHub reads release.yml,
# or release.yaml. This reads block lists of plain or simply quoted names, and
# prints ODD for any other way to write a labels key or its list.
# shellcheck disable=SC2016 # awk's, not the shell's
RELEASE_LABELS_AWK='
function indent(s) { match(s, /^ */); return RLENGTH }
function odd(s) { print "ODD\t" s; on = 0 }
{ raw = $0; line = $0; sub(/(^|[ \t])#.*$/, "", line); sub(/[ \t]+$/, "", line) }
line == "" { next }
on {
  i = indent(line)
  if (line ~ /^ *-( |$)/ && i >= key && (item < 0 || i == item)) {
    item = i
    name = raw; sub(/^ *- */, "", name)
    if (name ~ /^"[^"\\]+"[ \t]*([ \t]#.*)?$/) { sub(/^"/, "", name); sub(/".*$/, "", name) }
    else if (name ~ /^\047[^\047]+\047[ \t]*([ \t]#.*)?$/) { sub(/^\047/, "", name); sub(/\047.*$/, "", name) }
    else {
      name = line; sub(/^ *- */, "", name)
      if (name == "" || name ~ /^[]["\047&*!|>%@`{},?]/ || name ~ /:([ \t]|$)/) { odd(raw); next }
    }
    if (name != "*") print "L\t" name
    next
  }
  if (i > key || (i == key && line ~ /^ *-/)) { odd(raw); next }
  on = 0
}
line ~ /^ *(- +)?["\047]?labels["\047]?[ \t]*:$/ { key = match(line, /["\047]?labels/) - 1; item = -1; on = 1; next }
line ~ /^ *(- +)?["\047]?labels["\047]?[ \t]*:[ \t]*\[[ \t]*\]$/ { next }
raw ~ /(^|[[ \t,:-])[{]/ { odd(raw); next }
raw ~ /^[ \t]*#/ { next }
raw ~ /(^|[ \t{,"\047-])labels["\047]?[ \t]*:/ || raw ~ /(^|[{,?])[ \t]*["\047]?labels["\047]?[ \t]*$/ || raw ~ /^ *(- +)?\?([ \t]|$)/ || raw ~ /\\[xuU]/ { odd(raw) }
'
for REL_FILE in .github/release.yml .github/release.yaml; do
  if REL=$(file_text "$REL_FILE"); then
    REL=$(printf '%s\n' "$REL" | tr -d '\r' | awk "$RELEASE_LABELS_AWK")
    odd=$(printf '%s\n' "$REL" | sed -n "s/^ODD$TAB//p" | head -n 1)
    if [ -n "$odd" ]; then
      unknown "every label in $REL_FILE exists (couldn't read its label names: $odd)"
    else
      labels_exist "$REL_FILE" D93F0B "$(printf '%s\n' "$REL" | sed -n "s/^L$TAB//p" | sort -u)"
    fi
    break
  elif ! not_found; then
    unknown "every label in $REL_FILE exists (couldn't read it)"
    break
  fi
done

# Pull request template. GitHub reads pull_request_template.md, in any case,
# from .github/, the root or docs/, and when the repo has none, from the
# owner's public .github repository. A PULL_REQUEST_TEMPLATE/ folder of
# several templates fills in none by default, so it doesn't count.
# template_in <repo> [<ref>]: prints where the template is and returns 0, or
# returns 1 when there is none, or 2 when a folder couldn't be read.
template_in() {
  local dir list name state=1
  for dir in .github "" docs; do
    if list=$(get "repos/$1/contents${dir:+/$dir}${2:+?ref=$2}"); then
      name=$(printf '%s' "$list" | jq -r 'if type == "array" then .[] else empty end
        | select(.type == "file" and (.name | ascii_downcase) == "pull_request_template.md") | .path' | head -n 1)
      if [ -n "$name" ]; then printf '%s' "$name"; return 0; fi
    elif ! not_found; then
      state=2
    fi
  done
  return "$state"
}
OWNER=${REPO%%/*}
TPL_RULE="pull requests get a description template"
TPL_FIX="# By hand: copy templates/github/pull_request_template.md to .github/pull_request_template.md, keeping its Source: line, and merge it as a pull request."
where=$(template_in "$REPO" "$BRANCH")
here=$?
if [ "$here" = 0 ]; then
  ok "$TPL_RULE ($where)"
elif [ "$here" = 2 ]; then
  unknown "$TPL_RULE (couldn't list the folders it may be in)"
elif [ "$REPO" = "$OWNER/.github" ]; then
  missing "$TPL_RULE" "$TPL_FIX"
elif OWNER_JSON=$(get "repos/$OWNER/.github"); then
  if is "$OWNER_JSON" '.private == false'; then
    where=$(template_in "$OWNER/.github")
    there=$?
    if [ "$there" = 0 ]; then
      ok "$TPL_RULE ($OWNER/.github: $where)"
    elif [ "$there" = 2 ]; then
      unknown "$TPL_RULE (couldn't list the folders of $OWNER/.github it may be in)"
    else
      missing "$TPL_RULE" "$TPL_FIX"
    fi
  else
    missing "$TPL_RULE" "$TPL_FIX"
  fi
elif not_found; then
  missing "$TPL_RULE" "$TPL_FIX"
else
  unknown "$TPL_RULE (couldn't read $OWNER/.github)"
fi

fetch_workflows
wf_state=$?
if [ "$wf_state" = 0 ]; then
  wf_bad=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if grep -Fqx -- "$f" "$WORK/wf.bad"; then
      unknown "$f (couldn't read it)"
      wf_bad=1
      continue
    fi
    text=$(cat "$WORK/wf/${f##*/}")
    # Any mention outside a comment: on: pull_request_target, a flow list, a block list or a key.
    if printf '%s\n' "$text" | sed 's/#.*//' | grep -Eq '(^|[^[:alnum:]_-])pull_request_target([^[:alnum:]_-]|$)'; then
      wf_bad=1
      missing "$f doesn't use pull_request_target" "# By hand: move $f to a pull_request run plus a workflow_run, as templates/github/workflows/ does."
    fi
    top=$(printf '%s\n' "$text" | sed 's/#.*//' | grep -E '^permissions:' | head -1)
    if [ -z "$top" ] || printf '%s\n' "$top" | grep -Eq 'write-all'; then
      wf_bad=1
      missing "$f sets top-level permissions, not write-all" "# By hand: add a top-level permissions: block to $f (permissions: {} or contents: read), and grant more per job."
    fi
    # kstack's ci.yml and pr-events.yml name the default branch. On a repo with
    # another one, pr-events.yml never starts the review gate for a push.
    if printf '%s\n' "$text" | head -n 1 | grep -q '^# Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/'; then
      named=$(printf '%s\n' "$text" | sed 's/#.*//' | sed -nE 's/^[[:space:]]+branches:[[:space:]]*\[(.*)\][[:space:]]*$/\1/p' | tr ',' '\n' | tr -d "\"' \t" | sort -u)
      if [ -n "$named" ] && ! printf '%s\n' "$named" | grep -Fxqe "$BRANCH"; then
        wf_bad=1
        named=$(printf '%s' "$named" | tr '\n' ' ')
        missing "$f names the default branch, $BRANCH (it names $named)" "# By hand: rename the default branch to $named, which kstack's workflows name, or name $BRANCH in $f."
      fi
    fi
  done <"$WORK/wf.list"
  [ "$wf_bad" = 0 ] && ok "workflows use no pull_request_target and set top-level permissions, not write-all"
elif [ "$wf_state" = 2 ]; then
  ok "no workflows"
else
  unknown "workflows (couldn't list .github/workflows)"
fi

# A required check that no workflow produces never reports, unless another app
# or service sets it, so every pull request waits for it: often a check whose
# workflow was replaced or deleted.
if [ -n "$REQUIRED" ] && [ "$wf_state" != 1 ] && [ ! -s "$WORK/wf.bad" ]; then
  unproduced_checks "$REQUIRED" | while IFS="$TAB" read -r c src rs; do
    unproduced_warning "$c" "$src" "$rs" waits
  done
fi

# A --check that isn't required yet and that nothing produces would make every
# pull request wait once the ruleset requires it: often a mistyped name.
if [ "$PLAN" = 1 ] && [ -n "$CHECKS" ]; then
  NEW_CHECKS=$(printf '%s\n' "$CHECKS" | jq -R . | jq -cs --argjson had "${REQUIRED:-[]}" 'map(select(length > 0)) - [$had[].context] | map({context: .})')
  if [ "$wf_state" = 1 ] || [ -s "$WORK/wf.bad" ]; then
    printf '%s' "$NEW_CHECKS" | jq -r '.[].context' | while IFS= read -r c; do
      echo "warning: --check $c: couldn't read every workflow on $BRANCH, so nothing here shows whether one produces it; if none does, every pull request would wait for it once the ruleset requires it"
    done
  else
    unproduced_checks "$NEW_CHECKS" | while IFS="$TAB" read -r c src rs; do
      echo "warning: --check $c: no workflow on $BRANCH seems to produce it; unless another app or service sets it, every pull request would wait for it once the ruleset requires it"
    done
  fi
fi

if [ "$PLAN" = 1 ] && [ -s "$FIXES" ]; then
  echo
  echo "To fix what is missing (read each first; nothing was run). Paths are from plugins/engineering:"
  awk '!seen[$0]++' "$FIXES"
fi

if [ "$MISSING" = 1 ]; then exit 1; fi
if [ "$UNKNOWN" = 1 ]; then exit 3; fi
exit 0
