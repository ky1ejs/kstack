# 0021: Orca runs keep the goal's tasks at the top level of the project

Date: 2026-12-17

## Context

agent-loop 0.14.0 made every task an Orca run creates a sub-task of the goal task, and its reconcile step put any unparented task in the goal's project under the goal task with a `[loop] Put under` log line. The aim was a progress view on the goal task's page and its Graph tab.

The goal already has its own project, which holds nothing else. So the goal task's sub-tasks were the project's tasks, one for one: the nesting repeated what the project already said and added none of its own. The repo owner saw runs nest every task under the goal task and found it unhelpful, since the goal reads as the project anyway.

## Choice

- The loop leaves `parentId` out on every task it creates and never sets, changes or clears a task's parent. Reconcile no longer moves tasks under the goal task, and the loop no longer calls `list_sub_tasks`.
- The goal task stays. A project has no status and no comments, so the goal task still holds the goal statement, the **Done when** checks and the run's status.
- The project is the only membership test: a task is the goal's when it is in the goal's project, whatever its parent.
- Sub-tasks the human makes inside the project are goal tasks like any other. A parent link orders nothing; only `BLOCKS` links make a task wait.
- Runs started earlier keep their nested tasks and their `Created under` and `Put under` lines. The loop never unparents them.

## Reason

- **The project already groups the work:** its page lists the goal's tasks by status, which is the view the nesting was meant to give.
- **Nesting under the goal task carried no information:** a structure that mirrors another one exactly only costs writes, a reconcile step and log lines.
- **Splits stay siblings:** each task ends in one PR, so the loop has no task that holds others, and no use for a sub-task of its own.
- **Leaving old runs alone:** clearing `parentId` on a live run's tasks rewrites tasks the human may have arranged by hand, for no gain to the loop.

## Trade-offs

- The goal task's page and Graph tab no longer show the goal's tasks. The project page does.
- A run started before 0.15.29 has some tasks nested and its new ones at the top level until the run ends.

## When to revisit

If Orca gives projects a status and comments, the goal task could go too. If the loop ever needs a task that holds other tasks, such as an epic inside a large goal, that is the place for sub-tasks.
