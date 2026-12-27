#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/templates/github/scripts/affected.sh. check-copies.sh compares a repo's copy with it.
# Reads the repo's target map, .github/targets.json, for the CI workflow's
# `changes` job (workflows/ci.yml). See any-tech.md in the engineering rules
# (CI): a pull request tests only the targets its change affects.
#
#   git -c core.quotePath=false diff --name-only --no-renames <base> HEAD | affected.sh
#       prints the targets the changed paths affect, as the JSON list the
#       workflow's matrix reads
#   affected.sh --all
#       prints every target (a push to the default branch)
#   git -c core.quotePath=false ls-files | affected.sh --check
#       exits 1 and names each tracked path the map doesn't cover, each entry
#       in `paths` or `shared` that no tracked path matches, and a generated
#       .github/labeler.yml that the map has moved on from
#   affected.sh --labeler
#       prints .github/labeler.yml for the map: one label per target, plus ci
#   --map FILE
#       reads another map (default: targets.json in the folder above this one)
#
# The map is the one place a repo names its targets. A target is an app,
# service, package or platform build with its own build and tests:
#
#   { "targets": [
#       { "name": "web",
#         "paths": ["web/", "packages/ui/"],
#         "runs-on": "ubuntu-latest",
#         "test": "scripts/test-web.sh",
#         "dead-code": "scripts/dead-code-web.sh" } ],
#     "shared": ["api/"],
#     "ignored": ["design/"] }
#
#   name       the job's name and the pull request label; not ci or changes
#   paths      what the target builds from: its own folders, the shared code
#              it depends on and, so its dead code check sees a last use
#              removed, the code that uses it
#   runs-on    the runner, a label or a list of labels
#   test       one command that sets up, builds and tests the target
#   dead-code  one command that fails on dead code in it (a required rule)
#   shared     paths every target builds from, such as an API schema
#   ignored    paths that run nothing, such as design files
#
# A path entry is a folder ending in / (everything under it), a whole path, or
# *suffix (any path ending in it, such as *.png). Paths are from the repo's
# top folder. A changed path is read in this order:
#   1. in `ignored`: runs nothing
#   2. in a target's `paths`: that target, and every other that names it;
#      in `shared`: every target
#   3. *.md, or under docs/: runs nothing
#   4. under .github/ or scripts/, a file in the top folder, or under a top
#      folder whose name starts with a dot: every target
#   5. anything else is unmapped. A changed one runs every target, so a
#      missed dependency costs runner time, not a broken merge. --check fails
#      on a tracked one, so a new app or package can't sit where no target
#      tests it.
# --check also fails on a build manifest (package.json, go.mod, Package.swift
# and the like) that only rule 3 or 4 covers, because it marks an app or a
# package: a documentation site under docs/, or a module in the top folder. Name
# it in the target that builds it, or in `shared` when every target does. Loose
# code under rules 3 and 4, with no manifest, still passes: review covers it.
# While the map has no target, "every target" tests nothing. So --check then
# also fails on a file in the top folder or under scripts/, other than *.md, a
# name starting with a dot, and LICENSE, COPYING or NOTICE (with or without an
# extension). Add the first target, or list the file in `ignored`.
#
# Give git's output unquoted: git -c core.quotePath=false. A path git still
# quotes (one with a tab, a newline, a quote or a backslash in its name)
# reads as unmapped.
#
# Needs bash 3.2 or later, jq and awk. Exits 0, 1 when --check fails or the
# map is wrong, 2 when it can't run.

set -u

usage() {
  echo "Usage: affected.sh [--map FILE] [--all | --check | --labeler] (paths on stdin, one per line)" >&2
  exit 2
}

HERE=$(cd "$(dirname "$0")" && pwd)
MAP="$(dirname "$HERE")/targets.json"
MODE=affected
TAB=$(printf '\t')
while [ $# -gt 0 ]; do
  case "$1" in
    --all) MODE=all ;;
    --check) MODE=check ;;
    --labeler) MODE=labeler ;;
    --map)
      [ $# -ge 2 ] || usage
      MAP=$2
      shift
      ;;
    *) usage ;;
  esac
  shift
done

command -v jq >/dev/null 2>&1 || { echo "affected: jq isn't installed" >&2; exit 2; }
[ -f "$MAP" ] || { echo "affected: no target map at $MAP" >&2; exit 2; }
jq -e . "$MAP" >/dev/null 2>&1 || { echo "affected: $MAP isn't valid JSON" >&2; exit 1; }

