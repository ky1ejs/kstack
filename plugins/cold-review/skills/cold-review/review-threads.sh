#!/usr/bin/env bash
set -euo pipefail

# review-threads.sh — Lists the threads cold reviews opened on a PR, with every
# reply and whether each thread is resolved, so whoever actions a review
# (ACTION.md) can work through all of them.
#
# Usage: bash review-threads.sh <PR_URL> [REVIEW_ID]
#
# Without REVIEW_ID it lists the threads of every review whose body has a
# loop-review line (lib/cold-reviews.jq), which is every cold review on the
# PR, from every round. A re-review judges earlier findings on their own
# threads rather than opening new ones, so those threads have to be listed
# too. "review" is then the
# newest of those reviews. With REVIEW_ID it lists that one review's threads.
#
# Works against github.com and GitHub Enterprise Server: the host comes from
# the URL. Comments and replies come from the REST API. Whether a thread is
# resolved needs GraphQL; where the host or a proxy refuses GraphQL, each
# thread's "resolved" is null and "resolvedKnown" is false.
#
# Outputs one JSON object:
#   {
#     "pr":     { host, owner, repo, number },
#     "review": { id, url, commit, body, submittedAt },
#     "resolvedKnown": true | false,
#     "rounds": { full, delta },
#     "threads": [ { commentId, reviewId, path, line, side, label,
#                    originalLabel, sweep, body, url,
#                    resolved, replies: [ { id, author, body, createdAt } ] } ]
#   }
# "label" is "blocking", "non-blocking" or null, read from the comment's
# opening "**blocking**" or "**non-blocking**", unless a reply from the
# account that posted the finding opens with "**now non-blocking**" or
# "**now blocking**": the newest such reply's label then wins (REVIEW.md: From
# round 3). Anyone else's reply never changes it. "originalLabel" is the
# comment's own.
# "sweep" is true when the comment's opening line ends with "· sweep" (the
# reviewer's mark, REVIEW.md: How to write a finding) and "label" is
# "non-blocking": only such a finding may be recorded and closed (ACTION.md).
# The mark doesn't count on a finding whose opening line names a correctness,
# async, concurrency, resource or security category, which REVIEW.md never
# marks, or on a comment edited after it was posted ("updated_at" more than 60
# seconds after "created_at", or either missing or unreadable): the reviewer and the
# author often post as one account, so an edit could add the mark. The host
# stamps a review's comments up to a second or so apart, hence the margin.
# "commentId" is the comment to reply to and the one resolve-thread.sh takes.
# "reviewId" is the review that opened the thread. Replies are oldest first.
# "submittedAt" and "createdAt" are the host's UTC timestamps, so a reply
# posted after the review compares later as a string. A reviewer posts its
# re-labels before its review (REVIEW.md: From round 3), so a re-label newer
# than the newest cold review came from a reviewer that posted none.
# "rounds" counts every cold review on the PR, whatever REVIEW_ID says
# (lib/cold-reviews.jq): "full" is the round the newest full review was, which
# ACTION.md's "From round 3" turns on.
#
# Requires: gh (authenticated), jq

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JQ_LIB="$SCRIPT_DIR/lib"

die() { echo "Error: $1" >&2; exit 1; }

