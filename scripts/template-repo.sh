#!/usr/bin/env bash
# Holds kstack-repo-template to what start-repo.sh installs in an empty folder.
#
#   scripts/template-repo.sh --check PATH  exits 1 and prints the diff when the
#                                          checkout at PATH differs
#   scripts/template-repo.sh --write PATH  replaces its files with the starter's
#
# Action pins and the recorded plugin version don't count as a difference: the
# template's Dependabot moves the pins, and most versions change no starter
# file. --write keeps the pins the template has. Exits 2 when it can't run.
# Needs git, jq and what start-repo.sh needs.
set -euo pipefail
die() { echo "template-repo: $1" >&2; exit 2; }
[ $# = 2 ] || die "usage: scripts/template-repo.sh --check|--write PATH"
case "$1" in --check|--write) ;; *) die "unknown argument $1" ;; esac
kstack=$(cd "$(dirname "$0")/.." && pwd)
repo=$(git -C "$2" rev-parse --show-toplevel 2>/dev/null) || die "$2 isn't a git checkout"
[ "$repo" != "$kstack" ] || die "$2 is kstack itself"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/want" "$work/have"
"$kstack/plugins/engineering/start-repo.sh" "$work/want" >/dev/null || die "start-repo.sh failed"

# Both read or replace what is committed.
[ -z "$(git -C "$repo" status --porcelain)" ] || die "$repo has uncommitted changes. Commit them first."

if [ "$1" = --write ]; then
  grep -qx '# kstack repository template' "$repo/README.md" 2>/dev/null \
    || grep -qx '# kstack-repo-template' "$repo/README.md" 2>/dev/null || die "$repo isn't the template: its README.md says otherwise"
  cp -R "$repo/.github" "$work/old" 2>/dev/null || mkdir "$work/old"
  git -C "$repo" rm -rq --ignore-unmatch . >/dev/null
  cp -R "$work/want/." "$repo/"
  # Each workflow keeps the pin it had for an action.
  for f in "$work"/want/.github/workflows/*.yml; do
    old="$work/old/workflows/${f##*/}"
    [ -f "$old" ] || continue
    sed -nE 's/^.*uses:[[:space:]]*([^@[:space:]]+@[0-9a-f]{40}( # v[^[:space:]]*)?).*$/\1/p' "$old" >"$work/pins"
    awk 'FILENAME == ARGV[1] { split($0, a, "@"); pin[a[1]] = $0; next }
      match($0, /uses:[ \t]*[^@ \t]+@/) {
        action = substr($0, RSTART, RLENGTH - 1); sub(/^uses:[ \t]*/, "", action)
        if (action in pin) $0 = substr($0, 1, RSTART - 1) "uses: " pin[action]
      }
      { print }' "$work/pins" "$f" >"$repo/.github/workflows/${f##*/}"
  done
  echo "template-repo: wrote the starter to $repo. Read the diff, then commit it."
  exit 0
fi

# files <checkout> <tree> <folder>: writes the tree's files to the folder with
# no pins, and the mode and path of each to <folder>.modes. It reads the tree
# itself, so no .gitattributes line hides a file or changes one.
files() {
  git -C "$1" -c core.quotePath=false ls-tree -r --format='%(objectmode) %(path)' "$2" >"$3.modes"
  while read -r mode path; do
    mkdir -p "$(dirname "$3/$path")"
    if [ "$mode" = 160000 ]; then echo submodule >"$3/$path"; continue; fi
    git -C "$1" cat-file blob "$2:$path" | sed -E 's/@[0-9a-f]{40}( # v[^[:space:]]*)?/@<pin>/g' >"$3/$path"
  done <"$3.modes"
  if [ -f "$3/.github/kstack.json" ]; then
    sed -E 's/("engineering": )"[0-9.]+"/\1"<version>"/' "$3/.github/kstack.json" >"$work/lock" && mv "$work/lock" "$3/.github/kstack.json"
  fi
}
git init -q "$work/want"
git -C "$work/want" -c core.autocrlf=false -c core.fileMode=true add -Af
mkdir "$work/starter"
files "$repo" 'HEAD' "$work/have"
files "$work/want" "$(git -C "$work/want" write-tree)" "$work/starter"
if (cd "$work" && diff -u have.modes starter.modes && diff -ru have starter); then
  echo "template-repo: $repo matches the starter"
else
  echo "template-repo: $repo differs from the starter (- it has, + it should have). Run scripts/template-repo.sh --write on a clean checkout, and open a pull request there." >&2
  exit 1
fi
