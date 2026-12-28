#!/usr/bin/env bash
# Applies the GitHub rules (github.md in the engineering skill) to a
# repository's settings. It runs check-github-repo.sh --plan, shows each command
# the plan prints and runs only those you answer "y" to. A repo admin runs it,
# signed in to gh: a repo made from a template gets the template's files, but
# none of its settings, labels or rulesets.
#
# Usage: apply-github-settings.sh --repo owner/repo --check name [--check name]... [--approver-app]
#
# Each --check names a CI job the default branch must require besides
# review-gate. At least one is needed, since auto-merge waits only for required
# checks. No answer, or anything but "y", skips the command.
#
# It won't offer the default branch's ruleset until review-gate.yml, and the
# pr-events.yml that starts it, are on that branch: the ruleset requires the
# gate's status, so every pull request would wait forever. It warns about a
# --check that no workflow seems to produce, for the same reason. Before it asks
# about a ruleset it prints the JSON, and sends exactly that. It offers to
# remove classic branch protection only once it reads back rules on the branch
# that block deletion and force pushes, and require an approval, review-gate and
# every --check, of everyone but admins. It prints the protection first, because that can hold a rule
# the ruleset doesn't. What no command can fix, such as a missing
# file or an environment with reviewers a command could drop, it lists for you
# to do by hand. With --approver-app that list names the approver app until it
# is set up; github-setup.md has its steps.
#
# Exits with the audit's code once done (0 when every rule holds, 1 when
# something is missing, 3 when something couldn't be read), 1 at the first
# command that fails, and 2 when it can't start. Safe to run again: it plans
# from the settings as they are. Needs gh and jq.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
AUDIT="$HERE/checks/check-github-repo.sh"

die() { echo "apply-github-settings: $1" >&2; exit 2; }

