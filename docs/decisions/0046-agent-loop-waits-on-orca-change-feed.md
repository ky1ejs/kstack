# 0046: In Orca, the agent loop waits for answers with a script on Orca's change feed

Superseded in part by [0052](0052-orca-wait-skips-the-loops-own-writes-by-updated-at.md): the loop's other writes on a watched item, such as a reopen, no longer cost a wake, apart from a write whose reply gives no `updatedAt`, such as `link_tasks` on a decision task. The wait skips each by the `updatedAt` the write's reply gave, and decision tasks are watched for `COMMENT_ADDED` too. The rest of 0046 stands.

Date: 2026-12-19

## Context

While a decision is open, the agent loop checks for answers every 5 minutes (0011), and while it waits only on the human, every 10 minutes for an hour (0024). In Orca each check is a `get_decisions` call on the unread decisions (0036), made in the parent's own turn, and every turn rereads the parent's context. Orca can send webhooks, but a loop on a laptop can't receive them. Orca PRs 334 and 336 add a change feed: a GraphQL query that lists a workspace's changes after a cursor, filtered by task, project and decision IDs. 0036 added `harness/wait-answers.sh` for trackers with a command-line read, and left Orca on the check's backoff, since Orca's reads went only through its MCP server. Kyle: "the polling idea is cheaper and as long as the agent makes some script do it like it does with gh then that won't be wasteful of tokens".

## Choice

- `trackers/orca-wait-changes.sh`, beside the Orca guide, polls the feed every 30 seconds for the unread decisions' IDs and exits when one changes, when Orca lost events or refused the saved cursor, or after 30 minutes, like `harness/wait-checks.sh` for CI. The parent runs it in the background where its harness wakes it when a background command ends, and makes the usual check on its end.
- While it runs it stands in for the timed checks and 0036's backoff, which still applies where it can't run. The slow wait's hour still holds.
- The guide's command watches `DECISION_CHANGED` and `COMMENT_ADDED`, since 0044 keeps the loop's notes, and reads the decider's replies, as comments on the decision. A comment wakes the parent to read it at once. The loop's own comments don't: `--ignore-author-label '[loop]'` skips each comment with that author label, which the feed's event data carries, and the `DECISION_CHANGED` the same write records just before it. The loop's other writes on a decision still on the list, such as a reopen, cost one extra wake each, since the feed doesn't say who made a change.
- It keeps its cursor in `orca-changes.cursor` in the run folder, with the workspace, IDs and event types it watched, so a wait started again on the same list, or on part of it, misses nothing in between, and runs one at a time. A wait on a list with a new ID or event type starts from Orca's current cursor, since the old cursor moved past events the old list skipped, and the parent checks once after starting it. A cursor read for a larger list skipped nothing a part of it matches, so dropping a read decision costs no check.
- It signs in with `ORCA_TOKEN`, a session token from Orca's `login`, since `/graphql` refuses the MCP server's OAuth tokens. The human sets it. Without it, or on any read it can't make, the loop checks on its cadence as before.
- The script lives with the Orca guide, not in `harness/`: the generic loop stays tracker-neutral.
- Its query is written by hand, since no generator writes a shell client. CI checks it against a pinned copy of Orca's schema in `tests/orca-schema/` with `graphql-js`, and checks, object by object, that the script selects exactly the fields it reads. It takes the reads from the script's code, following each jq program's input and variables to the object read, and fails on a read it can't place. A query that no longer matches the schema, or the script, fails CI. Moving to a newer Orca means copying its schema there first. This is the closest a shell script gets to the required APIs rule's generated client. Where it still falls short of that rule, only the repo's owner can accept the departure (0015), and this record doesn't.

## Reason

- **No turns while it waits.** A check now costs a turn only when something changed, or every 30 minutes, instead of every 5. The loop's own comments and dropping a read decision from the list cost none.
- **Nothing is skipped.** The feed's cursor covers every change after it, across restarts, and `missedEvents` says when it can't.
- **The check stays the source of truth.** The script says only that something changed, so a comment on a decision or a lost event can't be read as an answer.

## Trade-offs

- It needs a 30-day session token the human renews by hand.
- A decision raised while a wait runs is watched only once the parent stops that wait and starts a new one with it.
- The pinned schema copy has to be refreshed by hand when Orca's feed changes.
- The script's GraphQL read hasn't run against the running Orca, which needs a session token; the feed itself answers there through the MCP server's `list_changes`.

## What would reopen it

A way for the loop to receive Orca's webhooks, or an MCP-side wait that costs no turns.
