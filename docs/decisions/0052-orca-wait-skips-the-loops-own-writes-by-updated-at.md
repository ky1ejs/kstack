# 0052: In Orca, the wait skips the loop's own writes by the updatedAt their replies give

Date: 2026-12-19

## Context

0046's wait skips the loop's own comments by their author label, but its other writes on a watched item still ended a restarted wait at once, costing a check turn each: the reopen after an `Asked back:` note, an `update_decision` such as an edit of the background, and on a decision task setting it back to `TODO` after a follow-up question. On decision tasks even the loop's comments woke it, since the guide watched only `TASK_CHANGED`: a comment records its task's `TASK_CHANGED` just before it, and without the comment in the feed the script couldn't pair them (issue 187, from the review of PR 184).

The feed doesn't say who made a change. Issue 187 offered three ways round that: Orca adding the actor to an event's data, which is a change to Orca and not this repo's; restarting the wait from a cursor read after the loop's write; and watching `COMMENT_ADDED` on decision tasks. A cursor read after the write skips every change between the wait's last read and that read, a person's answer or comment included, unless the loop then reads every watched item and its comments again, which costs the calls the wait is there to save.

Orca's source at commit `a226333` (unchanged at `dd80cff`) shows what the feed does carry: a changed event's data holds the item's `updatedAt` as the write left it. Every change to a decision, and every `update_task` that changes something, sets a new `updatedAt` and records one event with the row it returns, which is also what `update_decision`, `reopen_decision`, `cancel_decision` and `update_task` reply with. A comment, a task link and a pull request link record the item as it was, without moving `updatedAt`.

## Choice

- `orca-wait-changes.sh` takes `--ignore-write <id>@<updatedAt>`, as often as needed, and skips the `TASK_CHANGED`, `PROJECT_CHANGED` or `DECISION_CHANGED` event about that item whose data's `updatedAt` is that time. It skips nothing else, comments included.
- Before a write of its own on a watched item other than a comment, the loop stops the running wait. It keeps the `updatedAt` from the write's reply, and starts the wait again with one `--ignore-write` for each write since it last started it. Only a write's own reply gives the time: a read can return a person's write.
- Decision tasks are watched with `--event TASK_CHANGED --event COMMENT_ADDED` and `--ignore-author-label '[loop]'`, so the loop's comments there are skipped as on decision records.
- The script saves its cursor only once it has printed the events before it, or found none to print, so stopping it between two reads loses nothing.

This supersedes, in 0046, the trade that the loop's other writes on a decision cost one extra wake each.

## Reason

- **It skips exactly the loop's write.** A person's write after the loop's moves `updatedAt` to its own time, so it still ends the wait. A change after the loop's write that moves nothing, such as the one a comment records, carries the loop's `updatedAt` and is skipped, but none of those is an answer, and a comment still ends the wait through its own `COMMENT_ADDED`.
- **No extra reads.** The loop has the time from the write it just made, and the script reads the feed as before.
- **It needs nothing new from Orca.** The event data and the write replies already carry `updatedAt`.

## Trade-offs

- Two writes on one item in the same millisecond, the loop's and a person's, would carry the same `updatedAt`, and the person's would be skipped. Orca takes each write's time from its own clock as it makes it, so this needs two writes landing together on one item.
- A write whose reply has no `updatedAt`, such as `link_tasks` on a decision task, still ends the wait, one wake each.
- The parent has to keep each write's `updatedAt` until it starts the wait again, and stop a running wait before writing.
- The skip hasn't run against the running Orca, which needs a session token.

## What would reopen it

Orca putting who made a change in an event's data, or a write's reply losing its `updatedAt`.