# What is wrong with the map, one line each. Every `if` has its `else`, so jq
# 1.5 and 1.6 read it too.
PROBLEMS=$(jq -r '
  def is_path:
    type == "string" and length > 0
    and (test("[\\t\\n\\r]") | not)
    and (startswith("/") or startswith("./") or test("(^|/)\\.\\.(/|$)") | not)
    and (.[1:] | test("[*?\\[\\]{}]") | not)
    and (startswith("?") or startswith("[") or startswith("{") | not)
    and . != "*";
  def is_paths: type == "array" and all(.[]; is_path);
  def is_command: type == "string" and (test("[^[:space:]]"));
  def is_runner:
    (type == "string" and length > 0)
    or (type == "array" and length > 0 and all(.[]; type == "string" and length > 0));
  if type != "object" then "the map must be an object with a \"targets\" list"
  else
    (keys - ["targets", "shared", "ignored"] | .[] | "unknown key \"\(.)\""),
    (if (.targets | type) != "array" then "\"targets\" must be a list" else empty end),
    (("shared", "ignored") as $k
      | if has($k) and (.[$k] | is_paths | not)
        then "\"\($k)\" must be a list of paths: a folder ending in /, a whole path, or *suffix"
        else empty end),
    ((if (.targets | type) == "array" then .targets else [] end) as $t
      | ($t | to_entries[]
          | "target \(.key + 1)" as $where
          | .value
          | if type != "object" then "\($where) must be an object"
            else
              (if (.name | type) != "string" or (.name | test("^[A-Za-z0-9][A-Za-z0-9._-]*$") | not)
                then "\($where): \"name\" must be letters, digits, dots, underscores and hyphens"
                elif (.name | ascii_downcase) as $n | $n == "ci" or $n == "changes"
                then "\($where): \"name\" is \(.name), which a job of the workflow already uses"
                else empty end),
              (if (has("paths") | not) or (.paths | length) == 0 or (.paths | is_paths | not)
                then "\($where): \"paths\" must be a list of paths: a folder ending in /, a whole path, or *suffix"
                else empty end),
              (if (has("runs-on") | not) or (."runs-on" | is_runner | not)
                then "\($where): \"runs-on\" must be a runner label or a list of them"
                else empty end),
              (("test", "dead-code") as $k
                | if (has($k) | not) or (.[$k] | is_command | not)
                  then "\($where): \"\($k)\" must be a command"
                  else empty end),
              (keys - ["name", "paths", "runs-on", "test", "dead-code"] | .[] | "\($where): unknown key \"\(.)\"")
            end),
        # GitHub matches label names without regard to case.
        ($t | map(select(type == "object") | .name | select(type == "string")) | group_by(ascii_downcase)[]
          | select(length > 1) | "two targets are named \(.[0])"))
  end' "$MAP") || { echo "affected: couldn't read $MAP" >&2; exit 2; }
if [ -n "$PROBLEMS" ]; then
  printf '%s\n' "$PROBLEMS" | while IFS= read -r problem; do echo "affected: $MAP: $problem" >&2; done
  exit 1
fi

# The targets to run, as the matrix reads them: every key but paths.
matrix() { # matrix <JSON list of target indexes, or "all">
  jq -c --argjson pick "$1" '
    [.targets | to_entries[]
      | .key as $k
      | select($pick == "all" or any($pick[]; . == $k))
      | .value | del(.paths)]' "$MAP"
}

labeler() {
  jq -r --arg q "'" '
    def glob:
      (if endswith("/") then . + "**" elif startswith("*") then "**/" + . else . end)
      | $q + gsub($q; $q + $q) + $q;
    def entry($name; $globs):
      "",
      "\($name):",
      "  - changed-files:",
      "      - any-glob-to-any-file: [\($globs | join(", "))]";
    "# Generated from .github/targets.json by .github/scripts/affected.sh --labeler.",
    "# Do not edit it. Change the map, then run:",
    "#   .github/scripts/affected.sh --labeler > .github/labeler.yml",
    "# CI fails while the two differ. To keep labels by hand, delete the first line;",
    "# CI then leaves this file alone.",
    "#",
    "# Labels each pull request with the targets it changes, plus ci for .github/.",
    "# Read by actions/labeler from workflows/pr-labels.yml, as it is on the default",
    "# branch. Every label here must exist in the repo before the labeler runs: its",
    "# token cannot create one. See github.md in the engineering rules (Pull request",
    "# labels).",
    entry("ci"; [".github/**" | $q + . + $q]),
    (.targets[] | entry(.name; [.paths[] | glob]))' "$MAP"
}

case "$MODE" in
  all)
    matrix '"all"'
    exit 0
    ;;
  labeler)
    labeler
    exit 0
    ;;
esac

