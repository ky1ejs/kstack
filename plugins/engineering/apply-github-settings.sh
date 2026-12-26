#!/usr/bin/env bash
# Applies the GitHub rules (github.md in the engineering skill) to a
# repository's settings. It runs check-github-repo.sh --plan, shows each command
# the plan prints and runs only those you answer "y" to. A repo admin runs it,
# signed in to gh: a repo made from a template gets the template's files, but
# none of its settings, labels or rulesets.
#
# Usage: apply-github-settings.sh --repo owner/repo --check name [--check name]...
#
# Each --check names a CI job the default branch must require besides
# review-gate. At least one is needed, since auto-merge waits only for required
# checks. No answer, or anything but "y", skips the command.
#
# It won't offer the default branch's ruleset until review-gate.yml is on that
# branch: the ruleset requires its status, so every pull request would wait
# forever. Before it asks about a ruleset it prints the JSON, and sends exactly
# that. What no command can fix, such as a missing file, it lists for you to do
# by hand. The approver app isn't covered: github-setup.md has its steps.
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
CHECKS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--check) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value" ;;
    *) die "unknown argument $1" ;;
  esac
  case "$1" in
    --repo) REPO=$2 ;;
    --check)
      # The plan puts the name in double quotes, where the shell reads these.
      case "$2" in *[\"\$\`\\]*) die "--check can't hold a quote, a dollar, a backquote or a backslash" ;; esac
      ARGS+=(--check "$2"); CHECKS=1 ;;
  esac
  shift 2
done
printf '%s\n' "$REPO" | grep -Eqx '[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' || die "pass --repo owner/repo"
[ "$CHECKS" = 1 ] || die "pass a --check for each CI job a pull request must pass"
command -v jq >/dev/null 2>&1 || die "needs jq"
command -v gh >/dev/null 2>&1 || die "needs gh"

INFO=$(gh api "repos/$REPO") || die "can't read $REPO"
[ "$(printf '%s' "$INFO" | jq -r '.permissions.admin')" = true ] || die "you aren't an admin of $REPO, or gh's token can't act as one"
BRANCH=$(printf '%s' "$INFO" | jq -r .default_branch)
# The plan's commands carry the name unquoted.
printf '%s\n' "$BRANCH" | grep -Eqx '[A-Za-z0-9_./-]+' || die "the default branch's name has a character this script won't put in a command: $BRANCH"

WORK=$(mktemp -d) || exit 2
trap 'rm -rf "$WORK"' EXIT

# ask: whether the answer on standard input is y.
ask() {
  local answer=""
  printf 'Run it? [y/N] '
  IFS= read -r answer || true
  echo
  [ "$answer" = y ] || [ "$answer" = Y ]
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
no_ruleset=0
: >"$WORK/by-hand"
# The plan is on descriptor 3, so standard input stays the person's.
while IFS= read -r line <&3; do
  case "$line" in
    "gh api -X "*|"checks/check-github-repo.sh --"*" | gh api -X "*" --input -") ;;
    # A comment explains the commands under it, or stands alone.
    *) [ -z "$note" ] || printf '%s\n' "$note" >>"$WORK/by-hand"; note=${line#"# "}; continue ;;
  esac
  echo
  [ -z "$note" ] || echo "$note"
  note=""
  case "$line" in
    checks/*)
      if ! gh api "repos/$REPO/contents/.github/workflows/review-gate.yml?ref=$BRANCH" >/dev/null 2>&1; then
        echo "Skipped the ruleset: .github/workflows/review-gate.yml isn't on $BRANCH, so its required status would never report. Merge it, then run this again."
        no_ruleset=1
        continue
      fi
      # Print what the left side makes, and send that, not a second reading.
      (cd "$HERE" && bash -c "${line% | gh api -X *}") >"$WORK/ruleset.json" </dev/null || failed
      cat "$WORK/ruleset.json"
      send="gh api -X ${line##* | gh api -X }"
      echo "$send"
      if ask; then
        (cd "$HERE" && bash -c "$send") <"$WORK/ruleset.json" >/dev/null || failed
      else
        no_ruleset=1
      fi ;;
    "gh api -X DELETE "*"/protection")
      if [ "$no_ruleset" = 1 ]; then
        echo "Kept classic branch protection: the ruleset that replaces it wasn't applied."
        continue
      fi
      echo "$line"
      if ask; then (cd "$HERE" && bash -c "$line") </dev/null >/dev/null || failed; fi ;;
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
