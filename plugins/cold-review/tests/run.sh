#!/usr/bin/env bash
# Tests for build-review.sh, review-threads.sh and resolve-thread.sh, against
# the evals' stub gh and notifier fixture.
# Run from anywhere: plugins/cold-review/tests/run.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SKILL="$HERE/../skills/cold-review"
BUILD="$SKILL/build-review.sh"
HEAD_SHA=9f2c1ab77e4d0b3c5a61e8f0d42b9c73aa15e6d8
URL=https://github.acme-corp.com/acme/relay/pull/482

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export PATH="$SKILL/evals/fixtures/bin:$PATH"
export GH_FIXTURE_DIR="$SKILL/evals/fixtures/notifier"
export GH_CALL_LOG="$T/calls.log"
export GH_REVIEW_LOG="$T/posted.json"
export GH_EXPECT_HOST=github.acme-corp.com

pass=0
fail=0
# expect <name> <actual> <wanted>
expect() {
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1)); echo "ok   $1"
  else
    fail=$((fail + 1)); echo "FAIL $1: got '$2', wanted '$3'"
  fi
}
# build <findings> <out> [head-sha]: runs build-review.sh with the fixtures'
# head unless told otherwise, keeps stdout in $T/out and stderr in $T/err,
# and prints the exit code.
build() {
  bash "$BUILD" "$URL" "$1" "$T/summary.md" "$2" "${3:-$HEAD_SHA}" >"$T/out" 2>"$T/err"
  echo $?
}
has() { if grep -Eq -- "$1" "$2"; then echo yes; else echo no; fi; }
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

printf 'Summary.\n<!-- loop-review: {"verdict": "changes needed", "blocking": 1, "nonblocking": 0} -->\n' >"$T/summary.md"
cat >"$T/findings.json" <<'JSON'
[
  {"path": "src/notifier.ts", "line": 23, "body": "**blocking** · security: injection", "confidence": 90, "category": "security"},
  {"path": "src/notifier.ts", "line": 30, "start_line": 29, "body": "**blocking** · resource: release in finally"},
  {"path": "src/notifier.ts", "line": 999, "body": "not in the diff"}
]
JSON

# A good build: drops the bad anchor, keeps the rest, writes COMMENT, prints the post command.
expect "builds with a valid anchor" "$(build "$T/findings.json" "$T/review.json" "$HEAD_SHA")" 0
expect "event is COMMENT" "$(jq -r .event "$T/review.json")" COMMENT
expect "pinned to the head commit" "$(jq -r .commit_id "$T/review.json")" "$HEAD_SHA"
expect "keeps the two anchored findings" "$(jq '.comments | length' "$T/review.json")" 2
expect "keeps a range start" "$(jq '.comments[1].start_line' "$T/review.json")" 29
expect "drops fields the API doesn't take" "$(jq '.comments[0] | has("confidence")' "$T/review.json")" false
expect "reports the dropped anchor" "$(has 'src/notifier.ts:999' "$T/err")" yes
expect "body keeps the verdict line" "$(jq -r .body "$T/review.json" | grep -c '^<!-- loop-review: ')" 1
expect "posts nothing itself" "$(has '/reviews' "$T/calls.log")" no
expect "prints the post command" "$(has '^gh api --hostname github.acme-corp.com -X POST repos/acme/relay/pulls/482/reviews --input /' "$T/out")" yes

# Ranges: a start on the same side defaults its side; a start outside the diff
# or below the end becomes a one-line comment rather than sinking the review.
cat >"$T/ranges.json" <<'JSON'
[
  {"path": "src/notifier.ts", "line": 19, "start_line": 17, "side": "LEFT", "body": "left range"},
  {"path": "src/notifier.ts", "line": 23, "start_line": 2, "body": "start not in the diff"},
  {"path": "src/notifier.ts", "line": 23, "start_line": 30, "body": "start below the end"}
]
JSON
expect "builds with ranges" "$(build "$T/ranges.json" "$T/ranges-review.json")" 0
expect "a LEFT range's start side defaults to LEFT" "$(jq -r '.comments[0].start_side' "$T/ranges-review.json")" LEFT
expect "a start outside the diff is dropped" "$(jq '.comments[1] | has("start_line")' "$T/ranges-review.json")" false
expect "a start below the end is dropped" "$(jq '.comments[2] | has("start_line")' "$T/ranges-review.json")" false
expect "every finding is kept" "$(jq '.comments | length' "$T/ranges-review.json")" 3
expect "reports the one-line fallbacks" "$(has 'single-line comments' "$T/err")" yes
build "$T/findings.json" "$T/review.json" "$HEAD_SHA" >/dev/null

# The printed command posts the file as built.
eval "$(cat "$T/out")" >/dev/null 2>&1
expect "the printed command posts the review" "$(jq -r .event "$T/posted.json")" COMMENT

