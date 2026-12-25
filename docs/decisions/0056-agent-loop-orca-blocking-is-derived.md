# 0056: in Orca, blocking is derived from links and decisions, and other blocks are a `loop.hold` key

Date: 2026-12-25

Changes how [0028](0028-orca-loop-state-in-metadata-logs-in-comments.md) lays out a blocked task in Orca: loop state still lives in task metadata, and the rest of 0028 stands.

## Context

Orca has no blocked status, so the agent loop's Orca guide marked every blocked task with a `blocked` label: the parent or a stuck author added it, and the parent removed it once nothing blocked the task. The label could drift from the links and decisions that were the real reason, and on the project page it was only a red dot.

`ky1ejs/orca` PR 344 (read at `5808226`, not merged yet) adds a derived `isBlocked` to task lists and `get_task`: an unfinished, unarchived task is blocked while an unfinished, unarchived task is linked as blocking it, or an open decision record is. The project page shows Blocked beside such a task. It changes without moving the task's `updatedAt`.

`LOOP.md` also blocks tasks that no link holds: a stuck author, a limit, a person's yes to merge a named head (step 9), a `main-fix` task held by main, a merge gate that refuses for a reason no author can fix, a PR closed without merging and a reviewer posting from another account. Those need a mark of their own, or they read as ready once released.

## Choice

- The loop never creates, adds, removes or reads a `blocked` label to decide whether a task is blocked, and setup no longer creates one.
- A task blocked by a task or decision is read from `isBlocked`, with the guide's open-blocker check for the reasons, for unread decisions `isBlocked` doesn't count, and on an older Orca without the field. The loop writes nothing for such a block.
- Every other block sets `loop.hold` in task metadata to a reason (`stuck`, `yes-to-merge <sha>`, `limit`, `main`, `gate`, `pr-closed`, `reviewer-account`, `label`). An author sets it only for its own block (`stuck`, or `yes-to-merge`), while it owns the task and with `ifUpdatedAt`; the parent sets every other hold and clears every hold in the write that moves the task on. `LOOP.md`'s "Who writes which field" names the key for trackers whose guide keeps one.
- Reconcile lists as blocked every task with a hold, every task with `isBlocked` true, and every `TODO` task with a `loop.pr`, which is a task whose blocker cleared with its PR still there. A ready task has none of these.
- Tasks an earlier run blocked with the label move once: each unfinished one with no hold, the sweep task aside, gets `loop.hold: label`, the label stays, and `blocked-label-moved` on the goal task records the move. Treating the label itself as a hold was the other option, but a hold the loop can't clear without removing the label would contradict leaving labels alone.

## Reason

- **The dependency graph is already in Orca.** Deriving the block from it means nothing can drift, and a person who closes or unlinks a blocker frees the task without the loop's help.
- **Metadata is merged key by key and guarded.** A hold written there can't drop another writer's fields, and an author's hold fails on a changed owner like its other writes (0028).
- **One move, not a permanent rule.** Reading the old label forever would keep the label meaningful; moving it once to a hold lets every later round read one mark.

## Trade-offs

- `isBlocked` is unverified on the running Orca until PR 344 merges and deploys; until then the open-blocker check does the work, as on any older Orca.
- On an Orca without `isBlocked`, `get_task` gives no archived flag and Orca keeps an archived task's links, so a blocker a person archived counts as open until someone unlinks it.
- A change to `isBlocked` doesn't move `updatedAt`, so the loop refreshes the whole list before dispatch rather than relying on `updatedSince`.
- Old labels stay on tasks and on the project page, where a person may still read them.

## What would reopen it

- Orca gaining a blocked status, or a typed field the loop could use instead of a metadata key.
- PR 344 merging with a different contract for `isBlocked`, such as counting answered decisions or archived blockers.
- A block in `LOOP.md` that neither a link nor one of the hold reasons can express.
