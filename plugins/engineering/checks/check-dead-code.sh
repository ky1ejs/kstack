#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/check-dead-code.sh. check-copies.sh compares a repo's copy with it.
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
# A workflow under .github/workflows, or a local action one calls (uses:
# ./<folder>, read from its action.yml or action.yaml, and so on down), must
# run a checker for each stack found: Knip or a package manager's dead-code
# script for TypeScript and JavaScript, go tool deadcode for Go, periphery
# scan for Swift. A dead-code target run another way (make, just,
# scripts/dead-code, or nx or turbo, with a version pin such as nx@20 or not)
# counts for every stack. Otherwise the setup never runs. Running this script,
# a job, step, output or local action named dead-code, or reading or setting
# such an output (needs.<job>.outputs.dead-code, dead-code=...), doesn't count.
# Where the repo has a target map (.github/targets.json) and a workflow runs its
# targets' commands (matrix.target.dead-code), each target's dead-code command
# is read from the map as if the workflow held it. That needs jq.
#
# Limits: it reads text, not YAML. An action from another repo, or a local
# action that isn't committed, isn't read. A # starts a comment at a line's
# start or after a space outside quotes, which fits YAML and shell but not
# every line: a quote opens only at the start of a word, and a quote left open
# at the line's end counts as none, so a quoted string over several lines can
# lose a # and what follows it. A multi-line description: isn't dropped.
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
HAS_JS=0 HAS_GO=0 HAS_SWIFT=0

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
      PARTS=$((PARTS + 1)) HAS_JS=1
      covered_above "$d" has_dead_code_script \
        || { echo "FAIL: $f: no \"dead-code\" script here or in a workspace root above it (Knip: templates/dead-code/knip.jsonc)"; FAILED=1; }
      ;;
    go.mod | */go.mod)
      PARTS=$((PARTS + 1)) HAS_GO=1
      tr -d '\r' <"$f" | grep -Eq '(^|[[:space:]])golang\.org/x/tools/cmd/deadcode([[:space:]]|$)' \
        || { echo "FAIL: $f: deadcode isn't recorded as a tool (go get -tool golang.org/x/tools/cmd/deadcode)"; FAILED=1; }
      ;;
    project.yml | */project.yml)
      # Only an XcodeGen spec: it has a top-level targets: key.
      tr -d '\r' <"$f" | grep -Eq '^targets:' || continue
      PARTS=$((PARTS + 1)) HAS_SWIFT=1
      covered_above "$d" has_periphery \
        || { echo "FAIL: $f: no .periphery.yml in its folder or above it (templates/dead-code/periphery.yml)"; FAILED=1; }
      ;;
    Project.swift | */Project.swift | Package.swift | */Package.swift | *.xcodeproj/project.pbxproj)
      case "$f" in *.xcodeproj/project.pbxproj) d=$(dir_of "${f%/project.pbxproj}") ;; esac
      PARTS=$((PARTS + 1)) HAS_SWIFT=1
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
  # The files CI runs: each workflow, and each local action (uses: ./<path>)
  # a workflow or another local action calls, read from the action.yml or
  # action.yaml in that folder. A local action that isn't committed is skipped,
  # because CI can't run it either.
  uses_local() { # uses_local <file>: the folders of the local actions it calls
    tr -d '\r' <"$1" | sed -nE "s#^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*[\"']?\./([^\"'[:space:]]*).*#\\1#p" \
      | grep -v '^\.github/workflows/' | sed -E 's#/+$##; s#^$#.#'
  }
  READ=$(printf '%s\n' "$FILES" | grep -E '^\.github/workflows/[^/]+\.ya?ml$')
  NEXT=$READ
  while [ -n "$NEXT" ]; do
    FOUND=""
    while IFS= read -r w; do
      [ -n "$w" ] || continue
      while IFS= read -r a; do
        # An empty line is the here-doc's when nothing is called; the root
        # (uses: ./) comes as "." so an uncalled root action.yml isn't read.
        [ -n "$a" ] || continue
        [ "$a" = . ] && a=""
        for f in "${a:+$a/}action.yml" "${a:+$a/}action.yaml"; do
          printf '%s\n' "$FILES" | grep -Fxq -- "$f" || continue
          printf '%s\n' "$READ" "$FOUND" | grep -Fxq -- "$f" && continue
          FOUND=$(printf '%s\n%s' "$FOUND" "$f")
        done
      done <<EOF_USES
