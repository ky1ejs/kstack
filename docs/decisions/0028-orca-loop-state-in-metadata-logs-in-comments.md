# 0028: In Orca, loop state goes in task metadata, logs in comments, and owner checks in guarded writes

Date: 2026-12-18

Its `## Decisions` part is superseded by [0044](0044-orca-decision-notes-in-comments-read-by-acknowledgement.md): the loop's notes on a decision record are now comments on it, and acknowledging the answer marks it read. The `get_task` and `update_task` trade-off below ended when Orca's replies became lean. The rest of 0028 stands.

## Context

In eight agent-loop runs on Orca, tracker traffic filled every session's context: in the parent, 224 `update_task` calls (about 376k tokens), 132 `get_task` calls (about 283k) and `update_project` calls (about 118k), and in subagents about 8M characters of `get_task` replies and 4.7M of `update_task` replies ([#133](https://github.com/ky1ejs/kstack/issues/133)). The Orca guide drove much of it. Orca had no comments, fields or conditional writes, so each task's log and loop state, and the run's round log, lived in descriptions. Every write read the whole description, sent it all back, then read the task again in case another writer had dropped a line, and every read carried a log that grew all run.

Orca now has comments that don't move `updatedAt`, `descriptionAppend`, `ifUpdatedAt` guarded updates, task metadata merged key by key, and `summary` on list reads (`ky1ejs/orca` decisions 0016 and 0017).

## Choice

- Each task's loop state is task metadata, one `loop.`-prefixed key per field, written key by key.
- Task log entries, round comments and the loop's notes on a decision task are Orca comments, on the task and on the goal's project. The project's `## Decisions` notes stay in its description, added with `descriptionAppend`, since the unread-decision check needs every `Raised:` line and a comment list is capped at 200.
- Writes that depend on the owner (every author write, and the parent's writes that set or clear the owner) send `ifUpdatedAt`. On a `CONFLICT` the writer reads again, checks the owner, and retries once or stops. No write is read back.
- List reads use `summary: true`; `get_task` is for steps that need the description, links, PRs or blocking decisions.
- An older run's `loop-state:` lines move into metadata in one pass before its first run on this guide reads any loop state, since a summary list can't see them. A `loop-state-moved` key on the goal task marks the pass done, so a run stopped partway through runs it again. Booleans become the strings `"true"` and `"false"`, since Orca takes only text and numbers. Old `## Log` and `## Rounds` sections stay as they are.
- `LOOP.md` stays tracker-agnostic: it reads a task back only where the tracker guide doesn't say a write there is guarded.

## Reason

Metadata merges key by key, so two writers can't drop each other's fields, and a guarded write turns the rare stale-author overlap into a refusal the writer sees, which is what the read-back was there to catch. Logging with `descriptionAppend` would also avoid resending the description, but it moves `updatedAt`, so every log line from the parent or Orca would make an author's next guarded write fail. Comments don't.

## Trade-offs

- The guide now needs a current Orca. An older one is caught at intake, and the human updates Orca or stays on agent-loop 0.15.35.
- Metadata values are text: booleans and numbers are written and read as words and digits.
- A task's history is split for older runs: the `## Log` in its description, then its comments.
- `update_task` still replies with the whole task, and `get_task` can't be asked for fewer fields. That waits on [ky1ejs/orca#330](https://github.com/ky1ejs/orca/issues/330).
- The saving is an estimate (about $100 of $2,035 across the eight runs), not a measured run.

## What would reopen it

Orca adding typed fields or a cheaper way to keep the decision notes, `get_task` field selection landing, or a run showing guarded writes conflicting often enough to cost more reads than the read-backs did.
