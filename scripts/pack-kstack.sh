#!/usr/bin/env bash
# Packs the kstack command, which is the engineering plugin's folder, for a
# release: kstack-<version>.tar.gz with one folder, kstack, in it. It packs what
# is committed at HEAD, so the same commit gives the same bytes.
#
# Usage: scripts/pack-kstack.sh FOLDER. Prints the file's path. Needs git, gzip and jq.
set -euo pipefail
[ $# = 1 ] && [ -d "$1" ] || { echo "Usage: scripts/pack-kstack.sh FOLDER" >&2; exit 2; }
out=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."
version=$(git show HEAD:plugins/engineering/plugin.json | jq -er .version)
git archive --format=tar --prefix=kstack/ --mtime="$(git log -1 --format=%cI HEAD)" HEAD:plugins/engineering | gzip -n >"$out/kstack-$version.tar.gz"
echo "$out/kstack-$version.tar.gz"