$(uses_local "$w")
EOF_USES
    done <<EOF_NEXT
$NEXT
EOF_NEXT
    FOUND=$(printf '%s\n' "$FOUND" | grep .)
    NEXT=$FOUND
    [ -n "$FOUND" ] && READ=$(printf '%s\n%s' "$READ" "$FOUND")
  done
  # Their commands. Comments go first: a # at a line's start, or after a space
  # outside quotes, starts one in YAML and in a shell, so "step #1" stays.
  # Then this script's name, key-only lines, keys that name rather than run
  # (name:, description:, needs:, id:, if:, outputs:), the items of a needs:
  # list, everything under an outputs: key (but not a job whose id is
  # outputs), needs.<job>, steps.<id> and jobs.<job> expressions with any
  # .outputs.<name> they read, and calls to a workflow or action in this repo
  # (read in their own right) are dropped, because a job, step, output or
  # action called dead-code isn't a checker.
  # Each file ends with a newline, so one with no final newline doesn't glue
  # onto the next file's first line.
  WF=$(printf '%s\n' "$READ" | while IFS= read -r w; do
    [ -n "$w" ] && { tr -d '\r' <"$w"; echo; }
  done | awk '
    # strip <line> <quotes>: the line up to its comment. With quotes set, a
    # quote opens only at the start of a word (after a space, :, =, a bracket
    # and the like), so the apostrophe in "the team'"'"'s run" opens none.
    function strip(line, quotes,   out, q, n, i, c, p) {
      out = ""; q = ""; n = length(line)
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1); p = (i == 1) ? " " : substr(line, i - 1, 1)
        if (q == "") {
          if (c == "#" && p ~ /[ \t]/) break
          if (quotes && (c == "\"" || c == "\047") && p ~ /[ \t:=(\[{,$;|&<>]/) q = c
        } else if (q == "\"" && c == "\\") { out = out c; i++; c = substr(line, i, 1) }
        else if (c == q) q = ""
        out = out c
      }
      unclosed = (q != "")
      return out
    }
    {
      out = strip($0, 1)
      # A quote still open at the line end was no quote: strip from the
      # first # after a space, as if there were none.
      if (unclosed) out = strip($0, 0)
      sub(/[ \t]+$/, "", out)
      print out
    }' \
    | awk 'function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
           # The ids of the jobs under jobs:, so a job whose id is outputs
           # isn'"'"'t read as an outputs: block.
           /^jobs:[ \t]*$/ { injobs = 1; jobind = -1 }
           injobs && /^[^ \t]/ && !/^jobs:/ { injobs = 0 }
           injobs && jobind < 0 && /^[ \t]+[^ \t]/ { jobind = indent($0) }
           inout && /^[ \t]*$/ { next }
           inout && indent($0) > outind { next }
           { inout = 0 }
           /^[ \t]*outputs:[ \t]*$/ && !(injobs && indent($0) == jobind) { inout = 1; outind = indent($0); next }
           /^[ \t]*needs:[ \t]*$/ { inneeds = 1; next }
           inneeds && /^[ \t]*$/ { next }
           inneeds && /^[ \t]*-[ \t]*["\047]?[A-Za-z0-9_-]+["\047]?[ \t]*$/ { next }
           { inneeds = 0; print }' \
    | grep -Ev '^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*["'"'"']?\./' \
    | grep -Ev '^[[:space:]]*-?[[:space:]]*[A-Za-z0-9_.-]+:[[:space:]]*$' \
    | grep -Ev '^[[:space:]]*-?[[:space:]]*(name|description|needs|id|if|group|environment|outputs):' \
    | sed -E 's/check-dead-code//g; s/(needs|steps|jobs)\.[A-Za-z0-9_-]+//g; s/\.outputs\.[A-Za-z0-9_-]+//g')
  # The target map's commands take the place of the expression that runs them,
  # without their comments. One target's own script or task, such as
  # scripts/dead-code-web.sh, counts as dead-code: the map gives each target one.
  MAPPED=""
  if printf '%s\n' "$FILES" | grep -Fxq .github/targets.json && printf '%s\n' "$WF" | grep -Fq 'matrix.target.dead-code'; then
    command -v jq >/dev/null 2>&1 || { echo "check-dead-code: needs jq to read .github/targets.json" >&2; exit 2; }
    COMMANDS=$(jq -r '.targets[] | .["dead-code"]' .github/targets.json 2>/dev/null) \
      || { echo "check-dead-code: can't read the targets in .github/targets.json" >&2; exit 2; }
    WF=$(printf '%s\n' "$WF" | sed 's/matrix\.target\.dead-code//g'; printf '%s\n' "$COMMANDS" \
      | sed -E 's/(^|[[:space:]])#.*$//; s/check-dead-code//g; s/(^|[^A-Za-z0-9_-])dead-code-[A-Za-z0-9_-]+/\1dead-code/g')
    MAPPED=", and no target's dead-code command in .github/targets.json,"
  fi
  # A dead-code target or script, as a whole word. A package manager running
  # package.json's script (npm run dead-code, pnpm -r run dead-code, yarn
  # workspaces foreach run dead-code) counts for TypeScript and JavaScript
  # only. Any other way (make, just, scripts/dead-code, or a build graph such
  # as nx or turbo, even started through pnpm exec or npx) counts for every
  # stack, because it can run all of them.
  # dead-code= sets an output or a variable of that name, so it isn't one.
  WORD='(^|[^A-Za-z0-9_-])dead-code([^A-Za-z0-9_=-]|$)'
  PM='(^|[^A-Za-z0-9_-])(npm|pnpm|yarn|bun|npx)[[:space:]]'
  # A version pin on the graph tool (npx nx@20, turbo@2) is the same tool.
  GRAPH='(^|[^A-Za-z0-9_-])(nx|turbo)(@[^[:space:]]*)?[[:space:]]'
  # Split each line into its commands (&&, ||, ;, |), so a package manager in
  # one command (npm ci && make dead-code) doesn't decide another's stack.
  DC=$(printf '%s\n' "$WF" | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }' | grep -E "$WORD")
  ANY=0 JS=0
  if printf '%s\n' "$DC" | grep -E "$PM" | grep -Evq "$GRAPH"; then JS=1; fi
  if printf '%s\n' "$DC" | grep -Ev "$PM" | grep -q .; then ANY=1; fi
  if printf '%s\n' "$DC" | grep -E "$PM" | grep -Eq "$GRAPH"; then ANY=1; fi
  ran() { # ran <stack> <checker pattern>
    [ "$ANY" = 1 ] && return 0
    printf '%s\n' "$WF" | grep -Eq "$2" && return 0
    echo "FAIL: no workflow in .github/workflows$MAPPED runs a $1 dead code check (templates/dead-code/dead-code.yml)"
    FAILED=1
  }
  if [ "$HAS_JS" = 1 ] && [ "$JS" = 0 ]; then ran "TypeScript/JavaScript" 'knip'; fi
  if [ "$HAS_GO" = 1 ]; then ran Go 'tool[[:space:]]+deadcode|cmd/deadcode'; fi
  if [ "$HAS_SWIFT" = 1 ]; then ran Swift 'periphery[[:space:]]+scan'; fi
fi

[ "$FAILED" = 0 ] && echo "ok: $PARTS parts, each with a dead code checker, and a workflow that runs one"
exit "$FAILED"
