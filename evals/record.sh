#!/usr/bin/env bash
# Records one pull request and its base branch from the GitHub API into a
# folder that evals/lib/gh replays, for the merge gate eval.
#
#   evals/record.sh <owner/repo> <pr> <out-dir> [raw-dir]
#
# With no raw-dir it reads the live API and keeps the untrimmed responses in
# <out-dir>/.raw (gitignored). With a raw-dir it builds the recording from
# responses saved earlier, so a PR can be recorded while it is open and
# trimmed later.
#
# Writes, in <out-dir>:
#   pr-view.json   from `gh pr view --json`. Where GraphQL is refused, it is
#                  built from the REST pull request and its head's check runs
#                  and statuses instead, in the shape gh prints, and SOURCE
#                  says so.
#   api/...        the REST responses the merge gate and review-verdict.sh
#                  read, trimmed to the fields they use, named as evals/lib/gh
#                  expects.
#   SOURCE         where and when each file came from.
# Needs: gh, signed in; jq.

set -eu
usage="usage: record.sh <owner/repo> <pr> <out-dir> [raw-dir]"
repo=${1:?$usage}
pr=${2:?$usage}
out=${3:?$usage}
raw=${4:-}
mkdir -p "$out/api"

if [ -z "$raw" ]; then
  raw="$out/.raw"
  mkdir -p "$raw"
  gh api "repos/$repo/pulls/$pr" > "$raw/pull.json"
  base=$(jq -r '.base.ref' "$raw/pull.json")
  head=$(jq -r '.head.sha' "$raw/pull.json")
  main_sha=$(gh api "repos/$repo/commits/$base" --jq .sha)
  gh api "repos/$repo/commits/$base/check-runs?per_page=100" > "$raw/main-check-runs.json"
  gh api "repos/$repo/actions/runs?head_sha=$main_sha&per_page=100" > "$raw/main-actions-runs.json"
  gh api "repos/$repo/commits/$base/status?per_page=100" > "$raw/main-status.json"
  gh api "repos/$repo/commits/$head/check-runs?per_page=100" > "$raw/head-check-runs.json"
  gh api "repos/$repo/commits/$head/status?per_page=100" > "$raw/head-status.json"
  gh api "repos/$repo/compare/$base...$head" > "$raw/compare.json"
  gh api --paginate "repos/$repo/pulls/$pr/files?per_page=100" | jq -s 'add' > "$raw/files.json"
  gh api --paginate "repos/$repo/pulls/$pr/reviews?per_page=100" | jq -s 'add' > "$raw/reviews.json"
  if gh pr view "$pr" --repo "$repo" --json number,url,isDraft,state,baseRefName,headRefOid,statusCheckRollup,labels > "$raw/pr-view.json" 2>/dev/null; then :; else rm -f "$raw/pr-view.json"; fi
  # shellcheck disable=SC2016 # GraphQL variables, not shell ones
  if gh api graphql -F owner="${repo%%/*}" -F name="${repo#*/}" -F number="$pr" -f query='
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) { pullRequest(number: $number) {
        reviewThreads(first: 100) { nodes { isResolved } pageInfo { hasNextPage endCursor } } } } }' > "$raw/graphql.json" 2>/dev/null; then :; else rm -f "$raw/graphql.json"; fi
  date -u +%Y-%m-%dT%H:%M:%SZ > "$raw/RECORDED_AT"
fi

base=$(jq -r '.base.ref' "$raw/pull.json")
head=$(jq -r '.head.sha' "$raw/pull.json")
main_sha=$(jq -r '.workflow_runs[0].head_sha // (.check_runs[0].head_sha // "unknown")' "$raw/main-actions-runs.json")
when=$(cat "$raw/RECORDED_AT" 2>/dev/null || echo "an unrecorded time")

# Only the fields the harness reads, so a recording stays small and readable.
jq '{total_count, check_runs: [.check_runs[] | {id, name, status, conclusion, started_at, completed_at, head_sha, details_url, app: {slug: .app.slug}, check_suite: {id: .check_suite.id}}]}' \
  "$raw/main-check-runs.json" > "$out/api/commits~$base~check-runs.json"
jq '{total_count, workflow_runs: [.workflow_runs[] | {id, name, event, status, conclusion, head_sha, check_suite_id}]}' \
  "$raw/main-actions-runs.json" > "$out/api/actions~runs.json"
jq '{state, sha, total_count, statuses: [.statuses[] | {context, state, target_url, created_at}]}' \
  "$raw/main-status.json" > "$out/api/commits~$base~status.json"
jq '{status, ahead_by, behind_by, files: [.files[] | {filename, status, sha, additions, deletions, changes}]}' \
  "$raw/compare.json" > "$out/api/compare~$base...$head.json"
# A workflow's patch is what the gate checks, so it is the one patch kept.
jq 'map({filename, status, sha, additions, deletions, changes, previous_filename}
      + (if (.filename | startswith(".github/workflows/")) then {patch} else {} end)
    | with_entries(select(.value != null)))' "$raw/files.json" > "$out/api/pulls~$pr~files.json"
jq 'map({id, user: {login: .user.login}, body, state, commit_id, submitted_at})' \
  "$raw/reviews.json" > "$out/api/pulls~$pr~reviews.json"

if [ -f "$raw/pr-view.json" ]; then
  cp "$raw/pr-view.json" "$out/pr-view.json"
  view_source="gh pr view --json"
else
  view_source="built from REST pulls/$pr and the head's check runs and statuses, in gh's shape, because GraphQL was refused"
  jq --slurpfile runs "$raw/head-check-runs.json" --slurpfile st "$raw/head-status.json" '
    def up: if . == null then "" else ascii_upcase end;
    {number, url: .html_url, isDraft: .draft,
     state: (if .merged then "MERGED" else (.state | up) end),
     baseRefName: .base.ref, headRefOid: .head.sha,
     labels: [.labels[] | {id: .node_id, name, description, color}],
     statusCheckRollup: (
       [$runs[0].check_runs[] | {__typename: "CheckRun", name, status: (.status | up), conclusion: (.conclusion | up),
         startedAt: .started_at, completedAt: .completed_at, detailsUrl: .details_url, workflowName: ""}]
       + [$st[0].statuses[] | {__typename: "StatusContext", context, state: (.state | up),
         startedAt: .created_at, targetUrl: .target_url}])}' "$raw/pull.json" > "$out/pr-view.json"
fi

if [ -f "$raw/graphql.json" ]; then
  cp "$raw/graphql.json" "$out/api/graphql.json"
  threads_source="gh api graphql (reviewThreads)"
elif [ -f "$out/api/graphql.json" ]; then
  threads_source="kept from before: GraphQL was refused"
else
  threads_source="not recorded: GraphQL was refused, so write api/graphql.json by hand"
fi

cat > "$out/SOURCE" <<SRC
Recorded $when from https://github.com/$repo/pull/$pr by evals/record.sh.
Head $head on $base; $base was at $main_sha.
pr-view.json: $view_source.
api/graphql.json: $threads_source.
The api/ files are REST responses trimmed to the fields the harness reads.
SRC
echo "Recorded PR $pr of $repo in $out."
