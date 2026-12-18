# 0027: Agent-loop run data goes to a command you set

Date: 2026-12-18

## Context

Comparing loop runs over time (cost, time, refusals, review rounds) needs each run's record kept somewhere that outlasts the agent's own files. The richest record is the session transcripts, which the agent keeps outside the repo and deletes after a while (Claude Code keeps them 30 days by default). Eight runs had to be copied by hand before they expired. Runs also happen on more than one machine and in cloud sessions, and a transcript holds whatever the agent read, secrets included.

kstack is public and works with any agent and any storage, so it can't pick where run data goes or hold the keys to it.

## Choice

- Each run gets an id (`<run-dir>/run-id`) and an event log (`<run-dir>/events.jsonl`) in the run folder, written only by the harness: refusals, merge gate results, CI waits, status checks and exports. The hard stops refuse an agent's write to either.
- `harness/run-export.sh` hands the run to one command the human sets in `AGENT_LOOP_RUN_EXPORT`, with the run's id, folder, repo, stop reason, and the session id and transcript where the agent names them, in `AGENT_LOOP_*` variables. The command decides what to collect, where it goes and how it is encrypted.
- The parent runs it at every stop. In Claude Code, a `SessionEnd` hook in `claude/hooks.json`, separate from the hooks Codex shares, also runs it, in the background, because a plugin's session-end hook gets about 1.5 seconds.
- With no command set, the export is recorded as not set up and nothing leaves the run folder. A failed export never stops the loop.

## Reason

- **One command keeps kstack storage-agnostic.** A bucket, a NAS or a database are all one command away, and no secret, bucket name or vendor lands in the plugin.
- **Exporting at every stop and at session end** catches a run however it ends, on any machine the plugin runs on, without a human copying files.
- **The harness writes the event log,** so the record of refusals and gate results doesn't depend on the model remembering to log them.

## Trade-offs

- Codex and Cursor get only the parent's export at each stop; a session that ends without a stop isn't exported there.
- The detached session-end export may not finish if the machine sleeps or the cloud session's container stops first. It is unverified.
- The same run is exported many times, so the command has to overwrite rather than append.

## What would reopen it

An agent that keeps its own durable, queryable run history, or a session-end hook in Codex or Cursor.