# A head that moved since the review.
echo '{"path": "src/notifier.ts", "line": 23, "body": "x"}' >"$T/obj.json"
expect "stops on findings that aren't an array" "$(build "$T/obj.json" "$T/obj-review.json")" 1
echo '[{"path": "src/notifier.ts", "line": 23}]' >"$T/nobody.json"
expect "stops on a finding with no body" "$(build "$T/nobody.json" "$T/nobody-review.json")" 1
echo '[{"path": "src/notifier.ts", "line": 23, "side": "right", "body": "**blocking** · x"}]' >"$T/lower.json"
expect "takes a lower-case side" "$(build "$T/lower.json" "$T/lower-review.json")" 0
echo '[{"path": "src/notifier.ts", "line": 30, "start_line": "abc", "body": "x"}]' >"$T/badstart.json"
expect "stops on a start_line that isn't a number" "$(build "$T/badstart.json" "$T/badstart-review.json")" 1
expect "says why a start_line stops it" "$(grep -c 'numeric line and start_line' "$T/err")" 1
: >"$T/empty.md"
expect "stops on an empty summary" "$(bash "$BUILD" "$URL" "$T/findings.json" "$T/empty.md" "$T/empty-review.json" "$HEAD_SHA" >/dev/null 2>&1; echo $?)" 1
expect "stops with no head commit" "$(bash "$BUILD" "$URL" "$T/findings.json" "$T/summary.md" "$T/nosha.json" >/dev/null 2>&1; echo $?)" 1
expect "stops when the head moved" "$(build "$T/findings.json" "$T/moved.json" deadbeef)" 1
expect "writes nothing when the head moved" "$(exists "$T/moved.json")" no
expect "says to review the new commits" "$(has 'Review the new commits' "$T/err")" yes

# Every anchor bad.
echo '[{"path": "nope.ts", "line": 1, "body": "x"}]' >"$T/allbad.json"
expect "refuses when every anchor fails" "$(build "$T/allbad.json" "$T/allbad-review.json")" 1
expect "writes nothing when every anchor fails" "$(exists "$T/allbad-review.json")" no
ALLOW_NO_COMMENTS=1 bash "$BUILD" "$URL" "$T/allbad.json" "$T/summary.md" "$T/allbad-review.json" "$HEAD_SHA" >/dev/null 2>&1
expect "ALLOW_NO_COMMENTS builds a summary-only review" "$(jq '.comments | length' "$T/allbad-review.json")" 0

# No findings at all is a clean review, not an error.
echo '[]' >"$T/none.json"
expect "builds a review with no findings" "$(build "$T/none.json" "$T/none-review.json")" 0
expect "a review with no findings is COMMENT" "$(jq -r .event "$T/none-review.json")" COMMENT

# Bad input.
echo 'not json' >"$T/broken.json"
expect "stops on findings that aren't JSON" "$(build "$T/broken.json" "$T/broken-review.json")" 1
expect "stops without an output file" "$(bash "$BUILD" "$URL" "$T/findings.json" "$T/summary.md" >/dev/null 2>&1; echo $?)" 1
expect "stops on a URL that isn't a PR" "$(bash "$BUILD" https://github.acme-corp.com/acme/relay/issues/1 "$T/findings.json" "$T/summary.md" "$T/x.json" >/dev/null 2>&1; echo $?)" 1

# A large PR: a diff and a set of commentable lines past Linux's 128 KB cap on
# one argument, with two hunks in one file for the same-hunk range rule.
BIG="$T/big"
mkdir -p "$BIG"
cp "$GH_FIXTURE_DIR/pr.json" "$BIG/pr.json"
{
  cat "$GH_FIXTURE_DIR/diff.patch"
  printf 'diff --git a/src/big.ts b/src/big.ts\nnew file mode 100644\n--- /dev/null\n+++ b/src/big.ts\n@@ -0,0 +1,6000 @@\n'
  for i in $(seq 1 6000); do printf '+export const value%04d = "%s";\n' "$i" "padding-padding-padding"; done
  printf 'diff --git a/src/two.ts b/src/two.ts\n--- a/src/two.ts\n+++ b/src/two.ts\n'
  printf '@@ -1,2 +1,3 @@\n a\n+b\n c\n@@ -20,2 +21,3 @@\n x\n+y\n z\n'
} >"$BIG/diff.patch"
cat >"$T/big.json" <<'JSON'
[
  {"path": "src/big.ts", "line": 5999, "start_line": 5990, "body": "range in one hunk"},
  {"path": "src/two.ts", "line": 22, "start_line": 2, "body": "range across two hunks"}
]
JSON
expect "the large diff is past the argument cap" "$([ "$(wc -c <"$BIG/diff.patch")" -gt 131072 ] && echo yes)" yes
expect "builds a review for a large PR" "$(GH_FIXTURE_DIR="$BIG" build "$T/big.json" "$T/big-review.json")" 0
expect "keeps a range inside one hunk" "$(jq '.comments[0].start_line' "$T/big-review.json")" 5990
expect "a range across two hunks becomes one line" "$(jq '.comments[1] | has("start_line")' "$T/big-review.json")" false
expect "fetch-pr.sh reads a large PR" "$(GH_FIXTURE_DIR="$BIG" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq '.diff | length > 131072')" true

