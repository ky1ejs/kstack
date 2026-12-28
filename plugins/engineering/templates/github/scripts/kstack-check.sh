#!/usr/bin/env bash
# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/templates/github/scripts/kstack-check.sh. check-copies.sh compares a repo's copy with it.
# Checks the files of a repo made from kstack's starter. CI runs it on every
# pull request (workflows/ci.yml), and so does a person or agent before a push.
#
#   kstack-check.sh              prints ok: or failed: for each rule below
#   kstack-check.sh --hash FILE  prints the hash kstack.json records for a file
#   kstack-check.sh --list FILE  checks that a kstack.json is written right, and
#                                nothing else
#
# .github/kstack.json says who owns which file:
#
#   { "versions": { "engineering": "0.22.0" },
#     "managed": {
#       ".github/workflows/ci.yml": {
#         "source": "plugins/engineering/templates/affected-ci.yml",
#         "hash": "<git hash of the file as kstack installed it>" } },
#     "owned": [".github/targets.json"] }
#
#   versions  the kstack plugin versions the managed files came from
#   managed   files kstack owns and an update replaces. Don't edit one here
#   owned     files the starter made that are the repo's own. An update leaves
#             them alone. To edit a managed file, move its path here first
#   numbered-records  optional: the highest number of the decision records the
#             repo had before it dated them. Those keep their names
#
# A file in neither list is the repo's own. The rules:
#   - every managed file is as kstack installed it. Action pins and line
#     endings don't count: Dependabot moves the pins
#   - every file that names kstack on a Source: line is in one of the lists
#   - the target map covers every file, and the labels match it (affected.sh)
#   - the repo has its own README once it has a target
#   - AGENTS.md points at the engineering rules
#   - decision records are named docs/decisions/YYYY-MM-DD-title.md
#   - dependabot.yml has an entry for each package manager with a lockfile
#     outside the map's `ignored` paths, unless the repo uses Renovate. It
#     doesn't compare the entry's directory
#
# Reads files only, never the network. Needs bash 3.2 or later, git, jq and
# awk. Exits 0, 1 when a rule fails, 2 when it can't run.

set -u

die() { echo "kstack-check: $1" >&2; exit 2; }
command -v git >/dev/null 2>&1 || die "git isn't installed"

# The hash of a file with its action pins, their version comments and carriage
# returns taken out.
hash_of() {
  tr -d '\r' <"$1" \
    | sed -E 's/@[0-9a-f]{40}( # v[0-9][^[:space:]]*)?/@<pin>/g' \
    | git hash-object --stdin
}
case "$#:${1:-}" in
  0:) ;;
  2:--hash) [ -f "$2" ] || die "no file $2"; hash_of "$2"; exit ;;
  2:--list) ;;
  *) echo "Usage: kstack-check.sh [--hash FILE | --list FILE]" >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || die "jq isn't installed"

