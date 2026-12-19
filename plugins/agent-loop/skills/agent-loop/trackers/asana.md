# Asana

How to hold an agent loop in Asana. Read this once the settings name Asana, alongside "Tracker conventions" in `LOOP.md` and `DECISIONS.md`. Where this guide and a fallback in `LOOP.md` differ, this guide wins; the settings win over both.

Checked against Asana's API reference and MCP docs on 2026-12-10, but not run against a workspace. Anything marked **unverified** wasn't confirmed. Several features depend on the workspace's plan, so check the plan at intake.

## What Asana has, and what it lacks

| The loop needs | Asana has |
|---|---|
| a goal item | a **project**, with a description, sections, status updates and comments on those updates |
| dependency links | task dependencies ("blocked by"), up to 30 dependencies and dependents combined per task |
| statuses | a task is complete or not. Stages come from **sections**, or from an enum custom field on paid plans. No blocked state. |
| labels | **tags** |
| custom fields | yes, on paid plans. Text fields hold up to 1,024 characters. |
| comments | yes, as **stories** on a task. No marker for a comment written by a bot. |
| assignees | workspace members. AI teammates can be assigned in an early-access API **(unverified)**. |

Search (`search_tasks`, or the REST search endpoint) needs a paid plan and can lag 10 to 60 seconds behind a write. After a write, read the task itself, never a search, to check it.

## Text format

Every body the loop writes is Markdown, as `LOOP.md` says under Tracker conventions: the project description, status update text, task `notes`, comment `text` and decisions. Asana shows these fields as plain text **(unverified)**, so the Markdown appears as written, `**` included; its blank lines and `- ` list items keep it readable. Don't use the `html_` fields.

## Connecting

Asana's MCP server is `https://mcp.asana.com/v2/mcp`. Its tools include `get_task`, `get_tasks`, `create_tasks`, `update_tasks`, `add_comment`, `get_task_stories`, `search_tasks` and `create_project_status_update` **(names unverified)**: read its tool list first. The REST API (`https://app.asana.com/api/1.0`) is the fallback, and the endpoints named below are its own.

## The goal

A **project** per goal, named for the goal:

- Its description holds the goal statement and the **Done when** checks, and the human edits them there.
- Its **status updates** are the round log: one per round, with the round comment as its text. The update's status is the run's status: on track while the run works and through a restart stop, complete once done, and on hold or off track for any other stop. Every stop, done included, posts its stop comment (`LOOP.md`, "When to stop") as that update's text, so a done stop's comment is the text of the `complete` update.
- Its sections are the stages (below), plus one called Decisions.

## Task items

Tasks in the project, created in the Ready section, tagged with the goal's slug and size. Follow-ups are also tagged `follow-up`, and depend on their origin task. The sweep task (`LOOP.md` step 8) is a task in the project tagged `sweep`, in the blocked state the settings map; each entry is a comment (a story) on it. Its area tasks are tagged `sweep-area`, never `sweep`, and their description names it. A replan item (`LOOP.md`, "Planning and run stages") is a task in the project titled `Replan: <reason>`, tagged with the goal's slug and `replan` and no size, in the In progress section, and each task it is about depends on it. If the workspace has no `replan` tag yet, create it first (`POST /workspaces/<workspace-gid>/tags` with `name`). Its owner and `tries` go in its loop state, as for any task, and only the parent writes them: it releases the item once the planning agent has closed it. A decision the planning agent can't finish the replan without is linked as blocking the item, as for a task, and the item waits for its answer. The planning agent comments what it changed, then moves it to the Done section and marks it complete. Work the human wants later but outside this goal goes in another project, never this one, since the STATUS listing reads the whole project.

## Comments

`POST /tasks/<gid>/stories` with `text`, or the MCP comment tool. Every comment `LOOP.md` asks for goes on the task. Author comments start with the owner ID in brackets, the parent's with `[loop]`: Asana doesn't mark which comments a bot wrote.

A comment that carries a time, such as a round or stop comment's first line, reads it from the clock with the agent-loop plugin's `harness/loop-now.sh` in the call that posts it, or in the call right before where the post is a tool call that can't run a command. Never write an estimated time (`LOOP.md`, "Checking").