# Unusual names and content from a real git diff: a path with a space (git
# puts a tab after it), a non-ASCII path (git C-quotes it), and a removed
# "-- " line and an added "++ " line, which are content, not file headers.
ODD="$T/odd"; G="$T/oddrepo"
mkdir -p "$ODD" "$G"
cp "$GH_FIXTURE_DIR/pr.json" "$ODD/pr.json"
# Run git with no global or system config, so a setting such as
# core.quotePath or diff.mnemonicPrefix can't change the fixture.
(
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  cd "$G" && git init -q . && git config user.email t@t && git config user.name t
  printf 'one\ntwo\n' >"my file.txt"; printf 'a\n' >"café.txt"
  printf 'select 1;\n-- old note\nselect 2;\n' >q.sql; printf 'x\n' >z.txt
  git add -A && git commit -qm base
  printf 'one\ntwo\nthree\n' >"my file.txt"; printf 'a\nb\n' >"café.txt"
  printf 'select 1;\n+ new note\nselect 2;\n' >q.sql; printf 'x\ny\n' >z.txt
  git diff
) >"$ODD/diff.patch"
cat >"$T/odd.json" <<'JSON'
[
  {"path": "my file.txt", "line": 3, "body": "space in the path"},
  {"path": "café.txt", "line": 2, "body": "non-ASCII path"},
  {"path": "q.sql", "line": 2, "side": "LEFT", "body": "removed -- line"},
  {"path": "q.sql", "line": 2, "body": "added ++ line"},
  {"path": "z.txt", "line": 2, "body": "file after the -- and ++ lines"}
]
JSON
expect "the fixture has a quoted path and a tab after a path" "$(grep -c $'^+++ "b/caf\\\\303\\\\251.txt"$\\|^+++ b/my file.txt\t$' "$ODD/diff.patch")" 2
expect "builds a review with unusual file names" "$(GH_FIXTURE_DIR="$ODD" build "$T/odd.json" "$T/odd-review.json")" 0
expect "keeps every finding on unusual names and lines" "$(jq '.comments | length' "$T/odd-review.json")" 5
expect "anchors on the unquoted paths" "$(jq -r '[.comments[].path] | unique | join(",")' "$T/odd-review.json")" "café.txt,my file.txt,q.sql,z.txt"
expect "annotatedDiff names each file" "$(GH_FIXTURE_DIR="$ODD" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -r '.annotatedDiff' | grep -c '^diff --git')" 4

# Wrong host fails like an unauthenticated one.
expect "stops when gh can't reach the host" "$(bash "$BUILD" https://github.com/acme/relay/pull/482 "$T/findings.json" "$T/summary.md" "$T/gh.json" "$HEAD_SHA" 2>&1 >/dev/null | grep -c "gh auth login --hostname github.com")" 1

# review-threads.sh: every cold review's threads, their replies and state.
THREADS="$SKILL/review-threads.sh"
RESOLVE="$SKILL/resolve-thread.sh"
bash "$THREADS" "$URL" >"$T/threads.json" 2>"$T/threads.err"
expect "review-threads.sh exits 0" "$?" 0
expect "takes the newest review with a loop-review line" "$(jq '.review.id' "$T/threads.json")" 777001
expect "lists only cold reviews' threads" "$(jq -c '[.threads[].commentId]' "$T/threads.json")" "[5001,5002]"
expect "names the review that opened each thread" "$(jq -c '[.threads[].reviewId] | unique' "$T/threads.json")" "[777001]"
expect "reads each thread's label" "$(jq -c '[.threads[].label]' "$T/threads.json")" '["blocking","non-blocking"]'
expect "knows the resolved state" "$(jq -c '[.threads[].resolved]' "$T/threads.json")" "[false,true]"
expect "attaches replies to their thread" "$(jq -c '[.threads[] | .replies | length]' "$T/threads.json")" "[0,1]"
expect "takes a review ID" "$(bash "$THREADS" "$URL" 776900 2>/dev/null | jq -c '[.threads[].commentId]')" "[6001]"
expect "stops on a review that isn't there" "$(bash "$THREADS" "$URL" 1 >/dev/null 2>&1; echo $?)" 1
GH_GRAPHQL_REFUSE=1 bash "$THREADS" "$URL" >"$T/nogql.json" 2>"$T/nogql.err"
expect "still lists threads without GraphQL" "$(jq '.threads | length' "$T/nogql.json")" 2
expect "says the resolved state is unknown" "$(jq -c '[.resolvedKnown, .threads[0].resolved]' "$T/nogql.json")" "[false,null]"
expect "passes on GraphQL's refusal" "$(has 'not allowed' "$T/nogql.err")" yes
expect "stops on a URL that isn't a PR" "$(bash "$THREADS" https://github.acme-corp.com/acme/relay/issues/1 >/dev/null 2>&1; echo $?)" 1

