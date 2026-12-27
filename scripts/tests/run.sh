#!/usr/bin/env bash
# Tests for scripts/validate.sh's decision record names and its checks against a
# base: LOOP.md's list of answer-check defaults the plugin has had must hold the
# base's defaults and every value the base's list held. Each case copies this checkout (its working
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

# The cases read the current defaults and LOOP.md's list from the copied files
# and move to values the list doesn't hold, so a correct default change elsewhere
# in the repo doesn't break their fixtures.
src_text() { cat "$T/src/$1"; }
D=$(src_text "$GOAL" | sed -nE 's/^- How often to check for answers while any decision is open .*\*\*default:\*\* every ([0-9]+) minutes$/\1/p')
WAIT=$(src_text "$GOAL" | sed -nE 's/^- How often, and for how long, to keep checking once the run waits only on the human.*\*\*default:\*\* every ([0-9]+) minutes, for ([0-9]+) hours?$/\1:\2/p')
LIST=$(src_text "$LOOP" | sed -nE 's/.* has had: (every .* minutes for the decision check, every .*) for the wait\. .*/\1/p')
if [ -z "$D" ] || [ -z "$WAIT" ] || [ -z "$LIST" ]; then
  echo "FAIL setup: can't read the answer-check defaults in $GOAL or the list of defaults the plugin has had in $LOOP"
  exit 1
