#!/usr/bin/env bash
# Tests for fetch-comments.sh, against a stub gh that logs the GH_REPO each
# GraphQL call carries and answers with one empty page.
# Run from anywhere: plugins/pr-review-handler/tests/run.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
FETCH="$HERE/../skills/pr-review-handler/fetch-comments.sh"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin" "$T/elsewhere"
cat >"$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "api graphql")
    printf '%s\n' "${GH_REPO-<unset>}" >>"$GQL_REPO_LOG"
    cat <<'JSON'
{"data":{"repository":{"pullRequest":{"number":3,"state":"OPEN","title":"t","url":"u","headRefName":"h","baseRefName":"main","isCrossRepository":false,"headRepository":{"nameWithOwner":"acme/relay","url":"u"},"reviewThreads":{"totalCount":0,"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]},"comments":{"nodes":[]},"reviews":{"nodes":[]}}}}}
JSON
    ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 2 ;;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
export GQL_REPO_LOG="$T/gql-repo.log"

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
# gql_repo <pr-url>: runs fetch-comments.sh from a folder that isn't a checkout
# of the PR's repo, with GH_REPO naming another repo, and prints the GH_REPO
# values its GraphQL calls carried.
gql_repo() {
  : >"$GQL_REPO_LOG"
  (cd "$T/elsewhere" && GH_REPO=elsewhere/other bash "$FETCH" "$1" >"$T/out" 2>"$T/err") || echo "exit $?"
  sort -u "$GQL_REPO_LOG" | tr '\n' ' ' | sed 's/ $//'
}

# The GraphQL call names the PR's repo in GH_REPO, over the caller's value
# (issue 164): <owner>/<repo> on github.com, <host>/<owner>/<repo> elsewhere.
expect "names the repo as owner/repo on github.com" "$(gql_repo https://github.com/acme/relay/pull/3)" acme/relay
expect "reads the host case-insensitively" "$(gql_repo https://GitHub.com/acme/relay/pull/3)" acme/relay
expect "names host/owner/repo on another host" "$(gql_repo https://ghe.example.com/acme/relay/pull/3)" ghe.example.com/acme/relay
expect "prints the PR's repo from the URL" "$(jq -r '.pr.owner + "/" + .pr.repo' "$T/out")" acme/relay

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
