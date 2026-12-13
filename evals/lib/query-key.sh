# shellcheck shell=bash
# Shared by evals/lib/gh and evals/record.sh, so a recording and its replay
# name a GraphQL query the same way.

# query_key <query text>: the query as a request field, query=<checksum>. Runs
# of spaces, tabs and newlines count as one space, so indenting the query
# differently keeps its key; changing a field, an argument or a name changes it.
query_key() {
  printf '%s' "$1" | tr '\t\n' '  ' | tr -s ' ' | sed 's/^ //; s/ $//' | cksum | awk '{ print "query=" $1 }'
}

# gate_query <merge-gate.sh>: the review-threads query the gate sends, read
# from between its -f query=' and the closing quote.
gate_query() {
  awk -v q="'" '
    !f && index($0, "-f query=" q) { f = 1; $0 = substr($0, index($0, "-f query=" q) + 10) }
    f { i = index($0, q); if (i) { print substr($0, 1, i - 1); exit } print }' "$1"
}
