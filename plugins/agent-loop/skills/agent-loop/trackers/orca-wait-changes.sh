#!/usr/bin/env bash
# Waits until Orca's change feed shows a change to the items you watch, prints
# it and exits (orca.md, "Waiting for a change"). Run it in the background
# where your harness wakes you when a background command ends, so that no
# agent polls Orca in its own turns: an agent's cached context expires while
# it waits, and its next step pays to read it all again. It does for Orca what
# harness/wait-checks.sh does for CI.
#
# It reads the feed with Orca's GraphQL `changes` query, after a cursor, every
# interval. The first read has no cursor: Orca answers with the current one
# and no events, so only changes after it count. The cursor from every answer
# is saved, empty ones too, so a wait started again on the same workspace and
# filters, or on fewer of them, carries on where the last one stopped and
# misses nothing in between. A wait that adds an ID or an event type, or moves
# to another workspace, starts from Orca's current cursor, so read the items it
# watches once after starting it. Events Orca deleted before they were read (it
# keeps a week) can't be listed, so the script says so and the items need
# reading again.
#
# Prints a first line, then one line per matching event, oldest first:
#   orca <workspace> changed <events> at <cursor>
#   orca <workspace> missed events at <cursor>
#   orca <workspace> cursor reset at <cursor>
#   orca <workspace> no change after <minutes>m at <cursor>
#   event <cursor> <EVENT> <occurredAt> task <id> project <id> decision <id>
# An event line has "-" for an id the event isn't about. It leaves out the
# event's data: read the item itself for its state.
# Exit 0 when a watched item changed, 1 when events were missed or the saved
# cursor was refused, so every watched item needs reading again, 3 when the
# time ran out first, 2 when the feed can't be read (the reason goes to
# stderr): at once when Orca refuses the sign-in, the workspace or an ID, and
# after three failed reads in a row otherwise. 64 on a usage error.
#
# Usage: orca-wait-changes.sh <workspace-id> [--decision <id>]... [--task <id>]...
#          [--project <id>]... [--event <TYPE>]... [--ignore-author-label <label>]
#          [--ignore-write <id>@<updatedAt>]...
# Watch at least one decision, task or project, by ID rather than display ID:
# a display ID stops matching once its task is deleted or the workspace's slug
# changes. IDs of different kinds match any of them; --event narrows that to
# event types such as DECISION_CHANGED, TASK_CHANGED or COMMENT_ADDED.
# --ignore-author-label skips comments whose author label is <label>, such as
# the caller's own notes, with the changed event the same comment recorded for
# its task, project or decision. The wait goes on past them, so the caller's
# own comments don't wake it.
# --ignore-write skips the TASK_CHANGED, PROJECT_CHANGED or DECISION_CHANGED
# event about the task, project or decision <id> whose data's updatedAt is
# <updatedAt>: the one the caller's own write recorded, with the updatedAt that
# write's reply gave. The feed doesn't say who made a change, but every write
# that changes an item moves its updatedAt, so a later write by anyone else
# carries another one and still ends the wait. A changed event that moves
# nothing, such as the one a comment records, carries the updatedAt of the
# write before it, so one after the caller's write is skipped too; a comment's
# own COMMENT_ADDED still ends the wait.
# ORCA_TOKEN: a session token from Orca's `login` mutation. The tokens the
# /mcp endpoint's OAuth gives don't work on /graphql. Sent in a curl config on
# stdin, so it doesn't show in the process list.
# ORCA_URL: Orca's API (default https://orca-api.fly.dev).
# AGENT_LOOP_ORCA_CURSOR: the cursor file. Default: orca-changes.cursor in the
# loop run's folder while a run is active. Outside a run, with none set, each
# wait starts from Orca's current cursor.
# AGENT_LOOP_ORCA_INTERVAL: seconds between reads (default 30).
# AGENT_LOOP_ORCA_TIMEOUT: seconds to wait in all (default 1800, so the parent
# wakes well inside the hour its cached context lasts).
# Needs: curl, jq.

