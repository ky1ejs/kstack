# cold-reviews.jq: what fetch-pr.sh and review-threads.sh agree a cold review
# is, and how they count rounds. Load it with `jq -L <this dir>` and
# `include "cold-reviews";`.
#
# A cold review is a review whose body has a loop-review line (REVIEW.md:
# Summary), well formed or not. The pattern is the one agent-loop's
# review-verdict.sh uses, so a round here and a counted review there are the
# same reviews: the line inside an HTML comment, or bare at the start of a line.

def loop_line_pattern: "<!--\\s*loop-review\\s*:|(^|\\n)\\s*loop-review\\s*:";

def is_cold_review: (.body // "") | test(loop_line_pattern);

# The review's scope: "delta" for a delta check, "full" for every other cold
# review, including one whose line won't parse.
def scope:
  ([(.body // "") | match("loop-review\\s*:\\s*(\\{[^}]*\\})"; "g") | .captures[0].string] | last) as $line
  | (if $line == null then null else (try ($line | fromjson | .scope) catch null) end)
  | if . == "delta" then "delta" else "full" end;

# rounds: from an array of reviews as the host's REST API lists them
# (repos/<owner>/<repo>/pulls/<n>/reviews), {"full": <n>, "delta": <n>}. Each
# full review is one round, so the next full review is round full + 1.
def rounds:
  [ .[] | select(is_cold_review) | scope ]
  | {full: map(select(. == "full")) | length, delta: map(select(. == "delta")) | length};

# A reviewer's reply that changes a finding's label opens with
# "**now non-blocking**" or "**now blocking**" (REVIEW.md: From round 3).
# relabel: the label such an opening gives, or null.
def relabel:
  if test("^\\s*\\*\\*now non-blocking\\*\\*") then "non-blocking"
  elif test("^\\s*\\*\\*now blocking\\*\\*") then "blocking"
  else null end;
