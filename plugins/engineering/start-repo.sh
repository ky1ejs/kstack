#!/usr/bin/env bash
# Installs the starter into a new repository, and nothing on GitHub.
# templates/starter.json lists its files: the `managed` ones are copied as they
# are, and the `owned` ones are the repo's own from then on. It records both in
# the repo's .github/kstack.json, which .github/scripts/kstack-check.sh reads.
set -euo pipefail
if [ "$#" -ne 1 ] || [ ! -d "$1" ]; then
  echo "Usage: $0 EXISTING_REPO_DIRECTORY" >&2
  exit 2
fi
command -v jq >/dev/null 2>&1 || { echo "start-repo: jq isn't installed" >&2; exit 2; }
plugin=$(cd "$(dirname "$0")" && pwd)
starter="$plugin/templates/starter.json"
cd -- "$1"
# An exclusive mkdir also refuses symlinks and concurrent installs.
mkdir .github
mkdir .github/workflows .github/scripts

managed='{}'
while IFS=$'\t' read -r path source; do
  cp "$plugin/$source" "$path"
  hash=$("$plugin/templates/github/scripts/kstack-check.sh" --hash "$path")
  managed=$(jq -c --arg p "$path" --arg s "plugins/engineering/$source" --arg h "$hash" '.[$p] = {source: $s, hash: $h}' <<<"$managed")
done < <(jq -r '.managed | to_entries[] | "\(.key)\t\(.value)"' "$starter")

cp "$plugin/templates/github/targets.json" .github/targets.json
# The labels come from the target map, so the two can't drift apart.
.github/scripts/affected.sh --labeler > .github/labeler.yml
# The Actions entry alone, with no Source: line, since the repo adds its own
# entries. The awk drops the blank line the example's removal leaves at the end.
sed -e '/^# Source: /d' -e '/^# the example/d' -e 's/, like the npm example below, and delete/./' -e '/^  # Example: one entry per package manager/,$d' "$plugin/templates/github/dependabot.yml" \
  | awk '/^$/ { blank = blank "\n"; next } { printf "%s%s\n", blank, $0; blank = "" }' > .github/dependabot.yml
for f in AGENTS.md README.md; do
  # -L too: a dangling link isn't -e, and cp would write through it.
  if [ -e "$f" ] || [ -L "$f" ]; then echo "Kept your $f."; else cp "$plugin/templates/starter/$f" "$f"; fi
done

# The numbered decision records an existing repo has keep their names. One over
# 1999 is a date written another way.
numbered=$({ find docs/decisions -name '[0-9][0-9][0-9][0-9]-*.md' 2>/dev/null || true; } \
  | sed -nE -e '/^docs\/decisions\/[0-9]{4}-[0-9]{2}-[0-9]{2}[-.]/d' -e 's#^docs/decisions/([01][0-9]{3})-[^/]*$#\1#p' | sort -n | tail -n 1 | sed 's/^0*//')
jq -n --argjson n "${numbered:-0}" --arg v "$(jq -r .version "$plugin/plugin.json")" --argjson m "$managed" --slurpfile s "$starter" \
  '{versions: {engineering: $v}, managed: $m, owned: ($s[0].owned | keys)}
    + if $n > 0 then {"numbered-records": $n} else {} end' > .github/kstack.json

echo 'Starter installed for main. Commit it, then run .github/scripts/kstack-check.sh.'
echo "The rest of the steps, each with its check: $plugin/templates/starter/README.md"
