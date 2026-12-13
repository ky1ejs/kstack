#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/check-copies.sh. check-copies.sh compares a repo's copy with it.
# Compares each file a repo copied from the engineering plugin with the
# plugin's current version on main, so a copy that has fallen behind is seen.
# A copied file names its source on a "Source:" line in its first five lines,
# a raw.githubusercontent.com address under ky1ejs/kstack. Files with no such
# line, such as a repo's own checks, are left alone.
#
# Usage: check-copies.sh [folder in the repo]   (default: the current folder).
# Exits 0 when every copy matches its source, 1 when any differs, 2 when a
# source can't be read or the folder isn't in a git checkout. Needs git and
# curl. A copy the repo edited on purpose, such as review-gate.cjs with its
# MERGE_METHOD set, shows as differing: read the diff it prints the command for.
#
# Not for a required CI check: a new plugin version would then fail every pull
# request. Run it when you update the plugin, or on a schedule that reports.

set -u

DIR=${1:-.}
top=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) || {
  echo "check-copies: $DIR isn't in a git checkout" >&2
  exit 2
}
# CHECK_COPIES_FETCH names a command that prints a URL's body, for tests.
fetch() {
  if [ -n "${CHECK_COPIES_FETCH:-}" ]; then "$CHECK_COPIES_FETCH" "$1"; else curl -fsSL "$1"; fi
}

tmp=$(mktemp) || exit 2
trap 'rm -f "$tmp"' EXIT
status=0
found=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  url=$(head -n 5 "$top/$f" | grep -oE 'Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/[^[:space:]]*[^[:space:].]' | head -n 1 | sed 's/^Source: //')
  [ -n "$url" ] || continue
  found=1
  if ! fetch "$url" >"$tmp" 2>/dev/null; then
    echo "can't read: $f (source $url)"
    status=2
    continue
  fi
  if cmp -s "$tmp" "$top/$f"; then
    echo "current: $f"
  else
    n=$(diff "$tmp" "$top/$f" | grep -c '^[<>]')
    echo "differs: $f ($n lines; see them with: curl -fsSL $url | diff - $f)"
    [ "$status" = 2 ] || status=1
  fi
done <<FILES_EOF
$(git -C "$top" grep --untracked -l -E 'Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/' 2>/dev/null)
FILES_EOF

[ "$found" = 1 ] || echo "No copied files found."
exit "$status"
