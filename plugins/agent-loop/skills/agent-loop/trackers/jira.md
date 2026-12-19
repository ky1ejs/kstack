# Jira

How to hold an agent loop in Jira Cloud. Read this once the settings name Jira, alongside "Tracker conventions" in `LOOP.md` and `DECISIONS.md`. Where this guide and a fallback in `LOOP.md` differ, this guide wins; the settings win over both.

Checked against Atlassian's docs and its MCP server's tool list on 2026-12-10, but not run against a site. Atlassian's REST reference pages couldn't be read in full, so the request shapes below are **unverified**: check each against the site's own responses on first use. Jira workflows differ per project, so confirm the status mapping with the human on the first goal.

## What Jira has, and what it lacks

| The loop needs | Jira has |
|---|---|
| a goal item | an epic, with tasks as its children through the `parent` field |
| dependency links | issue links of type **Blocks** ("blocks" and "is blocked by") |
| statuses | the project's workflow. Status changes go only through transitions. Each status has a category: To Do, In Progress or Done. |
| labels | yes, with no spaces |
| custom fields | only if an admin creates them. **Issue properties** hold JSON per issue without an admin. |
| comments | yes, in Atlassian Document Format, with the author's account type (`atlassian` or `app`) |
| assignees | users with access to the project. Agents can be assigned in an open beta **(unverified)**. |

## Text format

Every body the loop writes is Markdown, as `LOOP.md` says under Tracker conventions: epic and task descriptions, comments and decisions. Through the MCP tool, send it as written; the tool takes Markdown **(unverified)**. REST API v3 takes only Atlassian Document Format (ADF) for these fields, so over REST convert the Markdown: each paragraph to a paragraph node, each list to a `bulletList` or `orderedList` node whose `listItem` nodes each hold a paragraph node (Jira rejects text placed straight in a `listItem`), `**bold**` to a `strong` mark, inline code to a `code` mark, and a link to a `link` mark. After the first MCP write of each kind (description, comment), read it back as ADF over REST v3 (`GET /rest/api/3/issue/<key>`, or `/comment/<id>`). If a text node still holds a literal `**`, `- ` or `[text](url)`, the tool didn't take Markdown: replace that body in place over REST (`PUT` on the issue's description, or on `/rest/api/3/issue/<key>/comment/<id>`, so there is still one comment), and send every later body of that kind over REST too.

## Connecting

Atlassian's Rovo MCP server (`https://mcp.atlassian.com/v2/mcp`) has the tools the loop needs: `createJiraIssue`, `editJiraIssue`, `getJiraIssue`, `searchJiraIssuesUsingJql`, `listJiraIssueTransitions`, `transitionJiraIssue`, `createJiraIssueLink`, `listJiraIssueLinkTypes`, `addOrEditJiraIssueComment`, `listJiraIssueComments`, `getJiraEntityProperty`, `editJiraEntityProperty` and `lookupJiraAccountId`. Names can change between versions: read its tool list first. It has no tool to delete a link, so unlink through REST (`DELETE /rest/api/3/issueLink/<link-id>`). Signed in with an API token instead of OAuth, the server may expose fewer tools **(unverified)**.

## The goal

An epic labelled `goal` and the goal's slug. Its description holds the goal statement and the **Done when** checks, its comments are the round log, and its status is the run's status: In Progress while the run works, a Done-category status once done.

## Task items