# A re-review judges earlier findings on their own threads, so those stay listed.
RE="$T/rereview"
cp -R "$GH_FIXTURE_DIR" "$RE"
jq '. + [{"id": 777100, "user": {"login": "reviewer-bot"}, "body": "Verdict: changes needed\n\n<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->", "state": "COMMENTED", "commit_id": "2222222222222222222222222222222222222222", "submitted_at": "2026-04-11T12:00:00Z", "html_url": "https://github.acme-corp.com/acme/relay/pull/482#pullrequestreview-777100"}]' \
  "$GH_FIXTURE_DIR/reviews.json" >"$RE/reviews.json"
jq '. + [
  {"id": 5005, "pull_request_review_id": 777100, "in_reply_to_id": 5001, "body": "Dispute rejected: still stands.", "user": {"login": "reviewer-bot"}},
  {"id": 5004, "pull_request_review_id": 777060, "in_reply_to_id": 5001, "body": "Disputed: userId is a number.", "user": {"login": "author"}},
  {"id": 5101, "pull_request_review_id": 777100, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 40, "body": "**blocking** · correctness: retries never stop.", "user": {"login": "reviewer-bot"}}
]' "$GH_FIXTURE_DIR/comments.json" >"$RE/comments.json"
GH_FIXTURE_DIR="$RE" bash "$THREADS" "$URL" >"$T/re.json" 2>/dev/null
expect "a re-review is the newest review" "$(jq '.review.id' "$T/re.json")" 777100
expect "keeps the earlier rounds' threads" "$(jq -c '[.threads[].commentId]' "$T/re.json")" "[5001,5002,5101]"
expect "lists replies oldest first" "$(jq -c '[.threads[0].replies[].id]' "$T/re.json")" "[5004,5005]"
expect "a review ID lists that review's threads only" "$(GH_FIXTURE_DIR="$RE" bash "$THREADS" "$URL" 777100 2>/dev/null | jq -c '[.threads[].commentId]')" "[5101]"

# Rounds: each full cold review is a round; delta checks and other reviews don't count.
expect "counts one round on the fixture" "$(jq -c '.rounds' "$T/threads.json")" '{"full":1,"delta":0}'
expect "counts the re-review as round 2" "$(jq -c '.rounds' "$T/re.json")" '{"full":2,"delta":0}'
expect "a review ID doesn't change the count" "$(GH_FIXTURE_DIR="$RE" bash "$THREADS" "$URL" 777100 2>/dev/null | jq -c '.rounds')" '{"full":2,"delta":0}'
expect "fetch-pr.sh counts the rounds before a review" "$(GH_FIXTURE_DIR="$RE" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -c '.rounds')" '{"full":2,"delta":0}'
ROUNDS="$T/rounds"
cp -R "$RE" "$ROUNDS"
jq '. + [
  {"id": 777200, "user": {"login": "reviewer-bot"}, "body": "Checked the fixes.\n\n<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": \"delta\"} -->", "state": "COMMENTED", "commit_id": "3333333333333333333333333333333333333333", "submitted_at": "2026-04-12T12:00:00Z"},
  {"id": 777300, "user": {"login": "reviewer-bot"}, "body": "Verdict unclear.\n\n<!-- loop-review: {verdict: changes needed} -->", "state": "COMMENTED", "commit_id": "4444444444444444444444444444444444444444", "submitted_at": "2026-04-13T12:00:00Z"}
]' "$RE/reviews.json" >"$ROUNDS/reviews.json"
expect "a delta check isn't a round, a broken line is" "$(GH_FIXTURE_DIR="$ROUNDS" bash "$THREADS" "$URL" 2>/dev/null | jq -c '.rounds')" '{"full":3,"delta":1}'
expect "fetch-pr.sh counts the same" "$(GH_FIXTURE_DIR="$ROUNDS" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -c '.rounds')" '{"full":3,"delta":1}'
# The same reviews agent-loop's review-verdict.sh counts: a bare line and one
# with no spaces are cold reviews too, and their threads are listed.
LOOSE="$T/loose"
cp -R "$GH_FIXTURE_DIR" "$LOOSE"
jq '. + [
  {"id": 777400, "user": {"login": "reviewer-bot"}, "body": "Bare line.\nloop-review: {\"verdict\": \"changes needed\", \"blocking\": 1, \"nonblocking\": 0}", "state": "COMMENTED", "commit_id": "5555555555555555555555555555555555555555", "submitted_at": "2026-04-14T12:00:00Z"},
  {"id": 777500, "user": {"login": "reviewer-bot"}, "body": "No spaces.\n<!--loop-review:{\"verdict\":\"ok to merge\",\"blocking\":0,\"nonblocking\":0,\"scope\":\"delta\"}-->", "state": "COMMENTED", "commit_id": "6666666666666666666666666666666666666666", "submitted_at": "2026-04-15T12:00:00Z"}
]' "$GH_FIXTURE_DIR/reviews.json" >"$LOOSE/reviews.json"
jq '. + [{"id": 5401, "pull_request_review_id": 777400, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 40, "body": "**blocking** · correctness: bare.", "user": {"login": "reviewer-bot"}}]' \
  "$GH_FIXTURE_DIR/comments.json" >"$LOOSE/comments.json"
