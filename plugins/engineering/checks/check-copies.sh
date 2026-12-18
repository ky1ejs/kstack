#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/check-copies.sh. check-copies.sh compares a repo's copy with it.
# Compares each file a repo copied from the engineering plugin with the
# plugin's current version on main, so a copy that has fallen behind is seen.
# A copied file names its source on a "Source:" line in its first five lines:
# a raw.githubusercontent.com address on ky1ejs/kstack's main branch, under
# plugins/engineering. Files with no such line, such as a repo's own checks,
# are left alone. It also compares the "- Engineering rules:" line in the
# repo's AGENTS.md or CLAUDE.md files with the line the plugin's README gives.
#
# Usage: check-copies.sh [folder in the repo]   (default: the current folder).
# Exits 0 when every copy matches its source, 1 when any differs, 2 when a
# source can't be read, a Source: line isn't a plain address on kstack's main,
# or the folder isn't in a git checkout. Needs git, curl, tr, sed, awk, diff
# and cmp.
# Action pins and line endings (a copy checked out with CRLF) are ignored. A
# copy the repo edited on purpose, such as review-gate.cjs with its
# MERGE_METHOD set, pr-events.yml with another default branch, or labeler.yml
# and dependabot.yml with the repo's own entries, shows as differing: read the
# diff it prints under it, which leaves out pins and line endings too. Paths
# are from the repo's top folder.
#
# Not for a required CI check: a new plugin version would then fail every pull
# request. Run it when you update the plugin, or on a schedule that reports.

set -u

BASE='https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/'
# The only addresses a Source: line may hold. Anything else, such as another
# branch, a commit, a fork, "..", a fragment or a shell character, is refused,
# so a copy can't name other content as its source and the printed command
# can't run anything but curl and diff.
SOURCE_RE='^https://raw\.githubusercontent\.com/ky1ejs/kstack/main/plugins/engineering/[A-Za-z0-9_-][A-Za-z0-9._/-]*$'

DIR=${1:-.}
top=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) || {
  echo "check-copies: $DIR isn't in a git checkout" >&2
  exit 2
}
# CHECK_COPIES_FETCH names a command that prints a URL's body, for tests.
fetch() {
  if [ -n "${CHECK_COPIES_FETCH:-}" ]; then "$CHECK_COPIES_FETCH" "$1"; else curl -fsSL --max-time 30 "$1"; fi
}

tmp=$(mktemp) || exit 2
a=$(mktemp) || exit 2
b=$(mktemp) || exit 2
trap 'rm -f "$tmp" "$a" "$b"' EXIT
# The setup docs have a repo pin each action to a full commit SHA, and
# Dependabot then moves the pin and its version comment. Both sides are
# compared with pins read as "@<commit sha> # v", so a pin alone isn't a
# difference, and with carriage returns dropped, so a CRLF checkout isn't
# either.
unpin() { tr -d '\r' <"$1" | sed -E 's/@[0-9a-f]{40}/@<commit sha>/g; s/(@<commit sha>) # v[0-9][^[:space:]]*/\1 # v/g'; }
status=0
found=0
worse() { [ "$status" = 2 ] || status=$1; }

while IFS= read -r -d '' f; do
  [ -n "$f" ] || continue
  # The address is the whole word after "Source:", less the sentence's full
  # stop, so nothing after it can ride along.
  word=$(head -n 5 "$top/$f" | grep -oE 'Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/[^[:space:]]*' | head -n 1)
  [ -n "$word" ] || continue
  found=1
  url=${word#Source: }
  while :; do case "$url" in *.) url=${url%.} ;; *) break ;; esac; done
  bad=0
  printf '%s\n' "$url" | grep -Eq "$SOURCE_RE" || bad=1
  case "$url" in *..*) bad=1 ;; esac
  if [ "$bad" = 1 ]; then
    printf 'bad source: %q (its Source: line must be a plain address under %s)\n' "$f" "$BASE"
    status=2
    continue
  fi
  if ! fetch "$url" >"$tmp" 2>/dev/null; then
    printf "can't read: %q (source %s)\n" "$f" "$url"
    status=2
    continue
  fi
  unpin "$tmp" >"$a"; unpin "$top/$f" >"$b"
  if cmp -s "$a" "$b"; then
    printf 'current: %q\n' "$f"
  else
    added=$(diff "$a" "$b" | grep -c '^>')
    removed=$(diff "$a" "$b" | grep -c '^<')
    # The diff of the two sides as compared, so the lines it shows are the
    # ones counted: a pin or a line ending never shows as a change.
    printf 'differs: %q (-%s +%s lines, pins and line endings ignored; source %s)\n' \
      "$f" "$removed" "$added" "$url"
    diff -u "$a" "$b" | SRC=$url COPY=$(printf '%q' "$f") awk '
      NR == 1 && /^--- / { print "    --- " ENVIRON["SRC"]; next }
      NR == 2 && /^\+\+\+ / { print "    +++ " ENVIRON["COPY"]; next }
      { print "    " $0 }'
    worse 1
  fi
done < <(git -C "$top" grep -z --untracked -l -E 'Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/' 2>/dev/null)

# The line a repo's agent guidance carries to send sessions to the rules. An
# old copy names an older list of tasks, so sessions doing the rest miss them.
readme="${BASE}README.md"
want=""
while IFS= read -r -d '' f; do
  [ -n "$f" ] && [ -f "$top/$f" ] || continue
  have=$(grep -E '^[[:space:]]*[-*] Engineering rules:' "$top/$f" | head -n 1)
  [ -n "$have" ] || continue
  found=1
  if [ -z "$want" ]; then
    if fetch "$readme" >"$tmp" 2>/dev/null; then
      want=$(grep -E '^- Engineering rules:' "$tmp" | head -n 1)
    fi
    if [ -z "$want" ]; then
      printf "can't read: the Engineering rules line for %q (source %s)\n" "$f" "$readme"
      status=2
      continue
    fi
  fi
  if [ "$(printf '%s' "$have" | sed -E 's/^[[:space:]]*[-*] /- /; s/[[:space:]]+$//')" = "$want" ]; then
    printf 'current: %q (Engineering rules line)\n' "$f"
  else
    printf 'differs: %q (Engineering rules line; replace it with the one in %s)\n' "$f" "$readme"
    worse 1
  fi
done < <(git -C "$top" ls-files -z --cached --others --exclude-standard -- AGENTS.md CLAUDE.md '*/AGENTS.md' '*/CLAUDE.md' 2>/dev/null)

[ "$found" = 1 ] || echo "No copied files found."
exit "$status"