Issues of type Task (or the project's usual type) with `parent` set to the epic's key, labelled with the goal's slug and size. Follow-ups also get `follow-up` and a Blocks link from their origin task. The sweep task (`LOOP.md` step 8) is an issue like any other under the epic, labelled `sweep`, in the blocked state the settings map; each entry is a comment on it. Its area tasks get `sweep-area`, never `sweep`, and a Relates link to it. A replan item (`LOOP.md`, "Planning and run stages") is an issue under the epic titled `Replan: <reason>`, labelled with the goal's slug and `replan` and no size, in the In Progress status, with a Blocks link from it to each task it is about. Jira creates the label when it is first set. Its owner and `tries` go in its loop state, as for any task, and only the parent writes them: it releases the item once the planning agent has closed it. A decision the planning agent can't finish the replan without is linked as blocking the item, as for a task, and the item waits for its answer. The planning agent comments what it changed, then moves it to a Done-category status.

## Comments

Every comment `LOOP.md` asks for goes on the task. Comments are Markdown, sent or converted as Text format says. Author comments start with the owner ID in brackets, the parent's with `[loop]`.

A comment that carries a time, such as a round or stop comment's first line, reads it from the clock with the agent-loop plugin's `harness/loop-now.sh` in the call that posts it, or in the call right before where the post is a tool call that can't run a command. Never write an estimated time (`LOOP.md`, "Checking").

## Decisions

A decision is an issue in the same project:

- **Labels:** `needs-human` and the goal's slug.
- **Assignee:** the decider, by account ID (`lookupJiraAccountId`).
- **Not a child** of the epic, so it doesn't count as goal work.
- **Blocks:** a Blocks link from the decision to each blocked task (below). A decision that blocks only a **Done when** check blocks the epic.
- **Answer field:** "Reply in a comment, then move this issue to Done."
- **Description:** the Markdown from `DECISIONS.md`, sent or converted as Text format says.

**Reading the answer.** Answered means a status in the Done category with an ordinary resolution (Done, not Won't Do). The answer is the newest comment that doesn't start with `[loop]` (or the human's words in an `[loop] Answered by the human in this session` comment, if that came later). Won't Do, Duplicate or a Done status with no such comment is closed with no answer: transition it back to To Do, as `DECISIONS.md` says.

**Checking for answers.** The cadence check (`LOOP.md`, "Checking for answers") is one `searchJiraIssuesUsingJql` call, returning key, status and resolution:

```
labels = "needs-human" AND labels = "<goal-slug>" AND labels not in ("loop-read") AND statusCategory = Done
```

No results means nothing to read. Each result is a decision closed with an answer or with none (Won't Do, Duplicate), to read as above.

Jira notifies the assignee of an assignment and of comments, if the project's notification scheme does **(unverified)**. These tools don't notify people of their own actions, so when the loop writes as the decider's own account (the usual case), the assignment goes out silently: notify as `GOAL.md` says, and at intake ask the human how they want to hear about decisions.

## Dependencies and the open-blocker check

The Blocks link's direction is the trap here: an issue link has an inward and an outward issue, and a link made the wrong way round blocks the wrong task. Atlassian's MCP server has had a reported bug that reversed links. So:

1. **Link:** create a link of type Blocks between the blocker and the blocked task.
2. **Read it back** from the blocked task (`getJiraIssue`, field `issuelinks`): it must show the blocker under "is blocked by". If it shows "blocks", delete the link and create it the other way round.

Read every link back this way, every time: don't rely on the direction that worked last time, since the settings are locked after intake and can't record it.

- **Open blocker:** a linked "is blocked by" issue whose status category isn't Done. Jira doesn't clear a link when its blocker closes, so check the category every time. A decision is the exception: it blocks until it carries `loop-read`, whatever its status (`DECISIONS.md`).

## Statuses

| Loop stage | Jira |
|---|---|
| ready | a To Do-category status |
| blocked | the workflow's Blocked status if it has one, otherwise To Do plus the `blocked` label and a comment |
| authoring | In Progress |
| in review, actioning review | the workflow's review status if it has one, otherwise In Progress with the `in-review` label |
| merged | a Done-category status with resolution Done, set by the parent |
| cancelled by a decision | a Done-category status with resolution Won't Do, or the workflow's Cancelled status |

To change a status, list the issue's transitions (`listJiraIssueTransitions`) and apply the one that leads to the status you want. A workflow may not allow every move from every status, so a move can take two transitions. Save the status and transition names in the settings at intake.

Jira's GitHub integration links a PR whose branch name or title contains the issue key, such as `ABC-12` **(unverified)**. Put the key in every task branch (`loop/<goal>/ABC-12`).

## Loop state

An **issue property** named `agent-loop` on each task, holding the same JSON as the `loop-state` line (up to 32,768 bytes). Properties need no admin and don't show in the issue view, so nobody edits them by hand. Read the property just before every write and write the whole object back. If the property tools aren't available, use the description's last line, as `LOOP.md` says.

## Assignment

The default is the human's account with the `loop-owned` label, as `LOOP.md` says. If the site has an agent or app user that can be assigned, name it in the settings and assign tasks to it while an author holds them.

## The STATUS block

`searchJiraIssuesUsingJql` with:

```
labels = "<goal-slug>" ORDER BY key
```

returning key, summary, status, labels and assignee, as returned. Open decisions are the ones labelled `needs-human` whose status category isn't Done.

## Sources

Read on 2026-12-10:

- [Jira Cloud REST API v3](https://developer.atlassian.com/cloud/jira/platform/rest/v3/): issues, issue links, transitions, issue properties, JQL search
- [Atlassian Rovo MCP server](https://support.atlassian.com/rovo/docs/getting-started-with-the-atlassian-remote-mcp-server/)
- [atlassian/atlassian-mcp-server issue 112](https://github.com/atlassian/atlassian-mcp-server/issues/112): links created the wrong way round
