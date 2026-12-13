#!/usr/bin/env bash
# Checks that every TypeScript, JavaScript, Swift and Go part of a repo has a
# dead code checker set up, and that a CI workflow runs one. Rule: "CI fails on
# dead code in every app, service and package" (any-tech.md, Dead code; a
# required rule).
#
# What counts as set up:
#   - package.json: a "dead-code" script in it, or in a package.json in a
#     folder above it (a workspace root that runs Knip across workspaces)
#   - go.mod: golang.org/x/tools/cmd/deadcode recorded as a tool
#   - an XcodeGen project.yml, a Tuist Project.swift, a Package.swift or a
#     committed .xcodeproj: a .periphery.yml in its folder or a folder above it
# A workflow under .github/workflows must run a checker: a dead-code script
# (run dead-code, yarn dead-code, make dead-code, scripts/dead-code), knip,
# periphery scan or go tool deadcode. Otherwise the setup never runs. Running
# this script, or a job named dead-code, doesn't count.
#
# Other stacks (Cargo.toml, pyproject.toml, Gradle, Maven) are listed as notes
# and don't fail: the script doesn't know their checkers, so review covers them.
# Paths under node_modules, vendor, Pods, fixtures, testdata and __fixtures__
# are skipped.
#
# Usage: check-dead-code.sh [folder in the repo]   (default: the current
# folder). It checks the whole repo that folder is in. Exits 0 when every part
# it knows has a checker and CI runs one, 1 when any doesn't, 2 when it can't
# run.

set -u

DIR=${1:-.}
ROOT=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) \
  || { echo "check-dead-code: $DIR isn't in a git checkout" >&2; exit 2; }
cd "$ROOT" || exit 2

FAILED=0
PARTS=0

skipped() { # skipped <path>: true for vendored code and test fixtures
  case "/$1" in
    */node_modules/* | */vendor/* | */Pods/* | */fixtures/* | */testdata/* | */__fixtures__/*) return 0 ;;
  esac
  return 1
}

# covered_above <dir> <test>: runs <test> <folder> for <dir> and each folder
# above it up to the repo root; true when any passes.
covered_above() {
  local d=$1 test=$2
  while :; do
    "$test" "$d" && return 0
    [ "$d" = . ] && return 1
    case "$d" in
      */*) d=${d%/*} ;;
      *) d=. ;;
    esac
  done
}

# shellcheck disable=SC2329 # called through covered_above
has_dead_code_script() { [ -f "$1/package.json" ] && tr -d '\r' <"$1/package.json" | grep -Eq '"dead-code"[[:space:]]*:'; }
# shellcheck disable=SC2329 # called through covered_above
has_periphery() { [ -f "$1/.periphery.yml" ] || [ -f "$1/.periphery.yaml" ]; }

dir_of() { case "$1" in */*) echo "${1%/*}" ;; *) echo . ;; esac; }

# core.quotePath=false: otherwise git quotes a path with non-ASCII characters,
# and the quoted name matches none of the patterns below.
FILES=$(git -c core.quotePath=false ls-files)

while IFS= read -r f; do
  [ -n "$f" ] || continue
  skipped "$f" && continue
  d=$(dir_of "$f")
  case "$f" in
    package.json | */package.json)
      PARTS=$((PARTS + 1))
      covered_above "$d" has_dead_code_script \
        || { echo "FAIL: $f: no \"dead-code\" script here or in a workspace root above it (Knip: templates/dead-code/knip.jsonc)"; FAILED=1; }
      ;;
    go.mod | */go.mod)
      PARTS=$((PARTS + 1))
      tr -d '\r' <"$f" | grep -Eq '(^|[[:space:]])golang\.org/x/tools/cmd/deadcode([[:space:]]|$)' \
        || { echo "FAIL: $f: deadcode isn't recorded as a tool (go get -tool golang.org/x/tools/cmd/deadcode)"; FAILED=1; }
      ;;
    project.yml | */project.yml)
      # Only an XcodeGen spec: it has a top-level targets: key.
      tr -d '\r' <"$f" | grep -Eq '^targets:' || continue
      PARTS=$((PARTS + 1))
      covered_above "$d" has_periphery \
        || { echo "FAIL: $f: no .periphery.yml in its folder or above it (templates/dead-code/periphery.yml)"; FAILED=1; }
      ;;
    Project.swift | */Project.swift | Package.swift | */Package.swift | *.xcodeproj/project.pbxproj)
      case "$f" in *.xcodeproj/project.pbxproj) d=$(dir_of "${f%/project.pbxproj}") ;; esac
      PARTS=$((PARTS + 1))
      covered_above "$d" has_periphery \
        || { echo "FAIL: $f: no .periphery.yml in its folder or above it (templates/dead-code/periphery.yml)"; FAILED=1; }
      ;;
    Cargo.toml | */Cargo.toml | pyproject.toml | */pyproject.toml | build.gradle | */build.gradle | build.gradle.kts | */build.gradle.kts | pom.xml | */pom.xml)
      echo "note: $f: this script knows no dead code checker for this stack; check that CI runs one (any-tech.md, Dead code)"
      ;;
  esac
done <<EOF_FILES
$FILES
EOF_FILES

if [ "$PARTS" -gt 0 ]; then
  ran=0
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    # Match a command that runs a checker, not any mention of dead-code: this
    # script's name and a job key such as dead-code-setup contain it too.
    if tr -d '\r' <"$w" | grep -v '^[[:space:]]*#' | sed 's/check-dead-code//g' \
      | grep -Eq '(run|yarn|make)[[:space:]]+dead-code|scripts/dead-code|knip|periphery[[:space:]]+scan|tool[[:space:]]+deadcode|cmd/deadcode'; then
      ran=1
      break
    fi
  done <<EOF_WF
$(printf '%s\n' "$FILES" | grep -E '^\.github/workflows/[^/]+\.ya?ml$')
EOF_WF
  if [ "$ran" = 0 ]; then
    echo "FAIL: no workflow in .github/workflows runs a dead code check (templates/dead-code/dead-code.yml)"
    FAILED=1
  fi
fi

[ "$FAILED" = 0 ] && echo "ok: $PARTS parts, each with a dead code checker, and a workflow that runs one"
exit "$FAILED"
