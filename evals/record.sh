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
#   api/INDEX      the exact requests the gate makes, each with its file.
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
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=evals/lib/query-key.sh
. "$here/lib/query-key.sh"
query=$(gate_query "$here/../plugins/agent-loop/harness/merge-gate.sh")
[ -n "$query" ] || { echo "record.sh: can't find the review-threads query in merge-gate.sh" >&2; exit 1; }

# pages <api path> <raw name> <list key>: reads every page of a list that sits
# under <list key>, 100 at a time, into <raw name>.json, <raw name>.2.json and
# so on, so the replay can page them as GitHub did.
pages() {
  local path=$1 name=$2 key=$3 n=1 f
  while :; do
    f="$raw/$name.json"
    [ "$n" = 1 ] || f="$raw/$name.$n.json"
    gh api "$path&per_page=100&page=$n" > "$f"
    [ "$(jq --arg k "$key" '.[$k] | length' "$f")" -ge 100 ] || break
    n=$((n + 1))
  done
}

if [ -z "$raw" ]; then
  raw="$out/.raw"
  mkdir -p "$raw"
  rm -f "$raw"/*.json
  gh api "repos/$repo/pulls/$pr" > "$raw/pull.json"
  base=$(jq -r '.base.ref' "$raw/pull.json")
  head=$(jq -r '.head.sha' "$raw/pull.json")
  # Everything about main is read at this one commit, so a push to main
  # mid-recording can't mix two commits' checks.
  main_sha=$(gh api "repos/$repo/commits/$base" --jq .sha)
  printf '%s\n' "$main_sha" > "$raw/MAIN_SHA"
  pages "repos/$repo/commits/$main_sha/check-runs?" main-check-runs check_runs
  pages "repos/$repo/actions/runs?head_sha=$main_sha" main-actions-runs workflow_runs
  pages "repos/$repo/commits/$main_sha/status?" main-status statuses
  gh api --paginate "repos/$repo/commits/$head/check-runs?per_page=100" | jq -s '{check_runs: (map(.check_runs[]))}' > "$raw/head-check-runs.json"
  gh api --paginate "repos/$repo/commits/$head/status?per_page=100" | jq -s '{statuses: (map(.statuses[]))}' > "$raw/head-status.json"
  gh api "repos/$repo/compare/$base...$head" > "$raw/compare.json"
  gh api --paginate "repos/$repo/pulls/$pr/files?per_page=100" | jq -s 'add' > "$raw/files.json"
  gh api --paginate "repos/$repo/pulls/$pr/reviews?per_page=100" | jq -s 'add' > "$raw/reviews.json"
  if gh pr view "$pr" --repo "$repo" --json number,url,isDraft,state,baseRefName,headRefOid,statusCheckRollup,labels,mergeable,mergeStateStatus > "$raw/pr-view.json" 2>/dev/null; then :; else rm -f "$raw/pr-view.json"; fi
  # The gate's own query, so the recording answers exactly what it asks.
  if gh api graphql -F owner="${repo%%/*}" -F name="${repo#*/}" -F number="$pr" -f query="$query" > "$raw/graphql.json" 2>/dev/null; then :; else rm -f "$raw/graphql.json"; fi
  date -u +%Y-%m-%dT%H:%M:%SZ > "$raw/RECORDED_AT"
fi

base=$(jq -r '.base.ref' "$raw/pull.json")
head=$(jq -r '.head.sha' "$raw/pull.json")
if [ -f "$raw/MAIN_SHA" ]; then
  main_sha=$(cat "$raw/MAIN_SHA")
else
  main_sha=$(jq -r '.check_runs[0].head_sha // "unknown"' "$raw/main-check-runs.json")
fi
when=$(cat "$raw/RECORDED_AT" 2>/dev/null || echo "an unrecorded time")

# Only the fields the harness reads, so a recording stays small and readable.
# trim_pages <raw name> <recorded name> <filter>: each raw page, trimmed.
trim_pages() {
  local f name
  for f in "$raw/$1.json" "$raw/$1".[0-9]*.json; do
    [ -f "$f" ] || continue
    name=${f#"$raw/$1"}
    jq "$3" "$f" > "$out/api/$2$name"
  done
}
# graphql.json may be hand-written, so it is the one file kept.
find "$out/api" -name '*.json' ! -name graphql.json -delete 2>/dev/null || true
trim_pages main-check-runs "commits~$base~check-runs" \
  '{total_count, check_runs: [.check_runs[] | {id, name, status, conclusion, started_at, completed_at, head_sha, details_url, app: {slug: .app.slug}, check_suite: {id: .check_suite.id}}]}'
trim_pages main-actions-runs actions~runs \
  '{total_count, workflow_runs: [.workflow_runs[] | {id, name, event, status, conclusion, head_sha, check_suite_id}]}'
trim_pages main-status "commits~$base~status" \
  '{state, sha, total_count, statuses: [.statuses[] | {context, state, target_url, created_at}]}'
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
     mergeable: (if .mergeable == true then "MERGEABLE" elif .mergeable == false then "CONFLICTING" else "UNKNOWN" end),
     mergeStateStatus: (if .mergeable_state == null then "UNKNOWN" else (.mergeable_state | ascii_upcase) end),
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

# The exact requests the gate makes, each with the recording that answers it.
# evals/lib/gh answers only these, so a request the gate stops making, or makes
# differently, fails the evals instead of being answered anyway.
{
  printf 'github.com GET repos/%s/compare/%s...%s\t%s\n' "$repo" "$base" "$head" "compare~$base...$head.json"
  printf 'github.com GET repos/%s/pulls/%s/files?per_page=100\t%s\n' "$repo" "$pr" "pulls~$pr~files.json"
  printf 'github.com GET repos/%s/commits/%s/check-runs?per_page=100\t%s\n' "$repo" "$base" "commits~$base~check-runs.json"
  printf 'github.com GET repos/%s/actions/runs?head_sha=%s&per_page=100\t%s\n' "$repo" "$main_sha" "actions~runs.json"
  printf 'github.com GET repos/%s/commits/%s/status?per_page=100\t%s\n' "$repo" "$base" "commits~$base~status.json"
  printf 'github.com GET repos/%s/pulls/%s/reviews?per_page=100\t%s\n' "$repo" "$pr" "pulls~$pr~reviews.json"
  printf 'github.com POST graphql name=%s number=%s owner=%s %s\t%s\n' "${repo#*/}" "$pr" "${repo%%/*}" "$(query_key "$query")" "graphql.json"
} > "$out/api/INDEX"

cat > "$out/SOURCE" <<SRC
Recorded $when from https://github.com/$repo/pull/$pr by evals/record.sh.
Head $head on $base; $base was at $main_sha.
pr-view.json: $view_source.
api/graphql.json: $threads_source.
The api/ files are REST responses trimmed to the fields the harness reads.
SRC
echo "Recorded PR $pr of $repo in $out."
