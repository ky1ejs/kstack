#!/usr/bin/env bash
set -euo pipefail

# resolve-thread.sh — Resolves the review thread that starts with one comment.
#
# Usage: bash resolve-thread.sh <PR_URL> <COMMENT_ID>
#
# COMMENT_ID is the thread's first comment, the "commentId" review-threads.sh
# prints. Resolving a thread is only possible through GraphQL, so this finds
# the thread's node ID with a query and resolves it with a mutation.
#
# Exit codes:
#   0  resolved now, or already resolved
#   1  bad arguments, or no thread starts with that comment
#   3  the host or a proxy refused or failed the GraphQL call; its message is
#      on stderr. Nothing was resolved. ACTION.md says what to do then.
#
# Requires: gh (authenticated), jq

die() { echo "Error: $1" >&2; exit "${2:-1}"; }

[[ $# -eq 2 ]] || { echo "Usage: bash resolve-thread.sh <PR_URL> <COMMENT_ID>" >&2; exit 1; }
PR_URL="$1"
COMMENT_ID="$2"
[[ "$COMMENT_ID" =~ ^[0-9]+$ ]] || die "COMMENT_ID must be a number, got '$COMMENT_ID'"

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

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# A GraphQL call names no repo, and some hosts wrap gh to pick a token per
# repo, reading GH_REPO before the folder's origin (ACTION.md). Outside a
# checkout of this repo, such a wrapper can pick another owner's token, which
# GitHub refuses with "Resource not accessible by personal access token". So
# GraphQL calls carry GH_REPO naming the PR's repo, as <owner>/<repo> on
# github.com and <host>/<owner>/<repo> elsewhere. Plain gh reads GH_REPO only
# for a call that names no repo ({owner}/{repo} placeholders, or gh pr with no
# --repo), so there it changes nothing.
GQL_REPO="$OWNER/$REPO"
[[ "$(printf '%s' "$HOST" | tr '[:upper:]' '[:lower:]')" == github.com ]] || GQL_REPO="$HOST/$GQL_REPO"

# graphql <out> <args...>: runs one GraphQL call; exits 3 if it is refused.
graphql() {
  local out="$1"; shift
  if ! GH_REPO="$GQL_REPO" gh api --hostname "$HOST" graphql "$@" >"$out" 2>"$TMP/err" \
    || jq -e '.errors' "$out" >/dev/null 2>&1; then
    echo "GraphQL call to $HOST was refused or failed; nothing was resolved:" >&2
    cat "$TMP/err" >&2
    jq -r '.errors[]?.message // empty' "$out" 2>/dev/null >&2 || true
    if grep -qi 'not accessible' "$TMP/err" "$out" 2>/dev/null; then
      echo "The token gh uses for $HOST can't reach $OWNER/$REPO or lacks the permission to resolve its threads. Check it with 'gh auth status --hostname $HOST'." >&2
    fi
    exit 3
  fi
}

# shellcheck disable=SC2016 # GraphQL variables, not shell ones
QUERY='query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { id isResolved comments(first: 1) { nodes { databaseId } } }
      }
    }
  }
}'

thread=""
resolved=""
after=""
while :; do
  args=(-f "query=$QUERY" -f "owner=$OWNER" -f "name=$REPO" -F "number=$NUM")
  [[ -n "$after" ]] && args+=(-f "after=$after")
  graphql "$TMP/threads.json" "${args[@]}"
  match=$(jq -c --argjson id "$COMMENT_ID" \
    '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.comments.nodes[0].databaseId == $id)] | .[0] // empty' \
    "$TMP/threads.json")
  if [[ -n "$match" ]]; then
    thread=$(jq -r '.id' <<<"$match")
    resolved=$(jq -r '.isResolved' <<<"$match")
    break
  fi
  [[ $(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' "$TMP/threads.json") == true ]] || break
  after=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' "$TMP/threads.json")
done

[[ -n "$thread" ]] || die "no review thread on PR #$NUM starts with comment $COMMENT_ID"

if [[ "$resolved" == true ]]; then
  echo "Thread for comment $COMMENT_ID was already resolved."
  exit 0
fi

# shellcheck disable=SC2016 # GraphQL variables, not shell ones
MUTATION='mutation($thread: ID!) { resolveReviewThread(input: {threadId: $thread}) { thread { isResolved } } }'
graphql "$TMP/resolve.json" -f "query=$MUTATION" -f "thread=$thread"
[[ $(jq -r '.data.resolveReviewThread.thread.isResolved' "$TMP/resolve.json") == true ]] \
  || die "GitHub didn't report the thread for comment $COMMENT_ID as resolved" 3
echo "Resolved the thread for comment $COMMENT_ID."