LOCK=.github/kstack.json
if [ $# = 2 ]; then
  LOCK=$2
else
  HERE=$(cd "$(dirname "$0")" && pwd)
  cd "$HERE/../.." || exit 2
  git rev-parse --git-dir >/dev/null 2>&1 || die "$PWD isn't in a git checkout"
fi
[ -f "$LOCK" ] || die "no $LOCK"

FAILED=0
ok() { echo "ok: $1"; }
failed() { # failed <rule> [<what to do>]...
  echo "failed: $1"
  shift
  [ $# = 0 ] || printf '  %s\n' "$@"
  FAILED=1
}

# What is wrong with kstack.json, one line each. Every `if` has its `else`, so
# jq 1.5 and 1.6 read it too.
PROBLEMS=$(jq -r '
  def is_path: type == "string" and length > 0 and (test("[\\t\\n\\r]|(^|/)(\\.(\\.|git)?)?(/|$)"; "i") | not);
  if type != "object" then "it must be an object"
  else
    (keys - ["versions", "managed", "owned", "numbered-records"] | .[] | "unknown key \"\(.)\""),
    (if (.versions | type) == "object" and (.versions | length) > 0 and all(.versions[]; type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))
      then empty else "\"versions\" must give each plugin a version, such as \"0.22.0\"" end),
    (if (.managed | type) != "object" then "\"managed\" must be an object"
      else (.managed | to_entries[]
        | if (.key | is_path) and (.value | type) == "object" and (.value | keys) == ["hash", "source"]
            and (.value.source | is_path) and (.value.hash | type == "string" and test("^[0-9a-f]{40}$"))
          then empty else "\"\(.key)\" in \"managed\" must be a path with a source and a hash" end) end),
    (if .["numbered-records"] // 0 | type == "number" and . >= 0 and . == floor then empty else "\"numbered-records\" must be a whole number" end),
    (if (.owned | type) != "array" or (.owned | all(.[]; is_path) | not) then "\"owned\" must be a list of paths"
      elif (.managed | type) == "object" then (.managed as $m | .owned[] | . as $p | if $m | has($p) then "\"\(.)\" is in both \"managed\" and \"owned\"" else empty end)
      else empty end)
  end' "$LOCK" 2>/dev/null) || die "$LOCK isn't valid JSON"
if [ -n "$PROBLEMS" ]; then
  printf '%s\n' "$PROBLEMS" | while IFS= read -r p; do echo "kstack-check: $LOCK: $p" >&2; done
  exit 1
fi
[ $# = 0 ] || exit 0

# Every managed file is as kstack installed it.
edited=0
while IFS="$(printf '\t')" read -r path want; do
  [ -n "$path" ] || continue
  if [ ! -f "$path" ]; then
    edited=1
    failed "$path is missing, and kstack owns it" "Restore it, or move its path to \"owned\" in $LOCK so kstack leaves it out."
  elif [ "$(hash_of "$path")" != "$want" ]; then
    edited=1
    failed "$path was edited here, and kstack owns it" "Undo the edit, or move its path to \"owned\" in $LOCK; kstack then stops updating it. To take a newer version from kstack, run kstack update."
  fi
done <<EOF
$(jq -r '.managed | to_entries[] | "\(.key)\t\(.value.hash)"' "$LOCK")
EOF
[ "$edited" = 1 ] || ok "kstack's files are as installed (engineering $(jq -r '.versions.engineering // "not installed"' "$LOCK"))"

# Every file git tracks, or would.
FILES=$(git -c core.quotePath=false ls-files --cached --others --exclude-standard | sort -u)

# A copy from kstack that is in neither list would get no update and no check.
stray=$(
  git -c core.quotePath=false grep --untracked -lE 'Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/' 2>/dev/null \
    | while IFS= read -r f; do
        head -n 5 "$f" | grep -qE 'Source: https://raw\.githubusercontent\.com/ky1ejs/kstack/' || continue
        jq -e --arg p "$f" '(.managed | has($p)) or any(.owned[]; . == $p)' "$LOCK" >/dev/null || echo "$f"
      done
)
if [ -z "$stray" ]; then
  ok "every copy from kstack is listed"
else
  while IFS= read -r f; do
    failed "$f names kstack as its source, and $LOCK doesn't list it" "Add its path to \"owned\", or remove its Source: line."
  done <<EOF
$stray
EOF
fi

# The target map and the labels.
if [ -x .github/scripts/affected.sh ]; then
  if out=$(printf '%s\n' "$FILES" | .github/scripts/affected.sh --check 2>&1); then
    ok "${out#affected: }"
  else
    failed "the target map"
    printf '%s\n' "$out" | sed 's/^/  /'
  fi
else
  failed ".github/scripts/affected.sh isn't there to run"
fi

# The template's own README, once there is something else to say.
if [ -f README.md ] && [ "$(head -n 1 README.md | tr -d '\r')" = "# kstack repository template" ]; then
  if [ "$(jq '.targets | length' .github/targets.json 2>/dev/null)" = 0 ]; then
    ok "README.md is the template's until the first target"
  else
    failed "README.md is still the template's" "Replace it with this repo's own."
  fi
elif [ -f README.md ]; then
  ok "README.md is the repo's own"
else
  failed "no README.md"
fi

if grep -qE '^[[:space:]]*[-*] Engineering rules:' AGENTS.md 2>/dev/null; then
  ok "AGENTS.md points at the engineering rules"
else
  failed "AGENTS.md has no \"Engineering rules:\" line" "Copy it from https://github.com/ky1ejs/kstack/blob/main/plugins/engineering/README.md#one-line-in-agentsmd"
fi

misnamed=$(printf '%s\n' "$FILES" | grep -E '^docs/decisions/.*\.md$' \
  | grep -vE '^docs/decisions/(README|[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])-[a-z0-9]+(-[a-z0-9]+)*)\.md$' \
  | awk -v n="$(jq '.["numbered-records"] // 0' "$LOCK")" '
      { f = $0; sub(/^docs\/decisions\//, "", f) }
      f ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9][-.]/ { print; next }
      f ~ /^[0-9][0-9][0-9][0-9]-[^\/]*$/ && substr(f, 1, 4) + 0 <= n { next }
      { print }')
if [ -z "$misnamed" ]; then
  ok "decision records are named by date and title"
else
  while IFS= read -r f; do
    failed "$f isn't named YYYY-MM-DD-title.md, in lower case with hyphens"
  done <<EOF
$misnamed
EOF
fi

# One Dependabot entry for each package manager whose lockfile is in the repo.
renovate=$(printf '%s\n' "$FILES" | grep -E '^((\.github/|\.gitlab/)?renovate\.json5?|\.renovaterc(\.json5?)?)$' | head -n 1)
lacking=$(printf '%s\n' "$FILES" | IGNORED=$(jq -r '.ignored // [] | .[]' .github/targets.json 2>/dev/null) awk -F/ '
  function ignored(p,  i, g) {
    for (i = 1; i <= n; i++) {
      g = ig[i]
      if (g == p || (g ~ /\/$/ && index(p, g) == 1)) return 1
      if (g ~ /^\*/ && length(p) >= length(g) - 1 && substr(p, length(p) - length(g) + 2) == substr(g, 2)) return 1
    }
    return 0
  }
  BEGIN {
    n = split(ENVIRON["IGNORED"], ig, "\n")
    e["package-lock.json"] = e["pnpm-lock.yaml"] = e["yarn.lock"] = "npm"
    e["bun.lock"] = "bun"; e["go.sum"] = "gomod"; e["Cargo.lock"] = "cargo"
    e["Gemfile.lock"] = "bundler"; e["Package.resolved"] = "swift"; e["uv.lock"] = "uv"
    e["poetry.lock"] = e["requirements.txt"] = "pip"; e["Dockerfile"] = "docker"
  }
  ($NF in e) && !(e[$NF] in seen) && !ignored($0) { seen[e[$NF]] = 1; print e[$NF] "\t" $0 }' \
  | while IFS="$(printf '\t')" read -r eco f; do
      grep -qE "^[[:space:]]*(-[[:space:]]+)?package-ecosystem:[[:space:]]*[\"']?${eco}[\"']?[[:space:]]*(#.*)?\$" .github/dependabot.yml 2>/dev/null \
        || echo "$f needs a package-ecosystem: $eco entry"
    done)
if [ -n "$renovate" ]; then
  ok "Renovate updates the dependencies ($renovate)"
elif [ -z "$lacking" ]; then
  ok "Dependabot has an entry for each package manager with a lockfile"
else
  while IFS= read -r l; do failed "in .github/dependabot.yml, $l"; done <<EOF
$lacking
EOF
fi

exit "$FAILED"