## Decisions

A decision is a task in the project's Decisions section:

- **Tags:** `needs-human` and the goal's slug.
- **Assignee:** the decider.
- **Blocks:** each blocked task gets the decision as a dependency (below).
- **Answer field:** "Reply in a comment, then mark this task complete."
- **Description:** the Markdown from `DECISIONS.md` in the task's `notes` field, as written (see Text format).

**Reading the answer.** Answered means complete. The answer is the newest comment that doesn't start with `[loop]` (or the human's words in an `[loop] Answered by the human in this session` comment, if that came later). Complete with no such comment is closed with no answer: mark it incomplete, as `DECISIONS.md` says.

**Checking for answers.** The cadence check (`LOOP.md`, "Checking for answers") lists the Decisions section's tasks with their completion and tags:

```
GET /sections/<decisions-section-gid>/tasks?opt_fields=completed,tags.name&limit=100
```

A complete task without the `loop-read` tag has an answer to read, or was closed with none. An empty result, or only incomplete tasks and tasks tagged `loop-read`, means nothing to read. The MCP server's task list for the section works too, if it returns completion and tags.

Asana assignment notifies the assignee in their inbox. These tools don't notify people of their own actions, so when the loop writes as the decider's own account (the usual case), the assignment goes out silently: notify as `GOAL.md` says, and at intake ask the human how they want to hear about decisions.

An approve decision can instead be an **approval task** (`resource_subtype: approval`), where the human picks Approve, Request changes or Reject. Approved is option A, rejected is option B, and changes requested reads as an answer that doesn't settle the question. Approval tasks need a paid plan, and whether the API reports `approval_status` reliably is **unverified**, so use them only after the first one reads back as expected.

## Dependencies and the open-blocker check

- **Link** (task blocked by blocker): `POST /tasks/<blocked-gid>/addDependencies` with `{"data": {"dependencies": ["<blocker-gid>"]}}`.
- **Unlink:** `POST /tasks/<blocked-gid>/removeDependencies` with the same body.
- **Read:** `GET /tasks/<gid>/dependencies?opt_fields=name,completed`.
- **Open blocker:** a dependency that isn't complete. A completed blocker stays listed but no longer blocks. A decision is the exception: it blocks until it carries `loop-read`, whatever its status (`DECISIONS.md`).
- A decision about one task's merge is a dependency of that task, like any other. A decision that blocks only a **Done when** check gets no dependency link: the run isn't done while any decision is open.
- Each task takes at most 30 dependencies and dependents combined. A task that would pass that is too big: split it.

## Statuses

Sections carry the stage. Move a task with `POST /sections/<section-gid>/addTask`.

| Loop stage | Asana |
|---|---|
| ready | section Ready, incomplete |
| blocked | section Blocked, with a comment saying why |
| authoring | section In progress |
| in review, actioning review | section In review |
| merged | section Done, marked complete by the parent |
| cancelled by a decision | section Done, marked complete, tagged `cancelled`, with a comment naming the decision |

On a paid plan, an enum custom field called Loop stage can hold the stage instead of sections. Name it in the settings if you use one.

## Loop state

A text custom field called `loop-state`, holding the JSON from `LOOP.md` (it fits in 1,024 characters), if the plan has custom fields and the human adds the field to the project. Otherwise the task description's last line, as `LOOP.md` says. Read it just before every write and keep the other side's fields.

## Assignment

The default is the human's account with the `loop-owned` tag, as `LOOP.md` says. Asana's AI teammates can be assigned through an early-access API header **(unverified)**, and Enterprise plans have service accounts. If the workspace has either for the loop, name it in the settings and assign tasks to it while an author holds them.

## The STATUS block

```
GET /projects/<project-gid>/tasks?opt_fields=name,completed,memberships.section.name,tags.name,assignee.name&limit=100
```

or the MCP server's task list for the project, as returned. Open decisions are the incomplete tasks in the Decisions section.

## Sources

Read on 2026-12-10:

- [Asana API reference](https://developers.asana.com/reference/rest-api-reference): tasks, stories, dependencies, sections, tags, custom fields, project status updates, approval tasks
- [Asana's MCP server](https://developers.asana.com/docs/using-asanas-mcp-server)