# One line per path entry: its kind (I ignored, S shared, T a target's), the
# target's index, and the entry.
ENTRIES=$(jq -r '
  ((.ignored // [])[] | "I\t\t\(.)"),
  ((.shared // [])[] | "S\t\t\(.)"),
  (.targets | to_entries[] | .key as $i | .value.paths[] | "T\t\($i)\t\(.)")' "$MAP")

# Reads the entries, then the paths on stdin. Prints "T <index>" for each
# target a path affects, "ALL" when one affects every target, "U <path>" for
# each unmapped path and, for --check, "E <index> <entry>" for each entry no
# path matches (the index is empty for a shared one).
READING=$(
  {
    printf '%s\n' "$ENTRIES"
    echo "---"
    cat
  } | awk -v check="$([ "$MODE" = check ] && echo 1)" -v targets="$(jq '.targets | length' "$MAP")" '
    BEGIN {
      FS = "\t"; n = 0; paths = 0
      manifest = "(^|/)(package[.]json|go[.]mod|(Package|Project)[.]swift|Cargo[.]toml|pyproject[.]toml|setup[.]py|build[.]gradle([.]kts)?|pom[.]xml|Gemfile|composer[.]json|mix[.]exs|CMakeLists[.]txt|[^/]+[.](cs|fs|vb)proj)$"
    }
    function under(f, e,   len, tail) {
      len = length(e)
      if (substr(e, len, 1) == "/") return substr(f, 1, len) == e
      if (substr(e, 1, 1) == "*") {
        tail = substr(e, 2)
        return length(f) >= length(tail) && substr(f, length(f) - length(tail) + 1) == tail
      }
      return f == e
    }
    !paths && $0 == "---" { paths = 1; next }
    !paths { if ($0 != "") { kind[n] = $1; target[n] = $2; entry[n] = $3; n++ }; next }
    $0 == "" { next }
    {
      f = $0; hit = 0
      if (check) for (i = 0; i < n; i++) if (!used[i] && under(f, entry[i])) used[i] = 1
      for (i = 0; i < n; i++) if (kind[i] == "I" && under(f, entry[i])) { hit = 1; break }
      if (hit) next
      for (i = 0; i < n; i++) {
        if (kind[i] == "I" || !under(f, entry[i])) continue
        hit = 1
        if (kind[i] == "S") all = 1
        else if (!(target[i] in seen)) { seen[target[i]] = 1; print "T " target[i] }
      }
      if (hit) next
      if (check && f ~ manifest) { print "U " f; next }
      if (f ~ /\.md$/ || substr(f, 1, 5) == "docs/") next
      if (check && targets == 0 && substr(f, 1, 1) != "." && f !~ /^(LICENSE|COPYING|NOTICE)(\.[a-z]+)?$/) { print "U " f; next }
      if (index(f, "/") == 0 || substr(f, 1, 1) == "." || substr(f, 1, 8) == "scripts/") { all = 1; next }
      print "U " f
    }
    END {
      if (all) print "ALL"
      if (check) for (i = 0; i < n; i++) if (kind[i] != "I" && !used[i]) print "E " target[i] "\t" entry[i]
    }'
) || { echo "affected: couldn't read the paths" >&2; exit 2; }

UNMAPPED=$(printf '%s\n' "$READING" | sed -n 's/^U //p')

if [ "$MODE" = check ]; then
  FAILED=0
  if [ -n "$UNMAPPED" ]; then
    FAILED=1
    echo "affected: these paths are in no target's paths, and not in shared or ignored, in $MAP:" >&2
    # The top two folders of each, so a new app's thousand files are one line.
    printf '%s\n' "$UNMAPPED" | awk -F/ '
      { key = (NF > 2) ? $1 "/" $2 "/" : (NF == 2) ? $1 "/" : $1; if (!(key in count)) order[++m] = key; count[key]++ }
      END { for (i = 1; i <= m; i++) printf "  %s (%d %s)\n", order[i], count[order[i]], (count[order[i]] == 1 ? "file" : "files") }' >&2
    echo "affected: add each one to the target that builds from it, to shared when every target does, or to a new target with its test and dead-code commands." >&2
  fi
  UNUSED=$(printf '%s\n' "$READING" | sed -n 's/^E //p')
  if [ -n "$UNUSED" ]; then
    FAILED=1
    echo "affected: these entries in $MAP match no tracked file:" >&2
    printf '%s\n' "$UNUSED" | while IFS= read -r line; do
      where=${line%%"$TAB"*}
      if [ -n "$where" ]; then where=$(jq -r --argjson i "$where" '.targets[$i].name' "$MAP"); else where=shared; fi
      echo "  \"${line#*"$TAB"}\" in $where" >&2
    done
    echo "affected: a folder ends in /. Correct each entry, or remove it if its files are gone." >&2
  fi
  # An empty file is what a refused --labeler run leaves, not labels kept by hand.
  LABELS="$(dirname "$MAP")/labeler.yml"
  if [ -f "$LABELS" ] && { [ ! -s "$LABELS" ] || head -n 1 "$LABELS" | grep -q '^# Generated '; }; then
    if [ "$(labeler)" != "$(tr -d '\r' <"$LABELS")" ]; then
      FAILED=1
      echo "affected: $LABELS is behind $MAP. Run: .github/scripts/affected.sh --labeler > .github/labeler.yml" >&2
    fi
  fi
  [ "$FAILED" = 0 ] || exit 1
  echo "affected: every path is covered (targets: $(jq '.targets | length' "$MAP"))"
  exit 0
fi

if [ -n "$UNMAPPED" ] || printf '%s\n' "$READING" | grep -qx 'ALL'; then
  if [ -n "$UNMAPPED" ]; then
    echo "affected: an unmapped path runs every target: $(printf '%s\n' "$UNMAPPED" | head -n 1)" >&2
  fi
  matrix '"all"'
else
  PICK=$(printf '%s\n' "$READING" | sed -n 's/^T //p' | jq -s -c .)
  matrix "$PICK"
fi
