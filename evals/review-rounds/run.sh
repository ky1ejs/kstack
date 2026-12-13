#!/usr/bin/env bash
# Replays the reviews recorded on four merged kstack PRs through the two
# scripts that count cold reviews, and checks they count what is there.
#
# cold-review's fetch-pr.sh counts rounds (lib/cold-reviews.jq), and from
# round 3 only must-fix findings block. agent-loop's review-verdict.sh picks
# the review whose verdict the merge gate reads. Both must find the same cold
# reviews in real review bodies, which quote loop-review lines, wrap them in
# HTML comments and mention them in prose.
#
# The expected counts below were taken by reading each PR's reviews one by
# one on 13 Dec 2026, not by running these scripts. PR 52 is the PR that went
# 15 full rounds: it ran outside a loop, where no round limit applies
# (ACTION.md), and every review until the last still marked a finding as
# blocking.
#
# recorded/pr<N>/api holds each PR's reviews (id, author, body, state, commit
# and time only) and its pull request trimmed to what fetch-pr.sh reads. The
# diff and file list are left empty: only the reviews are under test.
#
# Run from anywhere: evals/review-rounds/run.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
FETCH="$REPO_ROOT/plugins/cold-review/skills/cold-review/fetch-pr.sh"
JQ_LIB="$REPO_ROOT/plugins/cold-review/skills/cold-review/lib"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export PATH="$EVALS_DIR/lib:$PATH"

# case_dir <pr>: a copy of the PR's recording, with the empty diff and file
# list and the pr view that review-verdict.sh reads.
case_dir() {
  local n=$1 d="$T/pr$1"
  rm -rf "$d"
  cp -R "$HERE/recorded/pr$n" "$d"
  echo '[]' > "$d/api/pulls~$n~files.json"
  : > "$d/api/pulls~$n.diff"
  jq '{number, url: .html_url, headRefOid: .head.sha, baseRefName: .base.ref}' "$d/api/pulls~$n.json" > "$d/pr-view.json"
  # The requests fetch-pr.sh and review-verdict.sh make (evals/lib/gh: api/INDEX).
  {
    printf 'github.com GET repos/ky1ejs/kstack/pulls/%s\tpulls~%s.json\n' "$n" "$n"
    printf 'github.com GET repos/ky1ejs/kstack/pulls/%s accept=diff\tpulls~%s.diff\n' "$n" "$n"
    printf 'github.com GET repos/ky1ejs/kstack/pulls/%s/files\tpulls~%s~files.json\n' "$n" "$n"
    printf 'github.com GET repos/ky1ejs/kstack/pulls/%s/reviews?page=1&per_page=100\tpulls~%s~reviews.json\n' "$n" "$n"
    printf 'github.com GET repos/ky1ejs/kstack/pulls/%s/reviews?per_page=100\tpulls~%s~reviews.json\n' "$n" "$n"
  } > "$d/api/INDEX"
  mkdir -p "$d/run"
  printf '# Goal\n' > "$d/run/GOAL.md"
  printf '%s' "$d"
}
rounds() { # <pr>
  local d
  d=$(case_dir "$1")
  GH_REPLAY_DIR="$d" bash "$FETCH" "https://github.com/ky1ejs/kstack/pull/$1" 2>"$T/err" | jq -c '.rounds'
}
verdict() { # <pr>
  local d
  d=$(case_dir "$1")
  GH_REPLAY_DIR="$d" AGENT_LOOP_RUN_DIR="$d/run" "$HARNESS/review-verdict.sh" "$1" "$d" 2>"$T/err" \
    | jq -r '"\(.verdict), \(.blocking) blocking, \(.scope), review \(.review_id)"'
}
# The latest cold review by cold-reviews.jq's own test, to check the two
# scripts agree on which review is last.
latest_cold() { # <pr>
  jq -L "$JQ_LIB" -r 'include "cold-reviews"; [.[] | select(is_cold_review)] | sort_by(.submitted_at) | last | .id' \
    "$HERE/recorded/pr$1/api/pulls~$1~reviews.json"
}

expect "PR 52: 15 full rounds, no delta checks" "$(rounds 52)" '{"full":15,"delta":0}'
expect "PR 50: 3 full rounds, 2 delta checks" "$(rounds 50)" '{"full":3,"delta":2}'
expect "PR 45: 2 full rounds, 1 delta check" "$(rounds 45)" '{"full":2,"delta":1}'
expect "PR 38: 1 full round, 1 delta check" "$(rounds 38)" '{"full":1,"delta":1}'

expect "PR 52: the gate reads the last review's verdict" "$(verdict 52)" "ok to merge, 0 blocking, full, review $(latest_cold 52)"
for n in 50 45 38; do
  expect "PR $n: the gate and the round count agree on the latest cold review" \
    "$(verdict "$n" | sed -E 's/.*review //')" "$(latest_cold "$n")"
done

# PR 52 one review at a time, as the loop would have seen it: each full
# review moves the round on by one, and the first 14 each still said
# "changes needed".
d=$(case_dir 52)
all="$d/api/pulls~52~reviews.json"
jq 'sort_by(.submitted_at)' "$HERE/recorded/pr52/api/pulls~52~reviews.json" > "$T/all52.json"
total=$(jq length "$T/all52.json")
seen=""
i=1
while [ "$i" -le "$total" ]; do
  jq --argjson k "$i" '.[:$k]' "$T/all52.json" > "$all"
  if jq -e --argjson k "$i" '.[$k - 1].body | test("loop-review")' "$T/all52.json" >/dev/null; then
    r=$(GH_REPLAY_DIR="$d" bash "$FETCH" https://github.com/ky1ejs/kstack/pull/52 2>/dev/null | jq -r '.rounds.full')
    v=$(GH_REPLAY_DIR="$d" AGENT_LOOP_RUN_DIR="$d/run" "$HARNESS/review-verdict.sh" 52 "$d" 2>/dev/null | jq -r '.verdict')
    seen="$seen$r:$v,"
  fi
  i=$((i + 1))
done
want=""
for r in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do want="$want$r:changes needed,"; done
want="${want}15:ok to merge,"
expect "PR 52 replayed review by review: rounds 1 to 14 want changes, round 15 merges" "$seen" "$want"

summary