fi
hours_text() { if [ "$1" = 1 ]; then echo "1 hour"; else echo "$1 hours"; fi; }
# LOOP.md's list as "<decision minutes>..." and "<minutes>:<hours>...".
DECISIONS=$(printf '%s\n' "${LIST%% minutes for the decision check, *}" | sed 's/^every //; s/ or / /g')
PAIRS=
rest=${LIST#* minutes for the decision check, }
rest=${rest%,}
rest=${rest//, or every /|every }
while [ -n "$rest" ]; do
  group=${rest%%|*}
  case "$rest" in *"|"*) rest=${rest#*|} ;; *) rest= ;; esac
  h=$(printf '%s\n' "$group" | sed -nE 's/.* for ([0-9]+) hours?$/\1/p')
  for m in $(printf '%s\n' "$group" | sed -nE 's/^every (.*) minutes for .*/\1/p' | sed 's/ or / /g'); do
    PAIRS="$PAIRS $m:$h"
  done
done
# A number above every number in the list, so neither the decision value nor
# the wait pair built from it is one the plugin has had.
NEW=$(( $(printf '%s\n' "$LIST" | grep -oE '[0-9]+' | sort -n | tail -1) + 1 ))
NEW_WAIT="$NEW:2"

# set_list <decisions> <pairs>: rewrites the head's list in $R's LOOP.md.
set_list() {
  local text p
  text="every ${1// / or } minutes for the decision check"
  for p in $2; do text="$text, every ${p%%:*} minutes for $(hours_text "${p#*:}")"; done
  text=$(printf '%s\n' "$text" | sed 's/\(for [0-9]* hours*\), every /\1, or every /g')
  edit "$LOOP" "s/ has had: .* for the wait\\. / has had: $text, for the wait. /"
}
# without <pair> <pairs>: the pairs less that one.
without() {
  local p out=
  for p in $2; do [ "$p" = "$1" ] || out="$out $p"; done
  echo "$out"
}
wait_text() { echo "every ${1%%:*} minutes for $(hours_text "${1#*:}")"; }

# 1. No change: passes against its own base.
repo same
expect "an unchanged head passes against its base" "$(validate "$(base_sha)")" 0

# 2. The base's decision default isn't in the head's list.
repo decision
edit "$GOAL" "s/(decision is open .*\\*\\*default:\\*\\* every )$D minutes\$/\\1$NEW minutes/"
commit "decision default $NEW"
b=$(base_sha)
edit "$GOAL" "s/(decision is open .*\\*\\*default:\\*\\* every )$NEW minutes\$/\\1$D minutes/"
expect "a base default missing from the list fails" "$(validate "$b")" 1
expect "  and names it" "$(has "should include every $NEW minutes for the decision check")" yes

# 3. A head that drops a wait or decision value the base's list held.
repo dropped
set_list "$DECISIONS" "$PAIRS $NEW_WAIT"
commit "add a wait value to the list"
b=$(base_sha)
set_list "$DECISIONS" "$PAIRS"
expect "a value dropped from the base's list fails" "$(validate "$b")" 1
expect "  and names it" "$(has "should include $(wait_text "$NEW_WAIT") for the wait")" yes
git -C "$R" branch -q -m main trunk
expect "  and passes with no base to compare with" "$(validate)" 0
expect "  saying the base checks were skipped" "$(has 'no base ref given and no origin/main or main to compare with')" yes
repo dropped_decision
set_list "$DECISIONS $NEW" "$PAIRS"
commit "add a decision value to the list"
b=$(base_sha)
set_list "$DECISIONS" "$PAIRS"
expect "a decision value dropped from the base's list fails" "$(validate "$b")" 1
expect "  and names it" "$(has "should include every $NEW minutes for the decision check")" yes

# 4. With no base ref, it compares with where HEAD meets main.
repo nobase
set_list "$DECISIONS" "$PAIRS $NEW_WAIT"
commit "add a wait value to the list"
gitc -C "$R" checkout -q -b topic
set_list "$DECISIONS" "$PAIRS"
expect "no base ref compares with main's merge base" "$(validate)" 1
expect "  and says which base it used" "$(has "comparing with $(cd "$R" && git rev-parse --short main), where HEAD meets main")" yes
expect "  and names the dropped value" "$(has "should include $(wait_text "$NEW_WAIT") for the wait")" yes

# 5. A wait default change: the head moves every file from the current wait
# default to a new one.
change_wait() {
  local old_m=${WAIT%%:*} old_h new_m=${NEW_WAIT%%:*} new_h=${NEW_WAIT#*:} sleeps
  old_h=$(hours_text "${WAIT#*:}")
  new_h=$(hours_text "$new_h")
  sleeps=$(( (new_m + 9) / 10 ))
  edit "$GOAL" "s/(\\*\\*default:\\*\\* every )$old_m minutes, for $old_h\$/\\1$new_m minutes, for $new_h/"
  edit "$LOOP" "s/every $old_m minutes for $old_h after the wait began/every $new_m minutes for $new_h after the wait began/"
  edit "$README" "s/every $old_m minutes for $old_h/every $new_m minutes for $new_h/g"
  edit "$README" "s/[0-9]+-hour wait takes about [0-9]+ turns/${NEW_WAIT#*:}-hour wait takes about $(( ${NEW_WAIT#*:} * 60 * (sleeps + 1) / new_m )) turns/"
}
repo wait_kept
b=$(base_sha)
change_wait
set_list "$DECISIONS" "$PAIRS $NEW_WAIT"
expect "a wait default change that keeps the outgoing pair passes" "$(validate "$b")" 0
repo wait_replaced
b=$(base_sha)
change_wait
set_list "$DECISIONS" "$(without "$WAIT" "$PAIRS") $NEW_WAIT"
expect "a wait default change that replaces the outgoing pair fails" "$(validate "$b")" 1
expect "  and names it" "$(has "should include $(wait_text "$WAIT") for the wait")" yes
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

# 8. Decision records: a new one is named by date and title, and listed.
repo records
b=$(cd "$R" && git rev-parse HEAD)
D_DIR=docs/decisions
record() { # record <file name>: adds a record and its line in the index
  echo "# x" >"$R/$D_DIR/$1"
  echo "- [x]($1): x" >>"$R/$D_DIR/README.md"
}
record 2027-01-05-a-dated-record.md
expect "a new record named by date and title passes" "$(validate "$b")" 0
record 0062-a-reused-number.md
expect "a new record that reuses a number fails" "$(validate "$b")" 1
expect "  and the number is named" "$(has "error: $D_DIR: two records are numbered 0062; name the newer one by its date")" yes
rm "$R/$D_DIR/0062-a-reused-number.md"
for name in 0000-zero.md 0063-a-numbered-record.md 2027-13-05-no-such-month.md 2027-01-05.md 2027-01-05-Capitals.md; do
  record "$name"
  expect "a new record named $name fails" "$(validate "$b")" 1
  expect "  and is named" "$(has "error: $D_DIR/$name: name a new decision record by its date")" yes
  rm "$R/$D_DIR/$name"
done
echo "# x" >"$R/$D_DIR/2027-01-06-not-listed.md"
expect "a record the index doesn't link fails" "$(validate "$b")" 1
expect "  and is named" "$(has "error: $D_DIR/2027-01-06-not-listed.md: $D_DIR/README.md has no line that links it")" yes

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