REPO=""
ARGS=()
WANTED=(review-gate)
while [ $# -gt 0 ]; do
  case "$1" in
    --approver-app) ARGS+=(--approver-app); shift; continue ;;
    --repo|--check) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value" ;;
    *) die "unknown argument $1" ;;
  esac
  case "$1" in
    --repo) REPO=$2 ;;
    --check)
      # The plan puts the name in double quotes, where the shell reads these.
      case "$2" in *[\"\$\`\\]*) die "--check can't hold a quote, a dollar, a backquote or a backslash" ;; esac
      ARGS+=(--check "$2"); WANTED+=("$2") ;;
  esac
  shift 2
done
printf '%s\n' "$REPO" | grep -Eqx '[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' || die "pass --repo owner/repo"
[ "${#WANTED[@]}" -gt 1 ] || die "pass a --check for each CI job a pull request must pass"
command -v jq >/dev/null 2>&1 || die "needs jq"
command -v gh >/dev/null 2>&1 || die "needs gh"

INFO=$(gh api "repos/$REPO") || die "can't read $REPO"
[ "$(printf '%s' "$INFO" | jq -r '.permissions.admin')" = true ] || die "you aren't an admin of $REPO, or gh's token can't act as one"
BRANCH=$(printf '%s' "$INFO" | jq -r .default_branch)
# The plan's commands carry the name unquoted.
printf '%s\n' "$BRANCH" | grep -Eqx '[A-Za-z0-9_./-]+' || die "the default branch's name has a character this script won't put in a command: $BRANCH"

WORK=$(mktemp -d) || exit 2
trap 'rm -rf "$WORK"' EXIT

# ask [<question>]: whether the answer on standard input is y.
ask() {
  local answer=""
  printf '%s [y/N] ' "${1:-Run it?}"
  IFS= read -r answer || true
  echo
  [ "$answer" = y ] || [ "$answer" = Y ]
}
# on_branch <workflow file>: 0 when the default branch has it, 1 when it
# doesn't, 2 when that couldn't be read.
on_branch() {
  gh api "repos/$REPO/contents/.github/workflows/$1?ref=$BRANCH" >/dev/null 2>"$WORK/err" && return 0
  grep -q 'HTTP 404' "$WORK/err" && return 1
  return 2
}
# covered: whether the branch's rules, as they are now, require what the plan's
# ruleset does, of everyone but admins: classic protection may be what requires
# the rest, or what holds someone a ruleset lets past.
covered() {
  local want rules id
  want=$(printf '%s\n' "${WANTED[@]}" | jq -R . | jq -cs .)
  rules=$(gh api "repos/$REPO/rules/branches/$BRANCH" 2>/dev/null) || return 1
  printf '%s' "$rules" | jq -e --argjson want "$want" '
    ([.[].type] | index("deletion") and index("non_fast_forward"))
    and any(.[]; .type == "pull_request" and (.parameters.required_approving_review_count // 0) >= 1)
    and ($want - [.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == [])
  ' >/dev/null 2>&1 || return 1
  for id in $(printf '%s' "$rules" | jq -r '[.[].ruleset_id // empty] | unique | .[]'); do
    gh api "repos/$REPO/rulesets/$id" 2>/dev/null | jq -e '.bypass_actors != null and all(.bypass_actors[];
      .bypass_mode == "pull_request" and ((.actor_type == "RepositoryRole" and .actor_id == 5) or .actor_type == "OrganizationAdmin"))' >/dev/null 2>&1 || return 1
  done
}
failed() {
  echo "That failed. Nothing after it was run; fix the cause and run this again." >&2
  exit 1
}

echo "Reading $REPO's settings..."
"$AUDIT" --repo "$REPO" "${ARGS[@]}" --plan >"$WORK/audit"
[ $? -le 1 ] || grep -q '^unknown: ' "$WORK/audit" || die "the audit didn't finish"
grep -E '^(missing|unknown|warning): ' "$WORK/audit"
sed '1,/^To fix what is missing/d' "$WORK/audit" >"$WORK/plan"

note=""
: >"$WORK/by-hand"
# The plan is on descriptor 3, so standard input stays the person's.
while IFS= read -r line <&3; do
  case "$line" in
    "gh api -X "*|"checks/check-github-repo.sh --"*" | gh api -X "*" --input -") ;;
    "# By hand: "*) printf '%s\n' "${line#"# By hand: "}" >>"$WORK/by-hand"; continue ;;
    # Any other comment is about the command under it. One with none is listed.
    *) [ -z "$note" ] || printf '%s\n' "$note" >>"$WORK/by-hand"; note=${line#"# "}; continue ;;
  esac
  echo
  [ -z "$note" ] || echo "$note"
  note=""
  case "$line" in
    checks/*)
      held=""
      for f in review-gate.yml pr-events.yml; do
        on_branch "$f"
        case $? in
          1) held=".github/workflows/$f isn't on $BRANCH, so the required status would never report. Merge it, then run this again."; break ;;
          2) held="couldn't read whether .github/workflows/$f is on $BRANCH ($(head -n 1 "$WORK/err")). Run this again once it can be read."; break ;;
        esac
      done
      if [ -n "$held" ]; then
        echo "Skipped the ruleset: $held"
        continue
      fi
      # Print what the left side makes, and send that, not a second reading.
      (cd "$HERE" && bash -c "${line% | gh api -X *}") >"$WORK/ruleset.json" </dev/null || failed
      cat "$WORK/ruleset.json"
      send="gh api -X ${line##* | gh api -X }"
      echo "$send"
      grep '^warning: --check ' "$WORK/audit"
      if ask; then (cd "$HERE" && bash -c "$send") <"$WORK/ruleset.json" >/dev/null || failed; fi ;;
    "gh api -X DELETE "*"/protection")
      # Read the rules as they are now: the ruleset may have been skipped,
      # declined, or never offered because the audit couldn't read the rules.
      if ! covered; then
        echo "Kept classic branch protection: couldn't read rules on $BRANCH that block deletion and force pushes, and require an approval, review-gate and every --check, with only admins on a bypass list, for pull requests only. Run this again once a ruleset does."
        continue
      fi
      if ! gh api "repos/$REPO/branches/$BRANCH/protection" >"$WORK/protection.json" 2>/dev/null \
          || ! jq 'del(.. | .url?, .contexts_url?, .users_url?, .teams_url?, .apps_url?)' "$WORK/protection.json"; then
        echo "Kept classic branch protection: couldn't read what it holds. Run this again."
        continue
      fi
      echo "$line"
      if ask; then (cd "$HERE" && bash -c "$line") </dev/null >/dev/null || failed; fi ;;
    "gh api -X PUT repos/$REPO/environments/"*)
      # The PUT alone leaves no branch that may deploy, so the POST that adds
      # the default branch goes with it on one answer.
      IFS= read -r second <&3 || second=""
      case "$second" in
        "gh api -X POST repos/$REPO/environments/"*"/deployment-branch-policies "*) ;;
        *) die "the plan's environment command has no branch to go with it: $line" ;;
      esac
      echo "$line"
      echo "$second"
      if ask "Run both?"; then
        (cd "$HERE" && bash -c "$line") </dev/null >/dev/null || failed
        (cd "$HERE" && bash -c "$second") </dev/null >/dev/null || failed
      fi ;;
    *)
      echo "$line"
      if ask; then (cd "$HERE" && bash -c "$line") </dev/null >/dev/null || failed; fi ;;
  esac
done 3<"$WORK/plan"
[ -z "$note" ] || printf '%s\n' "$note" >>"$WORK/by-hand"

if [ -s "$WORK/by-hand" ]; then
  echo
  echo "Do these by hand:"
  sed 's/^/- /' "$WORK/by-hand"
fi

echo
echo "$REPO now:"
"$AUDIT" --repo "$REPO" "${ARGS[@]}"