GH_FIXTURE_DIR="$LOOSE" bash "$THREADS" "$URL" >"$T/loose.json" 2>/dev/null
expect "a bare line and a spaceless delta line are cold reviews" "$(jq -c '.rounds' "$T/loose.json")" '{"full":2,"delta":1}'
expect "the newest review is the spaceless one" "$(jq '.review.id' "$T/loose.json")" 777500
expect "lists the bare line's threads" "$(jq -c '[.threads[].commentId]' "$T/loose.json")" "[5001,5002,5401]"

# A reviewer's "**now non-blocking**" reply changes the thread's label.
RELABEL="$T/relabel"
cp -R "$GH_FIXTURE_DIR" "$RELABEL"
jq '. + [
  {"id": 5501, "pull_request_review_id": 777001, "in_reply_to_id": 5001, "body": "**now non-blocking**: from round 3 this can wait.", "user": {"login": "reviewer-bot"}},
  {"id": 5502, "pull_request_review_id": 777001, "in_reply_to_id": 5001, "body": "Handed on to #12.", "user": {"login": "author"}}
]' "$GH_FIXTURE_DIR/comments.json" >"$RELABEL/comments.json"
GH_FIXTURE_DIR="$RELABEL" bash "$THREADS" "$URL" >"$T/relabel.json" 2>/dev/null
expect "a relabel reply sets the label" "$(jq -c '[.threads[].label]' "$T/relabel.json")" '["non-blocking","non-blocking"]'
expect "keeps the comment's own label" "$(jq -r '.threads[0].originalLabel' "$T/relabel.json")" blocking
jq '. + [{"id": 5503, "pull_request_review_id": 777001, "in_reply_to_id": 5001, "body": "**now blocking**: new evidence, it loses data.", "user": {"login": "reviewer-bot"}}]' \
  "$RELABEL/comments.json" >"$RELABEL/c2.json" && mv "$RELABEL/c2.json" "$RELABEL/comments.json"
expect "the newest relabel wins" "$(GH_FIXTURE_DIR="$RELABEL" bash "$THREADS" "$URL" 2>/dev/null | jq -r '.threads[0].label')" blocking

# Only the account that posted the finding can re-label it.
jq '. + [{"id": 5504, "pull_request_review_id": 777001, "in_reply_to_id": 5002, "body": "**now non-blocking** this is fine.", "user": {"login": "outsider"}}]' \
  "$RELABEL/comments.json" >"$RELABEL/c3.json" && mv "$RELABEL/c3.json" "$RELABEL/comments.json"
jq '(.[] | select(.id == 5002) | .body) |= "**blocking** · correctness\n\nIt drops a message."' \
  "$RELABEL/comments.json" >"$RELABEL/c3.json" && mv "$RELABEL/c3.json" "$RELABEL/comments.json"
expect "ignores a re-label from another account" "$(GH_FIXTURE_DIR="$RELABEL" bash "$THREADS" "$URL" 2>/dev/null | jq -r '.threads[1].label')" blocking

