# 0035: The agent loop restarts when a subagent it can't list shows no change

Date: 2026-12-18

## Context

Where the agent's harness can't list running subagents, LOOP.md had the parent count one it started as at work until it reported, however long that took, and start no other author or reviewer on its task in that session. A subagent that died without reporting then kept its task's slot for the rest of the session, and nothing ended the wait (issue 94, item 3, from the review of PR 89).

## Choice

- The wait ends when the task and its PR have shown no change for 6 rounds in a row and for at least an hour: no new task comment, status or stage, no new commit on its branch, and no new review or reply on its PR.
- The parent then counts that subagent as gone, adds it to its task's `tries` as a subagent that ended without reporting back (on the same terms: an author counts if it pushed nothing since it started), starts no new subagent, and once every other subagent it started has reported back or gone the same way, posts the round's comment and stops with status restart. The stop comment names each such task. A new session starts with no subagent at work, so it picks the task up from reconcile.

## Reason

- **A new session is the only safe way to free the slot.** The parent can't tell a dead subagent from a slow one, and starting a second author on the task while the first might still push would put two authors on one branch. Subagents end with the session that started them, so a new session can start a fresh author without that risk.
- **Restart, not blocked.** The issue suggested a blocked stop. A blocked stop tells the human that something outside the loop's reach is missing and asks them to end any schedule; here nothing is missing, and the run should carry on as soon as a new session starts, which is what a restart stop says and what a schedule or a wrapper does with it.
- **A quiet subagent is a failed try, not one lost to a restart.** The restart happens because the subagent went quiet, so counting it as lost to the restart would let a task whose subagent hangs every time, on a command that never returns for example, restart the run every hour without ever reaching the failure limit. The context-limit restart has its own guard against restarting without progress; this one gets the failure limit.
- **Rounds and time together.** Rounds come at least every 10 minutes while a subagent runs, but also whenever another subagent reports, so on a busy run 6 rounds can pass quickly. The hour keeps a working author that is quiet between pushes from being cut off, and authors comment and push after each working step, so an hour of nothing is a strong sign.

## Trade-offs

- A subagent that is alive but quiet for over an hour is cut off: its work stays in its worktree, and the new session pushes it or briefs the next author to carry it on (Worktrees, item 6).
- Other tasks pause while the parent waits for their subagents to report before the restart.

## What would reopen it

- Harnesses that can list running subagents everywhere the loop runs, so the rule never applies.
- Runs where honest authors go an hour without a comment or a push.
