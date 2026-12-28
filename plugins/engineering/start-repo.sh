#!/usr/bin/env bash
# Install the GitHub starter into a new repository without touching any remote.
set -euo pipefail
if [ "$#" -ne 1 ] || [ ! -d "$1" ]; then
  echo "Usage: $0 EXISTING_REPO_DIRECTORY" >&2
  exit 2
fi
# affected.sh reads the target map with jq, here and in CI.
command -v jq >/dev/null 2>&1 || { echo "start-repo: jq isn't installed" >&2; exit 2; }
templates=$(cd "$(dirname "$0")/templates" && pwd)
cd -- "$1"
# An exclusive mkdir also refuses symlinks and concurrent installs.
mkdir .github
mkdir .github/workflows .github/scripts
cp "$templates/github/"{pull_request_template.md,release.yml,targets.json} .github/
cp "$templates/github/scripts/affected.sh" .github/scripts/
cp "$templates/github/workflows/"{pr-events,pr-labels}.yml .github/workflows/
cp "$templates/affected-ci.yml" .github/workflows/ci.yml
# The labels come from the target map, so the two can't drift apart.
.github/scripts/affected.sh --labeler > .github/labeler.yml
# The Actions entry alone. The awk drops the blank line the example's removal leaves at the end.
sed -e '/^# the example/d' -e 's/, like the npm example below, and delete/./' -e '/^  # Example: one entry per package manager/,$d' "$templates/github/dependabot.yml" \
  | awk '/^$/ { blank = blank "\n"; next } { printf "%s%s\n", blank, $0; blank = "" }' > .github/dependabot.yml

echo 'Starter installed for main. It names no target: add each one to .github/targets.json with its paths, runner, test command and dead-code command.'
echo 'Create the labels ci, breaking-change and ignore-for-release, and one per target, before the first pull request. See skills/engineering/github-setup.md for settings and required checks.'