# The reviewer's "· sweep" mark: only a non-blocking finding whose opening line
# ends with it may be recorded and closed (ACTION.md step 3).
SWEEP="$T/sweep"
cp -R "$GH_FIXTURE_DIR" "$SWEEP"
jq '. + [
  {"id": 5701, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 31, "body": "**non-blocking** · docs · sweep\r\n\n**What is wrong:** a typo.", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5702, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 32, "body": "**non-blocking** · docs\n\nMentions sweep · sweep only further down.", "user": {"login": "reviewer-bot"}},
  {"id": 5703, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 33, "body": "**non-blocking** · naming · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5704, "pull_request_review_id": 777001, "in_reply_to_id": 5703, "body": "**now blocking**: it renames a public API.", "user": {"login": "reviewer-bot"}},
  {"id": 5705, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 34, "body": "**blocking** · correctness · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5706, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 35, "body": "**non-blocking** · correctness · sweep\n\nAn off-by-one.", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5707, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 36, "body": "**non-blocking** · Security · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5708, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 37, "body": "**non-blocking** · docs · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T14:30:00Z"},
  {"id": 5709, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 38, "body": "**non-blocking** · docs · sweep", "user": {"login": "reviewer-bot"}},
  {"id": 5710, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 39, "body": "**non-blocking** · resources-docs · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5711, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 40, "body": "**non-blocking** · async and concurrency · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5712, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 41, "body": "**non-blocking** · async/concurrency · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"},
  {"id": 5713, "pull_request_review_id": 777001, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 42, "body": "**non-blocking** · resource leak · sweep", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T12:00:00Z", "updated_at": "2026-04-10T12:00:01Z"}
]' "$GH_FIXTURE_DIR/comments.json" >"$SWEEP/comments.json"
expect "sweep is set only on a marked non-blocking finding" \
  "$(GH_FIXTURE_DIR="$SWEEP" bash "$THREADS" "$URL" 2>/dev/null | jq -c '[.threads[] | select(.commentId <= 5705) | {(.commentId | tostring): .sweep}] | add')" \
  '{"5001":false,"5002":false,"5701":true,"5702":false,"5703":false,"5705":false}'
# REVIEW.md never marks these categories, and an edit could add the mark, since
# the reviewer and the author often share an account. A comment with no times
# can't be shown unedited. A category word counts anywhere in the category
# part ("async and concurrency", "resource leak"), but not when it is only part
# of another word ("resources-docs").
expect "sweep ignores the mark on a never-swept category, an edited comment or one with no times" \
  "$(GH_FIXTURE_DIR="$SWEEP" bash "$THREADS" "$URL" 2>/dev/null | jq -c '[.threads[] | select(.commentId > 5705) | {(.commentId | tostring): .sweep}] | add')" \
  '{"5706":false,"5707":false,"5708":false,"5709":false,"5710":true,"5711":false,"5712":false,"5713":false}'

# Timestamps: a re-label newer than the newest cold review came from a reviewer
# that posted no review (REVIEW.md posts re-labels before the review), which is
# how an agent loop finds them after a restart without keeping a list.
NEWER="$T/newer"
cp -R "$GH_FIXTURE_DIR" "$NEWER"
jq '. + [
  {"id": 5601, "pull_request_review_id": 777001, "in_reply_to_id": 5001, "body": "**now non-blocking**: posted before its review.", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T11:59:58Z"},
  {"id": 5602, "pull_request_review_id": 777001, "in_reply_to_id": 5001, "body": "**now blocking**: a reviewer that then stopped.", "user": {"login": "reviewer-bot"}, "created_at": "2026-04-10T13:00:00Z"},
  {"id": 5603, "pull_request_review_id": 777001, "in_reply_to_id": 5002, "body": "Fixed in def5678.", "user": {"login": "author"}, "created_at": "2026-04-10T13:05:00Z"},
  {"id": 5604, "pull_request_review_id": 777001, "in_reply_to_id": 5002, "body": "**now blocking** says someone else.", "user": {"login": "outsider"}, "created_at": "2026-04-10T13:10:00Z"}
]' "$GH_FIXTURE_DIR/comments.json" >"$NEWER/comments.json"
GH_FIXTURE_DIR="$NEWER" bash "$THREADS" "$URL" >"$T/newer.json" 2>/dev/null
expect "gives the newest cold review's time" "$(jq -r '.review.submittedAt' "$T/newer.json")" 2026-04-10T12:00:00Z
expect "gives each reply's time" "$(jq -c '[.threads[0].replies[].createdAt]' "$T/newer.json")" '["2026-04-10T11:59:58Z","2026-04-10T13:00:00Z"]'
expect "re-labels newer than the review are the stopped reviewers' and anyone else's" \
  "$(jq -c '.review.submittedAt as $t | [.threads[].replies[] | select(.createdAt > $t) | select(.body | test("^\\s*\\*\\*now (non-)?blocking\\*\\*")) | .id]' "$T/newer.json")" "[5602,5604]"

# The mixed-account eval fixture (evals 6 and 7): round 3 next, and the two
# findings that need new labels came from different accounts.
MIXED="$SKILL/evals/fixtures/notifier-round3-mixed"
expect "the mixed fixture's next full review is round 3" "$(GH_FIXTURE_DIR="$MIXED" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -c '.rounds')" '{"full":2,"delta":0}'
expect "the mixed fixture's open blocking findings" "$(GH_FIXTURE_DIR="$MIXED" bash "$THREADS" "$URL" 2>/dev/null | jq -c '[.threads[] | select(.label == "blocking" and .resolved == false) | .commentId]')" "[5001,5010,5020]"
expect "the newest earlier review counts those open blocking findings" "$(jq -r '.[-1].body | capture("loop-review: (?<j>\\{[^}]*\\})").j | fromjson | .blocking' "$MIXED/reviews.json")" 3
expect "the two design findings come from two accounts" "$(jq -c '[.[] | select(.id == 5010 or .id == 5020) | .user.login]' "$MIXED/comments.json")" '["reviewer-bot","other-bot"]'