set -u
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LIB="$SCRIPT_DIR/../../../harness/lib.sh"
AL_RUN_DIR=""
if [ -f "$LIB" ]; then
  # shellcheck source=../../../harness/lib.sh
  . "$LIB"
else
  # The skill copied without the plugin's harness: no run folder, no event log.
  al_find_run_dir() { return 1; }
  al_event() { :; }
fi

usage() {
  echo "usage: orca-wait-changes.sh <workspace-id> [--decision <id>]... [--task <id>]... [--project <id>]... [--event <TYPE>]... [--ignore-author-label <label>] [--ignore-write <id>@<updatedAt>]..." >&2
  exit 64
}

WORKSPACE=${1:-}
case "$WORKSPACE" in ""|-*) usage ;; esac
shift
decisions=()
tasks=()
projects=()
events=()
writes=()
IGNORE_LABEL=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] && [ -n "$2" ] || usage
  case "$1" in
    --decision) decisions+=("$2") ;;
    --task) tasks+=("$2") ;;
    --project) projects+=("$2") ;;
    --event)
      case "$2" in *[!A-Z_]*) echo "orca-wait-changes: an event type is upper case, such as DECISION_CHANGED" >&2; exit 64 ;; esac
      events+=("$2") ;;
    --ignore-author-label) IGNORE_LABEL=$2 ;;
    --ignore-write)
      # An ID, then @ and an ISO time as Orca writes it, such as
      # 2026-12-19T10:04:05.123Z.
      case "$2" in
        @*|*@|*@*@*|*@*[!0-9TZ:.+-]*) echo "orca-wait-changes: --ignore-write takes <id>@<updatedAt>, such as d1@2026-12-19T10:04:05.123Z" >&2; exit 64 ;;
        *@*) writes+=("$2") ;;
        *) echo "orca-wait-changes: --ignore-write takes <id>@<updatedAt>, such as d1@2026-12-19T10:04:05.123Z" >&2; exit 64 ;;
      esac ;;
    *) usage ;;
  esac
  shift 2
