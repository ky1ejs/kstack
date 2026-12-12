# rounds.jq: counts the cold reviews on a PR, from its reviews as the host's
# REST API lists them (repos/<owner>/<repo>/pulls/<n>/reviews).
#
# A cold review is a review whose body has a loop-review line (REVIEW.md:
# Summary). A delta check carries "scope": "delta" in that line; every other
# cold review is a full review, including one whose line won't parse. Each
# full review is one round, so the next full review is round full + 1.
#
# Input: an array of reviews. Output: {"full": <n>, "delta": <n>}.

def scope:
  ([(.body // "") | match("<!--\\s*loop-review\\s*:\\s*(\\{[^}]*\\})\\s*-->"; "g") | .captures[0].string] | last) as $line
  | (if $line == null then null else (try ($line | fromjson | .scope) catch null) end)
  | if . == "delta" then "delta" else "full" end;

[ .[] | select((.body // "") | test("<!--\\s*loop-review\\s*:")) | scope ]
| {full: map(select(. == "full")) | length, delta: map(select(. == "delta")) | length}