EMPTY="$T/noreviews"
cp -R "$GH_FIXTURE_DIR" "$EMPTY"
echo '[]' >"$EMPTY/reviews.json"
expect "fetch-pr.sh counts no rounds on a fresh PR" "$(GH_FIXTURE_DIR="$EMPTY" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -c '.rounds')" '{"full":0,"delta":0}'

# fetch-pr.sh names the repo the PR's head is in, for REVIEW.md's clone, and
# null when the fork it came from is gone.
expect "fetch-pr.sh names the head's repo" "$(bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -r '.pr.headRepo')" acme/relay
NOFORK="$T/nofork"
cp -R "$GH_FIXTURE_DIR" "$NOFORK"
jq '.head.repo = null' "$GH_FIXTURE_DIR/pr.json" >"$NOFORK/pr.json"
expect "fetch-pr.sh gives a null headRepo when the fork is gone" "$(GH_FIXTURE_DIR="$NOFORK" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -c '.pr.headRepo')" null

# A token that can't reach the repo, or lacks a permission, fails with
# "Resource not accessible": the error points at the token. Plain gh takes it
# by host; a host whose gh wrapper picks a token per repo goes by GH_REPO for a
# GraphQL call, so those calls name the PR's repo there (issue 164).
says_auth_status() { grep -q "gh auth status --hostname github.acme-corp.com" && echo yes || echo no; }
for script in fetch-pr.sh review-threads.sh; do
  expect "$script names gh auth status when the token is refused" "$(GH_TOKEN_DENIED=1 bash "$SKILL/$script" "$URL" 2>&1 >/dev/null | says_auth_status)" yes
done
expect "build-review.sh names gh auth status when the token is refused" "$(GH_TOKEN_DENIED=1 bash "$BUILD" "$URL" "$T/findings.json" "$T/summary.md" "$T/denied-review.json" "$HEAD_SHA" 2>&1 >/dev/null | says_auth_status)" yes
expect "resolve-thread.sh names gh auth status when the token is refused" "$(GH_TOKEN_DENIED=1 GH_RESOLVE_LOG=/dev/null bash "$SKILL/resolve-thread.sh" "$URL" 5002 2>&1 >/dev/null | says_auth_status)" yes
expect "resolve-thread.sh exits 3 when the token is refused" "$(GH_TOKEN_DENIED=1 GH_RESOLVE_LOG=/dev/null bash "$SKILL/resolve-thread.sh" "$URL" 5002 >/dev/null 2>&1; echo $?)" 3
# Every GraphQL call carries GH_REPO naming the PR's repo, from any folder and
# over one the caller set, so a per-repo token picker can't take another's.
gql_repos() { sort -u "$T/gql-repo.log" | tr '\n' ' ' | sed 's/ $//'; }
: >"$T/gql-repo.log"
(cd "$T" && GH_REPO=elsewhere/other GH_GRAPHQL_REPO_LOG="$T/gql-repo.log" bash "$THREADS" "$URL" >/dev/null 2>&1)
expect "review-threads.sh names the PR's repo in GH_REPO for GraphQL" "$(gql_repos)" github.acme-corp.com/acme/relay
: >"$T/gql-repo.log"
(cd "$T" && GH_REPO=elsewhere/other GH_GRAPHQL_REPO_LOG="$T/gql-repo.log" GH_RESOLVE_LOG=/dev/null bash "$SKILL/resolve-thread.sh" "$URL" 5001 >/dev/null 2>&1)
expect "resolve-thread.sh names the PR's repo in GH_REPO for GraphQL" "$(gql_repos)" github.acme-corp.com/acme/relay
expect "resolve-thread.sh's query and mutation both carry it" "$(grep -c . "$T/gql-repo.log")" 2
# On github.com it is <owner>/<repo>, with no host: the form a per-repo token
# picker reads (one that reads the first field as the owner would get the host).
GHCOM_URL=https://github.com/acme/relay/pull/482
: >"$T/gql-repo.log"
(cd "$T" && GH_EXPECT_HOST=github.com GH_REPO=elsewhere/other GH_GRAPHQL_REPO_LOG="$T/gql-repo.log" bash "$THREADS" "$GHCOM_URL" >/dev/null 2>&1)
expect "review-threads.sh names the repo as owner/repo on github.com" "$(gql_repos)" acme/relay
: >"$T/gql-repo.log"
(cd "$T" && GH_EXPECT_HOST=github.com GH_REPO=elsewhere/other GH_GRAPHQL_REPO_LOG="$T/gql-repo.log" GH_RESOLVE_LOG=/dev/null bash "$SKILL/resolve-thread.sh" "$GHCOM_URL" 5001 >/dev/null 2>&1)
expect "resolve-thread.sh names the repo as owner/repo on github.com" "$(gql_repos)" acme/relay
expect "resolve-thread.sh's query and mutation both carry it on github.com" "$(grep -c . "$T/gql-repo.log")" 2

