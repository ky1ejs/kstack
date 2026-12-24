#!/usr/bin/env bash
# Install the GitHub starter into a new repository without touching any remote.
set -euo pipefail
if [ "$#" -ne 1 ] || [ ! -d "$1" ]; then
  echo "Usage: $0 EXISTING_REPO_DIRECTORY" >&2
  exit 2
fi
templates=$(cd "$(dirname "$0")/templates" && pwd)
cd -- "$1"
# An exclusive mkdir also refuses symlinks and concurrent installs.
mkdir .github
mkdir .github/workflows
cp "$templates/github/"{labeler.yml,pull_request_template.md,release.yml} .github/
cp "$templates/github/workflows/"{pr-events,pr-labels}.yml .github/workflows/
cp "$templates/affected-ci.yml" .github/workflows/ci.yml
sed -e '/^# the example/d' -e 's/, like the npm example below, and delete/./' -e '/^  # Example: one entry per package manager/,$d' "$templates/github/dependabot.yml" > .github/dependabot.yml

echo 'Starter installed for main. Add scripts/test-<target>.sh as you add backend/, ios/ or web/.'
echo 'Create labels backend, ios, web and ci before enabling PR labels. See skills/engineering/github-setup.md for settings and required checks.'
