#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/check-apple-warnings.sh. check-copies.sh compares a repo's copy with it.
# Fails when an iOS or macOS build, or its tests, gave a warning. Rule: "CI
# fails on warnings by default" (any-tech.md, Warnings; apple.md, Warnings).
# Run it last in the repo's test script, after every test, and when the tests
# failed too, so one run lists every warning.
#
# Usage: check-apple-warnings.sh [--log FILE]... [--results BUNDLE]...
#                                [--exclude FOLDER]...
#
#   --log FILE        xcodebuild's own output, saved with tee before any
#                     formatter such as xcbeautify, and without -quiet: a clean
#                     quiet build prints nothing, and an empty log is refused.
#                     Each warning at a file in this repo counts once, with a
#                     line (Swift, C) or without (an asset catalog, Info.plist,
#                     the project).
#   --results BUNDLE  a test action's -resultBundlePath. Each runtime warning
#                     recorded counts, in a test or outside one, whichever code
#                     raised it.
#   --exclude FOLDER  a folder in the repo, given from its root, whose compiler
#                     warnings aren't the repo's: the derived data folder,
#                     where Swift packages are checked out, or Pods.
#
# It also touches each file a compiler warning names, and every file inside a
# folder one names, such as an asset catalog. An incremental build doesn't
# repeat the warnings of a file it doesn't compile again, so without that the
# next run would pass with the warning still in the code. Only the time on the
# file changes. To cover a run stopped during its tests, call it with --log
# straight after the build as well, and ignore its exit status there.
#
# Limits: warnings with no file at the start of the line (ld, a build phase,
# Xcode's own tools, a macro's expansion) aren't counted. Paths are matched by
# the repo's address, so run it on the checkout that was built. It can't tell
# an Xcode whose result bundles don't list runtime warnings from a run that had
# none, so plant one of each kind when you set it up and see it fail.
#
# Needs git, and with --results also xcrun and jq. Exits 0 with no warnings, 1
# with any, and 2 when it can't run or can't read a file it was given: a
# missing log is never a pass.

set -uo pipefail
# Build logs can hold bytes that aren't valid text, which BSD tools refuse in
# a UTF-8 locale.
export LC_ALL=C

usage() { echo "usage: check-apple-warnings.sh [--log FILE]... [--results BUNDLE]... [--exclude FOLDER]..." >&2; exit 2; }

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) \
  || { echo "check-apple-warnings: not in a git checkout" >&2; exit 2; }
# The same folder by the path the shell came in by: git resolves symlinks, and
# a build started from a symlinked path prints that path.
SHELL_ROOT=$(cd "./$(git rev-parse --show-cdup)" && pwd) || exit 2
[ "$(cd "$SHELL_ROOT" && pwd -P)" = "$(cd "$ROOT" && pwd -P)" ] || SHELL_ROOT=$ROOT
WORK=$(mktemp -d) || exit 2
trap 'rm -rf "$WORK"' EXIT
: >"$WORK/logs"; : >"$WORK/bundles"; : >"$WORK/exclude"; : >"$WORK/unread"
: >"$WORK/compiler"; : >"$WORK/runtime"

while [ $# -gt 0 ]; do
  [ $# -ge 2 ] && [ -n "$2" ] || usage
  case "$1" in
    --log) printf '%s\n' "$2" >>"$WORK/logs" ;;
    --results) printf '%s\n' "$2" >>"$WORK/bundles" ;;
    --exclude) folder=${2#./}; printf '%s\n' "${folder%/}/" >>"$WORK/exclude" ;;
    *) usage ;;
  esac
  shift 2
done
[ -s "$WORK/logs" ] || [ -s "$WORK/bundles" ] || usage
if [ -s "$WORK/bundles" ]; then
  for tool in xcrun jq; do
    command -v "$tool" >/dev/null 2>&1 || { echo "check-apple-warnings: --results needs $tool" >&2; exit 2; }
  done
fi

unread() { echo "can't read: $1" >>"$WORK/unread"; }

# Prints the lines of standard input that start with a path in the repo, from
# the repo's root, without those in an excluded folder.
in_repo() {
  ROOT="$ROOT/" SHELL_ROOT="$SHELL_ROOT/" awk -v exclude="$WORK/exclude" '
    BEGIN {
      while ((getline line <exclude) > 0) skip[++n] = line
      roots[1] = ENVIRON["ROOT"]; roots[2] = ENVIRON["SHELL_ROOT"]
    }
    {
      for (r = 1; r <= 2; r++) if (index($0, roots[r]) == 1) {
        path = substr($0, length(roots[r]) + 1)
        for (i = 1; i <= n; i++) if (index(path, skip[i]) == 1) next
        print path
        next
      }
    }'
}