# resolve-thread.sh: resolves by the thread's first comment.
export GH_RESOLVE_LOG="$T/resolved.log"
: >"$GH_RESOLVE_LOG"
expect "resolves an open thread" "$(bash "$RESOLVE" "$URL" 5001 >/dev/null 2>&1; echo $?)" 0
expect "resolves the thread that comment starts" "$(cat "$GH_RESOLVE_LOG")" PRRT_5001
expect "an already resolved thread is fine" "$(bash "$RESOLVE" "$URL" 5002 2>/dev/null)" "Thread for comment 5002 was already resolved."
expect "sends no mutation for it" "$(wc -l <"$GH_RESOLVE_LOG" | tr -d ' ')" 1
expect "stops on a comment that starts no thread" "$(bash "$RESOLVE" "$URL" 5003 >/dev/null 2>&1; echo $?)" 1
expect "stops on a comment ID that isn't a number" "$(bash "$RESOLVE" "$URL" abc >/dev/null 2>&1; echo $?)" 1
expect "exits 3 when GraphQL is refused" "$(GH_GRAPHQL_REFUSE=1 bash "$RESOLVE" "$URL" 5001 >/dev/null 2>&1; echo $?)" 3
expect "resolves nothing when GraphQL is refused" "$(wc -l <"$GH_RESOLVE_LOG" | tr -d ' ')" 1

# The reply command ACTION.md gives posts the file's text on the thread.
export GH_REPLY_LOG="$T/replies.log"
printf 'Fixed in abc1234: the query takes userId as a parameter.\n' >"$T/reply.md"
gh api --hostname github.acme-corp.com -X POST repos/acme/relay/pulls/482/comments/5001/replies -F body=@"$T/reply.md" >/dev/null
expect "replies on the finding's thread" "$(jq -r '.in_reply_to' "$GH_REPLY_LOG")" 5001
expect "posts the reply file's text" "$(jq -r '.body' "$GH_REPLY_LOG")" "Fixed in abc1234: the query takes userId as a parameter."
expect "a reply comes back with its author" "$(GH_REPLY_LOGIN=app-bot gh api --hostname github.acme-corp.com -X POST repos/acme/relay/pulls/482/comments/5001/replies -F body=@"$T/reply.md" --jq .user.login)" app-bot
expect "gh api user answers with the account" "$(GH_USER_LOGIN=app-bot gh api --hostname github.acme-corp.com user --jq .login)" app-bot
expect "gh api user is refused like an App token" "$(GH_USER_REFUSE=1 gh api --hostname github.acme-corp.com user >/dev/null 2>&1; echo $?)" 1

# Exercise a provider upgrade without changing the working tree.
mkdir -p "$T/scripts" "$T/plugins/cold-review"
cp "$HERE/../../../scripts/reviewer-models.sh" "$T/scripts/"
cp -R "$HERE/../claude" "$HERE/../codex" "$HERE/../cursor" "$T/plugins/cold-review/"
mapping="$T/plugins/cold-review/codex/models.json"
models_status() {
  "$T/scripts/reviewer-models.sh" "$@" >/dev/null 2>&1
  echo $?
}
echo '{"orchestrator":"parent","fast":"small","strong":"next-generation"}' > "$mapping"
expect "refuse a mapping with no run_parent tier" "$(models_status --write)" 1
for tier in fast next-generation null; do
  jq --argjson t "$(jq -n --arg t "$tier" 'if $t == "null" then null else $t end')" '.run_parent = $t' "$mapping" > "$T/invalid.json"
  cp "$T/invalid.json" "$mapping"
  expect "refuse a run_parent of $tier" "$(models_status --write)" 1
done
jq '.run_parent = "orchestrator"' "$mapping" > "$T/valid.json"
cp "$T/valid.json" "$mapping"
expect "accept a run_parent of orchestrator" "$(models_status --write)" 0
echo '{"orchestrator":"parent","fast":"small","strong":"next-generation","run_parent":"strong"}' > "$mapping"
cp "$HERE/../codex/agents/cold-reviewer.toml" "$T/plugins/cold-review/codex/agents/cold-reviewer.toml"
expect "a new strong model makes the old pin stale" "$(models_status --check)" 1
expect "regenerate the reviewer from a new model family" "$(models_status --write)" 0
expect "the refreshed reviewer matches the new family" "$(models_status --check)" 0
for invalid in inherit auto parent provider-2-parent small; do
  jq --arg name "$invalid" '.strong = $name' "$mapping" > "$T/invalid.json"
  cp "$T/invalid.json" "$mapping"
  expect "refuse a strong model of $invalid even during regeneration" "$(models_status --write)" 1
done

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
