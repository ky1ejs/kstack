#!/usr/bin/env bash
# Tests for scripts/validate.sh's checks against a base: LOOP.md's list of
# answer-check defaults the plugin has had must hold the base's defaults and
# every value the base's list held. Each case copies this checkout (its working
# tree, with uncommitted changes) into a scratch repo, commits a base there,
# changes the head and runs the copy's validate.sh.
# Run from anywhere: scripts/tests/run.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
LOOP=plugins/agent-loop/skills/agent-loop/LOOP.md
GOAL=plugins/agent-loop/skills/agent-loop/GOAL.template.md
README=plugins/agent-loop/README.md

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

pass=0
fail=0
# expect <name> <actual> <wanted>
expect() {
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1)); echo "ok   $1"
  else
    fail=$((fail + 1)); echo "FAIL $1: got '$2', wanted '$3'"
    sed 's/^/     | /' "$T/out"
  fi
}
has() { if grep -Fq -- "$1" "$T/out"; then echo yes; else echo no; fi; }

# A copy of this checkout's files, made once and copied for each case.
mkdir "$T/src"
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard | while IFS= read -r -d '' f; do
  [ -e "$f" ] && printf '%s\0' "$f"
done | tar --null -T - -cf -) | tar -xf - -C "$T/src"

gitc() { git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }

# repo <name> [branch]: a fresh scratch repo at $T/<name> on <branch>
# (default main), with the copied files committed as its base. Sets R.
repo() {
  R="$T/$1"
  cp -R "$T/src" "$R"
  (cd "$R" && git init -q -b "${2:-main}" && git add -A && gitc commit -qm base)
}
# edit <file> <sed expression>: changes a file in $R in place, and fails the
# run if the expression matched nothing.
edit() {
  local before
  before=$(cat "$R/$1")
  sed -E "$2" "$R/$1" >"$R/$1.new" && mv "$R/$1.new" "$R/$1"
  if [ "$(cat "$R/$1")" = "$before" ]; then
    echo "FAIL setup: '$2' changed nothing in $1"; fail=$((fail + 1))
  fi
}
commit() { (cd "$R" && git add -A && gitc commit -qm "$1"); }
# validate [base-ref]: runs $R's validate.sh, keeps its output in $T/out and
# prints the exit code.
validate() {
  (cd "$R" && scripts/validate.sh "$@") >"$T/out" 2>&1
  echo $?
}
base_sha() { (cd "$R" && git rev-parse "${1:-HEAD}"); }

# 1. No change: passes against its own base.
repo same
expect "an unchanged head passes against its base" "$(validate "$(base_sha)")" 0

# 2. The base's decision default isn't in the head's list.
repo decision
edit "$GOAL" 's/(decision is open .*\*\*default:\*\* every )[0-9]+ minutes$/\17 minutes/'
commit "decision default 7"
b=$(base_sha)
edit "$GOAL" 's/(decision is open .*\*\*default:\*\* every )7 minutes$/\15 minutes/'
expect "a base default missing from the list fails" "$(validate "$b")" 1
expect "  and names it" "$(has 'should include every 7 minutes for the decision check')" yes

# 3. A head that drops a value the base's list held.
repo dropped
b=$(base_sha)
edit "$LOOP" 's/every 20 or 10 minutes for 8 hours/every 10 minutes for 8 hours/'
expect "a value dropped from the base's list fails" "$(validate "$b")" 1
expect "  and names it" "$(has 'should include every 20 minutes for 8 hours for the wait')" yes
git -C "$R" branch -q -m main trunk
expect "  and passes with no base to compare with" "$(validate)" 0
expect "  saying the base checks were skipped" "$(has 'no base ref given and no origin/main or main to compare with')" yes

# 4. With no base ref, it compares with where HEAD meets main.
repo nobase
gitc -C "$R" checkout -q -b topic
edit "$LOOP" 's/every 20 or 10 minutes for 8 hours/every 10 minutes for 8 hours/'
expect "no base ref compares with main's merge base" "$(validate)" 1
expect "  and says which base it used" "$(has "comparing with $(cd "$R" && git rev-parse --short main), where HEAD meets main")" yes
expect "  and names the dropped value" "$(has 'should include every 20 minutes for 8 hours for the wait')" yes

# 5. A wait default change. The head moves every file to 15 minutes for 2 hours.
change_wait() {
  edit "$GOAL" 's/(\*\*default:\*\* every )10 minutes, for 1 hour$/\115 minutes, for 2 hours/'
  edit "$LOOP" 's/every 10 minutes for 1 hour after the wait began/every 15 minutes for 2 hours after the wait began/'
  edit "$README" 's/every 10 minutes for 1 hour/every 15 minutes for 2 hours/g'
  edit "$README" 's/1-hour wait takes about 12 turns/2-hour wait takes about 24 turns/'
}
repo wait_kept
b=$(base_sha)
change_wait
edit "$LOOP" 's/or every 10 minutes for 1 hour, for the wait/or every 10 minutes for 1 hour, or every 15 minutes for 2 hours, for the wait/'
expect "a wait default change that keeps the outgoing pair passes" "$(validate "$b")" 0
repo wait_replaced
b=$(base_sha)
change_wait
edit "$LOOP" 's/or every 10 minutes for 1 hour, for the wait/or every 15 minutes for 2 hours, for the wait/'
expect "a wait default change that replaces the outgoing pair fails" "$(validate "$b")" 1
expect "  and names it" "$(has 'should include every 10 minutes for 1 hour for the wait')" yes
expect "  and nothing else" "$(grep -c '^error:' "$T/out")" 1

# 6. A base whose list can't be read is skipped with a note.
repo unreadable
edit "$LOOP" 's/ this plugin has had: / this plugin has used: /'
commit "reword the base's list"
b=$(base_sha)
edit "$LOOP" 's/ this plugin has used: / this plugin has had: /'
expect "an unreadable base list doesn't fail" "$(validate "$b")" 0
expect "  but says it was skipped" "$(has "can't read the list of defaults the plugin has had in $b's")" yes

# 7. A base ref that isn't a commit.
repo badref
expect "a base ref that isn't a commit fails" "$(validate no-such-ref)" 1

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