# "path:line:column: warning: ", "path:object: warning: " for a storyboard,
# "path:./item: warning: " for an item in an asset catalog, whose name can hold
# spaces, or "path: warning: " for a whole file. The compiler prints one again
# for each architecture and target the file is compiled for.
PLACE='(:\./[^:]*|:[^: ]*)?(:[^: ]*)?: warning: '
while IFS= read -r file; do
  [ -f "$file" ] || { unread "$file"; continue; }
  [ -s "$file" ] || { echo "empty log (was xcodebuild run with -quiet?): $file" >>"$WORK/unread"; continue; }
  tr -d '\r' <"$file" | grep -aE "^/[^:]+$PLACE" | in_repo >>"$WORK/compiler"
done <"$WORK/logs"
sort -u -o "$WORK/compiler" "$WORK/compiler"

sed -E "s#^([^:]+)$PLACE.*#\\1#" "$WORK/compiler" | sort -u | while IFS= read -r path; do
  [ -e "$ROOT/$path" ] || continue
  # -H: the path itself may be a symlink.
  find -H "$ROOT/$path" -type f -exec touch {} + || echo "note: couldn't touch $path, so the next build may not repeat its warning"
done

# The bundle's test tree marks each test that recorded a runtime warning. One
# with several shows a single "Multiple Runtime Warnings" node there, so the
# warnings are read from each marked test's details.
# shellcheck disable=SC2016 # jq's variables, not the shell's
LINE='
(.sourceLocation // ([.. | objects | .sourceLocation? // empty][0])) as $at
| "\($test): \(.name | gsub("\\s+"; " "))"
  + (if $at.filePath? then " (\($at.filePath | ltrimstr($root) | ltrimstr($shell)):\($at.lineNumber))" else "" end)
'
DETAILS='.. | objects | select(.nodeType? == "Runtime Warning" and .name != "Multiple Runtime Warnings") |'
OUTSIDE='del(.. | objects | select(.nodeType? == "Test Case")) | .. | objects | select(.nodeType? == "Runtime Warning") |'
# list <test> <filter>: a line for each warning node the filter picks.
list() { jq -r --arg root "$ROOT/" --arg shell "$SHELL_ROOT/" --arg test "$1" "$2 $LINE"; }
while IFS= read -r bundle; do
  [ -d "$bundle" ] || { unread "$bundle"; continue; }
  # "input" fails on empty output, which jq would otherwise pass over.
  if ! { xcrun xcresulttool get test-results tests --path "$bundle" </dev/null >"$WORK/tree" && jq -rn '
      input | if has("testNodes") then .testNodes else error("no testNodes") end
      | .. | objects | select(.nodeType? == "Test Case")
      | select(any(.. | objects; .nodeType? == "Runtime Warning"))
      | .nodeIdentifier // error("a test with no nodeIdentifier")' "$WORK/tree" >"$WORK/tests" \
    && list "outside a test" "$OUTSIDE" <"$WORK/tree" >>"$WORK/runtime"; }
  then unread "the tests in $bundle"; continue; fi
  while IFS= read -r test; do
    xcrun xcresulttool get test-results test-details --path "$bundle" --test-id "$test" </dev/null \
      | list "$test" "$DETAILS" >"$WORK/found" \
      || { unread "the details of $test in $bundle"; continue; }
    [ -s "$WORK/found" ] || echo "$test: a runtime warning its details don't show" >"$WORK/found"
    cat "$WORK/found" >>"$WORK/runtime"
  done <"$WORK/tests"
done <"$WORK/bundles"
sort -u -o "$WORK/runtime" "$WORK/runtime"

sed 's/^/FAIL: /' "$WORK/compiler" "$WORK/runtime"
if [ -s "$WORK/unread" ]; then
  sed 's/^/check-apple-warnings: /' "$WORK/unread" >&2
  exit 2
fi
if [ -s "$WORK/compiler" ] || [ -s "$WORK/runtime" ]; then
  echo "$(grep -c '' "$WORK/compiler") compiler and $(grep -c '' "$WORK/runtime") runtime warnings. Fix each one: apple.md (Warnings) says how."
  exit 1
fi
echo "ok: no warnings"