done
if [ ${#decisions[@]} -eq 0 ] && [ ${#tasks[@]} -eq 0 ] && [ ${#projects[@]} -eq 0 ]; then
  echo "orca-wait-changes: watch at least one --decision, --task or --project; the whole workspace would wake you on every change" >&2
  exit 64
fi
# Orca takes at most 100 IDs of each kind.
if [ ${#decisions[@]} -gt 100 ] || [ ${#tasks[@]} -gt 100 ] || [ ${#projects[@]} -gt 100 ]; then
  echo "orca-wait-changes: Orca takes at most 100 IDs of each kind" >&2
  exit 64
fi

INTERVAL=${AGENT_LOOP_ORCA_INTERVAL:-30}
TIMEOUT=${AGENT_LOOP_ORCA_TIMEOUT:-1800}
case "$INTERVAL$TIMEOUT" in
  *[!0-9]*) echo "orca-wait-changes: AGENT_LOOP_ORCA_INTERVAL and AGENT_LOOP_ORCA_TIMEOUT take whole seconds" >&2; exit 64 ;;
esac
URL=${ORCA_URL:-https://orca-api.fly.dev}
URL=${URL%/}
for tool in curl jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "orca-wait-changes: $tool is not installed" >&2; exit 2; }
done
if [ -z "${ORCA_TOKEN:-}" ]; then
  echo "orca-wait-changes: set ORCA_TOKEN to a session token from Orca's login mutation" >&2
  exit 2
fi
case "$ORCA_TOKEN" in
  *[!A-Za-z0-9._~+/=-]*) echo "orca-wait-changes: ORCA_TOKEN holds characters a bearer token can't" >&2; exit 2 ;;
esac

al_find_run_dir "$PWD" || AL_RUN_DIR=""
CURSOR_FILE=${AGENT_LOOP_ORCA_CURSOR:-}
if [ -z "$CURSOR_FILE" ] && [ -n "$AL_RUN_DIR" ] && [ -d "$AL_RUN_DIR" ]; then
  CURSOR_FILE="$AL_RUN_DIR/orca-changes.cursor"
fi

# The query and the filters, built once. Each list is a JSON array of strings,
# or null to leave the argument out.
json_list() {
  if [ $# -eq 0 ]; then echo null; else printf '%s\n' "$@" | jq -R . | jq -cs .; fi
}
FILTERS=$(jq -cn \
  --arg w "$WORKSPACE" \
  --argjson d "$(json_list ${decisions[@]+"${decisions[@]}"})" \
  --argjson t "$(json_list ${tasks[@]+"${tasks[@]}"})" \
  --argjson p "$(json_list ${projects[@]+"${projects[@]}"})" \
  --argjson e "$(json_list ${events[@]+"${events[@]}"})" \
  '{w: $w, decisionIds: $d, taskIds: $t, projectIds: $p, events: $e}') || exit 2
# The caller's own writes to skip, as {id, at}. Not part of the filters: they
# change what is printed, not what is read.
WRITES=$(json_list ${writes[@]+"${writes[@]}"} | jq -c 'if . == null then [] else map(split("@") | {id: .[0], at: .[1]}) end') || exit 2

# The cursor file's first line holds the cursor and a fingerprint of the
# workspace and the filters it was read with, and its second line the filters
# themselves. A cursor read with other filters has moved past events those
# filters skipped, so a wait that adds an ID or an event type starts from
# Orca's current cursor instead, and the new list's items need one read from
# the caller (orca.md). A wait on fewer IDs or event types keeps the cursor:
# whatever the smaller list matches, the larger one matched too, so nothing it
# matches was skipped. Neither depends on the order of the IDs.
SORTED=$(printf '%s' "$FILTERS" | jq -cS 'map_values(if type == "array" then sort else . end)') || exit 2
WATCH=$(printf '%s' "$SORTED" | cksum | cut -d' ' -f1) || exit 2
cursor=""
if [ -n "$CURSOR_FILE" ] && [ -f "$CURSOR_FILE" ]; then
  saved=$(head -n 1 "$CURSOR_FILE")
  saved_filters=$(sed -n 2p "$CURSOR_FILE")
  case "$saved" in
    *" $WATCH") cursor=${saved% *} ;;
    *" "*)
      # Each kind of ID, and the event types, no more than were saved. No
      # event types means all of them.
      if [ -n "$saved_filters" ] && jq -en --argjson s "$saved_filters" --argjson n "$SORTED" '
          def within($k): (($n[$k] // []) - ($s[$k] // [])) == [];
          $s.w == $n.w and within("decisionIds") and within("taskIds") and within("projectIds")
          and ($s.events == null or ($n.events != null and within("events")))' >/dev/null 2>&1; then
        cursor=${saved%% *}
      fi ;;
  esac
  case "$cursor" in *[!0-9]*) cursor="" ;; esac
fi
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
QUERY='query($w: ID!, $after: String, $events: [WebhookEventType!], $taskIds: [ID!], $projectIds: [ID!], $decisionIds: [ID!]) { changes(workspaceId: $w, after: $after, events: $events, taskIds: $taskIds, projectIds: $projectIds, decisionIds: $decisionIds, first: 200) { events { cursor event occurredAt taskId projectId decisionId data } cursor hasMore missedEvents } }'

# read_feed <after>: one call. Sets ANSWER to the changes object and returns 0;
# otherwise sets ERROR, and ERROR_CODE to the GraphQL error code if any, and
# returns 1.
read_feed() {
  local body out http
  ANSWER=""
  ERROR=""
  ERROR_CODE=""
  body=$(jq -cn --arg q "$QUERY" --argjson f "$FILTERS" --arg after "$1" \
    '{query: $q, variables: ($f + {after: (if $after == "" then null else $after end)})}') || { ERROR="couldn't build the query"; return 1; }
  # curl's own error goes to a file of its own: on a failure it still prints
  # the -w trailer, 000, on stdout.
  if ! out=$(printf 'header = "Authorization: Bearer %s"\n' "$ORCA_TOKEN" \
      | curl -sS -K - -X POST -H 'Content-Type: application/json' --max-time 30 \
          --data-binary "$body" -w '\n%{http_code}' "$URL/graphql" 2>"$CURL_ERR"); then
    ERROR=$(tail -n 1 "$CURL_ERR")
    [ -n "$ERROR" ] || ERROR="curl failed"
    return 1
  fi
  http=$(printf '%s\n' "$out" | tail -n 1)
  out=$(printf '%s\n' "$out" | sed '$d')
  ERROR_CODE=$(printf '%s' "$out" | jq -r '.errors[0].extensions.code // empty' 2>/dev/null)
  if printf '%s' "$out" | jq -e '(.errors | length) > 0' >/dev/null 2>&1; then
    ERROR="HTTP $http: $(printf '%s' "$out" | jq -r '[.errors[].message] | join("; ")' 2>/dev/null)"
    return 1
  fi
  if [ "$http" != 200 ]; then
    ERROR="HTTP $http: $(printf '%s' "$out" | head -c 200)"
    return 1
  fi
  if ! ANSWER=$(printf '%s' "$out" | jq -ce '.data.changes | select(type == "object" and (.cursor | type) == "string")' 2>/dev/null); then
    ERROR="HTTP $http: no change feed in the answer: $(printf '%s' "$out" | head -c 200)"
    ANSWER=""
    return 1
  fi
  return 0
}

# save_cursor: saves $cursor. The script calls it only once the events up to it
# are printed, or none needs printing, so a wait stopped between two reads
# leaves the cursor before any event it read and didn't print.
save_cursor() {
  [ -n "$CURSOR_FILE" ] || return 0
  if ! { printf '%s %s\n%s\n' "$cursor" "$WATCH" "$SORTED" > "$CURSOR_FILE.tmp.$$" && mv -f "$CURSOR_FILE.tmp.$$" "$CURSOR_FILE"; }; then
    rm -f "$CURSOR_FILE.tmp.$$"
    echo "orca-wait-changes: couldn't save the cursor to $CURSOR_FILE" >&2
  fi
}

CURL_ERR=$(mktemp "${TMPDIR:-/tmp}/orca-wait-changes.XXXXXX") || exit 2
trap 'rm -f "$CURL_ERR"' EXIT
start=$(date +%s)
# finish <exit code> <first line>: prints it with the events found, records it
# in the run's event log with the minutes waited, and exits.
finish() {
  echo "$2"
  [ -z "$found" ] || printf '%s\n' "$found"
  save_cursor
  al_event orca_wait workspace "$WORKSPACE" result "$2" minutes "$((($(date +%s) - start) / 60))"
  exit "$1"
}

# event_lines <label> <writes>: an event line for each event in pending, less
# the comments whose author label is <label>, the changed event each of those
# recorded, and the changed events that <writes> (a JSON list of {id, at})
# names by item and updatedAt. A comment records its task's, project's or
# decision's changed event first, in the same write, so that event comes just
# before it, at the same time. An empty <label> and an empty list skip nothing,
# and nor does an event whose data isn't a JSON object: it is printed.
event_lines() {
  printf '%s' "$pending" | jq -r --arg skip "$1" --arg writes "$2" '
    def own: $skip != "" and .event == "COMMENT_ADDED"
      and ((((.data // "" | fromjson? // {}) | objects | .authorLabel) // null) == $skip);
    def item: if .event == "DECISION_CHANGED" then .decisionId
      elif .event == "TASK_CHANGED" then .taskId
      elif .event == "PROJECT_CHANGED" then .projectId
      else null end;
    def written: item as $i
      | (((.data // "" | fromjson? // {}) | objects | .updatedAt) // null) as $at
      | $i != null and $at != null and ([$writes | fromjson | .[] | select(.id == $i and .at == $at)] | length) > 0;
    def recorded_by($c): .occurredAt == $c.occurredAt
      and (.cursor | tonumber? // -1) == ($c.cursor | tonumber? // -1) - 1
      and (($c.decisionId != null and .event == "DECISION_CHANGED" and .decisionId == $c.decisionId)
        or ($c.taskId != null and .event == "TASK_CHANGED" and .taskId == $c.taskId)
        or ($c.projectId != null and .event == "PROJECT_CHANGED" and .projectId == $c.projectId));
    [.[] | select(own)] as $own
    | .[] | . as $e
    | select((own | not) and (written | not) and ([$own[] | select(. as $c | $e | recorded_by($c))] | length) == 0)
    | "event \(.cursor) \(.event) \(.occurredAt) task \(.taskId // "-") project \(.projectId // "-") decision \(.decisionId // "-")"'
}

found=""
pending="[]"
nfound=0
missed=0
read_fails=0
while :; do
  if ! read_feed "$cursor"; then
    # A saved cursor Orca refuses, such as one past its newest event after a
    # restore of its database: start again from Orca's current cursor,
    # and have the items read again, since what happened in between is unknown.
    if [ "$ERROR_CODE" = BAD_USER_INPUT ] && [ -n "$cursor" ] && read_feed ""; then
      cursor=$(printf '%s' "$ANSWER" | jq -r .cursor)
      finish 1 "orca $WORKSPACE cursor reset at $cursor"
    fi
    # Orca refused the sign-in, the workspace or an ID: no retry will change that.
    case "$ERROR_CODE:$ERROR" in
      UNAUTHENTICATED:*|FORBIDDEN:*|NOT_FOUND:*|BAD_USER_INPUT:*|*"HTTP 401"*|*"HTTP 403"*) read_fails=2 ;;
    esac
    read_fails=$((read_fails + 1))
    if [ "$read_fails" -ge 3 ]; then
      printf 'orca-wait-changes: couldn'\''t read the change feed of workspace %s: %s\n' "$WORKSPACE" "$ERROR" >&2
      exit 2
    fi
    sleep "$INTERVAL"
    continue
  fi
  read_fails=0
  had_cursor=$cursor
  cursor=$(printf '%s' "$ANSWER" | jq -r .cursor)
  if [ -n "$had_cursor" ]; then
    # On stdin, since a page of events can be longer than one argument may be.
    pending=$(printf '%s\n%s\n' "$pending" "$ANSWER" | jq -cs '.[0] + (.[1].events // [])') || exit 2
    nfound=$(printf '%s' "$pending" | jq length)
    if [ "$(printf '%s' "$ANSWER" | jq -r .missedEvents)" = true ]; then missed=1; fi
    # More matched than one answer holds: read on at once, up to 1,000 events.
    # Past that, report what is in hand; the cursor saved carries on from it.
    if [ "$(printf '%s' "$ANSWER" | jq -r .hasMore)" = true ] && [ "$nfound" -lt 1000 ]; then continue; fi
  fi
  if [ "$nfound" -gt 0 ]; then
    found=$(event_lines "$IGNORE_LABEL" "$WRITES") || found=$(event_lines "" "[]")
  fi
  if [ "$missed" = 1 ]; then finish 1 "orca $WORKSPACE missed events at $cursor"; fi
  if [ -n "$found" ]; then
    finish 0 "orca $WORKSPACE changed $(printf '%s\n' "$found" | wc -l | tr -d ' ') at $cursor"
  fi
  # No events, or only skipped ones: save the cursor past them and wait on.
  save_cursor
  pending="[]"
  nfound=0
  now=$(date +%s)
  if [ $((now - start + INTERVAL)) -gt "$TIMEOUT" ]; then
    finish 3 "orca $WORKSPACE no change after $(((now - start) / 60))m at $cursor"
  fi
  sleep "$INTERVAL"
done