[[ $# -eq 1 || $# -eq 2 ]] || { echo "Usage: bash review-threads.sh <PR_URL> [REVIEW_ID]" >&2; exit 1; }
PR_URL="$1"
REVIEW_ID="${2:-}"
[[ -z "$REVIEW_ID" || "$REVIEW_ID" =~ ^[0-9]+$ ]] || die "REVIEW_ID must be a number, got '$REVIEW_ID'"

url_no_scheme="${PR_URL#*://}"
if [[ ! "$url_no_scheme" =~ ^([^/]+)/([^/]+)/([^/]+)/pull/([0-9]+) ]]; then
  die "Invalid PR URL: $PR_URL (expected https://<host>/owner/repo/pull/123)"
fi
HOST="${BASH_REMATCH[1]}"
OWNER="${BASH_REMATCH[2]}"
REPO="${BASH_REMATCH[3]}"
NUM="${BASH_REMATCH[4]}"

command -v gh >/dev/null 2>&1 || die "gh CLI is not installed"
command -v jq >/dev/null 2>&1 || die "jq is not installed"
[[ -f "$JQ_LIB/cold-reviews.jq" ]] || die "missing helper: $JQ_LIB/cold-reviews.jq"

api() { gh api --hostname "$HOST" "$@"; }
# GH_REPO for the GraphQL call below: the host only off github.com.
GQL_REPO="$OWNER/$REPO"
[[ "$(printf '%s' "$HOST" | tr '[:upper:]' '[:lower:]')" == github.com ]] || GQL_REPO="$HOST/$GQL_REPO"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# pages <endpoint> <out>: every page of a list endpoint, as one JSON array.
# Pages by number rather than --paginate, which some proxies cut short.
pages() {
  local page=1 got
  echo '[]' >"$2"
  while :; do
    api "$1?per_page=100&page=$page" >"$TMP/page" \
      || die "could not read $1 on $HOST. If gh isn't signed in there, run 'gh auth login --hostname $HOST'. If it says \"Resource not accessible\", the token gh uses for $HOST can't reach $OWNER/$REPO or lacks a permission: check it with 'gh auth status --hostname $HOST'."
    got=$(jq 'length' "$TMP/page")
    jq -s '.[0] + .[1]' "$2" "$TMP/page" >"$TMP/merged" && mv "$TMP/merged" "$2"
    [[ "$got" -lt 100 ]] && break
    page=$((page + 1))
  done
}

# --- The review(s) ---
pages "repos/$OWNER/$REPO/pulls/$NUM/reviews" "$TMP/reviews.json"
jq -L "$JQ_LIB" 'include "cold-reviews"; rounds' "$TMP/reviews.json" >"$TMP/rounds.json"
if [[ -n "$REVIEW_ID" ]]; then
  jq --argjson id "$REVIEW_ID" '[.[] | select(.id == $id)] | .[0] // empty' "$TMP/reviews.json" >"$TMP/review.json"
  [[ -s "$TMP/review.json" ]] || die "no review $REVIEW_ID on PR #$NUM"
  echo "[$REVIEW_ID]" >"$TMP/review-ids.json"
else
  jq -L "$JQ_LIB" 'include "cold-reviews"; [.[] | select(is_cold_review)] | sort_by(.submitted_at // "")' \
    "$TMP/reviews.json" >"$TMP/loop-reviews.json"
  jq '.[-1] // empty' "$TMP/loop-reviews.json" >"$TMP/review.json"
  [[ -s "$TMP/review.json" ]] || die "no review with a loop-review line on PR #$NUM; pass the review's ID"
  jq '[.[].id]' "$TMP/loop-reviews.json" >"$TMP/review-ids.json"
fi

# --- Every review comment and reply on the PR ---
pages "repos/$OWNER/$REPO/pulls/$NUM/comments" "$TMP/all-comments.json"

# --- Resolved state, where GraphQL is allowed ---
# Maps each thread's first comment ID to whether the thread is resolved.
echo '{}' >"$TMP/resolved.json"
resolved_known=true
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
QUERY='query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { isResolved comments(first: 1) { nodes { databaseId } } }
      }
    }
  }
}'
# A GraphQL call names no repo, and some hosts wrap gh to pick a token per
# repo, reading GH_REPO before the folder's origin (ACTION.md). Outside a
# checkout of this repo, such a wrapper can pick another owner's token, which
# GitHub refuses with "Resource not accessible by personal access token". So
# this call carries GH_REPO naming the PR's repo, as <owner>/<repo> on
# github.com and <host>/<owner>/<repo> elsewhere. Plain gh reads GH_REPO only
# for a call that names no repo ({owner}/{repo} placeholders, or gh pr with no
# --repo), so there it changes nothing.
after=""
while :; do
  args=(graphql -f "query=$QUERY" -f "owner=$OWNER" -f "name=$REPO" -F "number=$NUM")
  [[ -n "$after" ]] && args+=(-f "after=$after")
  if ! GH_REPO="$GQL_REPO" gh api --hostname "$HOST" "${args[@]}" >"$TMP/threads.json" 2>"$TMP/graphql.err" \
    || ! jq -e '.data.repository.pullRequest.reviewThreads' "$TMP/threads.json" >/dev/null 2>&1; then
    resolved_known=false
    echo "Note: GraphQL was refused or failed, so resolved states are unknown:" >&2
    sed 's/^/  /' "$TMP/graphql.err" >&2
    break
  fi
  jq -s '.[0] + ([.[1].data.repository.pullRequest.reviewThreads.nodes[]
      | {key: ((.comments.nodes[0].databaseId // 0) | tostring), value: .isResolved}] | from_entries)' \
    "$TMP/resolved.json" "$TMP/threads.json" >"$TMP/merged" && mv "$TMP/merged" "$TMP/resolved.json"
  [[ $(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' "$TMP/threads.json") == true ]] || break
  after=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' "$TMP/threads.json")
done

jq -n -L "$JQ_LIB" \
  --arg host "$HOST" --arg owner "$OWNER" --arg repo "$REPO" --argjson number "$NUM" \
  --argjson known "$resolved_known" \
  --slurpfile review "$TMP/review.json" \
  --slurpfile ids "$TMP/review-ids.json" \
  --slurpfile all "$TMP/all-comments.json" \
  --slurpfile resolved "$TMP/resolved.json" \
  --slurpfile rounds "$TMP/rounds.json" '
  include "cold-reviews";
  def finding_label: if test("^\\s*\\*\\*blocking\\*\\*") then "blocking"
             elif test("^\\s*\\*\\*non-blocking\\*\\*") then "non-blocking"
             else null end;
  def sweep_mark: (split("\n")[0] | test("·\\s*sweep\\s*$"));
  def never_swept: (split("\n")[0] | test("·[^·]*?\\b(correctness|async|concurrency|resources?|security)(\\s|/|·|$)"; "i"));
  def edited: try (((.updated_at | fromdateiso8601) - (.created_at | fromdateiso8601)) > 60) catch true;
  {
    pr: {host: $host, owner: $owner, repo: $repo, number: $number},
    review: ($review[0] | {id, url: .html_url, commit: .commit_id, body: (.body // ""), submittedAt: .submitted_at}),
    resolvedKnown: $known,
    rounds: $rounds[0],
    threads: [
      $all[0][] | select(.in_reply_to_id == null)
      | select(.pull_request_review_id as $r | $ids[0] | any(.[]; . == $r))
      | . as $c
      | (([$all[0][] | select(.in_reply_to_id == $c.id)
           | select(.user.login == $c.user.login)] | sort_by(.id)
          | map((.body // "") | relabel) | map(select(. != null)) | last)
         // ((.body // "") | finding_label)) as $label
      | {
        commentId: .id,
        reviewId: .pull_request_review_id,
        path, line: (.line // .original_line), side: (.side // "RIGHT"),
        originalLabel: ((.body // "") | finding_label),
        label: $label,
        sweep: ($label == "non-blocking" and ((.body // "") | sweep_mark)
                and (((.body // "") | never_swept) | not) and (edited | not)),
        body: (.body // ""),
        url: .html_url,
        resolved: (if $known then ($resolved[0][(.id | tostring)] // false) else null end),
        replies: [$all[0][] | select(.in_reply_to_id == $c.id)] | sort_by(.id)
                 | map({id, author: .user.login, body: (.body // ""), createdAt: .created_at})
      }
    ]
  }'
