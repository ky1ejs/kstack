# 0025: The agent-loop parent restarts past a context limit

Date: 2026-12-18

## Context

The parent rereads its whole context on every turn. In eight agent-loop runs (Dec 10 to 14, 2026, about $2,035 in all) it sat at a median of 460k to 580k tokens per run, with a peak of 966k, and cache reads alone cost $283. Most of that context was tracker replies and hand-back reports never needed again. A fresh parent starts at about 85k, and the loop already survives restarts because nothing lives only in the parent's context. Issue 92 puts a cap of about 250k at about $180 saved.

Two habits fed the growth. Parents started small "tracker clerk" subagents to write tracker fields, about 45 in one run, each reading and rewriting the same fields at 85k to 235k tokens; it moved the cost rather than removing it. And subagents handed back 1,158 reports, about 2M characters, though LOOP.md asked for 10 lines or fewer.

LOOP.md already told the parent to clear its own context past about 200k where the harness allows it, but most harnesses don't let an agent clear its own context.

## Choice

- A new run setting, the parent context limit, defaults to 250k tokens, and a limit under 150k is read as 150k. Once the parent's context passes it, where the harness reports the size, and a round in this session has started or ended a subagent, merged a PR or applied an answer, the parent starts no new subagent, waits for the ones it started to report back, posts the round's comment and stops with a new status, **restart**. Where the harness lets it clear its own context, it clears it at the same point instead. Where the harness reports no size, it carries on and relies on compaction.
- A restart stop isn't an end: the goal item keeps its working status, the startup check takes the run up as it does after a round comment, and a schedule that starts the loop stays on. The start condition lets the session end on its own restart stop comment, not one pasted under its STARTUP CHECK heading.
- The README shows a wrapper loop that starts the next session at once while the last one ended on `Stopped: restart`, capped at a number of sessions and marked unverified, beside the hourly schedule it already describes.
- The parent makes its tracker writes itself, batched by task and round, and never starts a subagent only to write tracker fields.
- The parent holds hand-backs to the report form: it quotes no long report or tool output onward, reads detail from the PR or the task, and tells the next brief on that task when a report ran long.

## Reason

- **A restart is the cheapest compaction.** It drops everything the tracker and the repo host already hold, which is nearly all of the parent's context.
- **A status of its own** lets the start condition, the schedule rules and a stop hook tell a hand-over from an end without reading the parent's context.
- **Waiting for running subagents** keeps their work: many harnesses stop a session's subagents when it ends.
- **A session restarts only after it has made progress,** with a floor on the limit and a capped wrapper, so a goal whose startup alone passes the limit can't loop without doing anything.

## Trade-offs

- Without a schedule or the wrapper, the run waits for a start by hand after a restart stop.
- Finishing the round before the restart lets the context grow past the limit for a while; how far depends on how long the running subagents take.
- A harness that reports no context size gets no restart. The proposal's subagent count in `loop-status.sh` isn't added: no harness the loop supports exposes it to a script.

## What would reopen it

A harness that lets the parent clear or compact its own context cheaply on request, or prompt caching cheap enough that a large context stops dominating the cost.
