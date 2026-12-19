# 0033: The run id's lock is .run-id.lock, and the export command can't be set in a command

Date: 2026-12-19

## Context

Decision 0027 gave each agent-loop run an id and an event log that only the harness writes, and a command the human sets in `AGENT_LOOP_RUN_EXPORT` that `run-export.sh` runs at every stop. Two follow-ups from the reviews of the run data PRs (issues 142 and 146):

- The lock that guards moving an earlier run's id aside sat at `<run-dir>/run-id.lock`. That name matches the `run-id.<old id>` pattern the README gives for earlier runs' ids, so an export that globs `run-id.*` would read `lock` as a run id.
- `run-export.sh` runs the export command with `sh -c`, which the hard stops never see. An agent could set the variable in its own command (`AGENT_LOOP_RUN_EXPORT='…' harness/run-export.sh`) and run anything through it, writes to the run's state included.

## Choice

- The lock is `<run-dir>/.run-id.lock`, and its fallback folder (no `perl`, no `flock`) is `.run-id.lock.d`. A harness call removes an empty `run-id.lock` file or folder an earlier version left. The hard stops protect the new names as they protected the old.
- The hard stops refuse a command that sets `AGENT_LOOP_RUN_EXPORT`: as an assignment before a command, or through `export`, `env`, `declare`, `typeset`, `local` or `readonly`. The human sets it in the environment the agent starts with.

## Reason

- **A hidden name** stays out of `run-id.*` and `*` globs without a second pattern for exports to skip, and keeps the lock beside the file it guards.
- **The export command is the human's**, like `GOAL.md`. Refusing every way of setting it in a command is simpler and safer than checking what the command it sets would do.

## Trade-offs

- An agent can't try out an export command through `run-export.sh` while a run is active; the human runs it, or sets it before the session starts.
- A `run-id.lock` left by an earlier version is removed only once a harness call next makes or moves an id; until then it still matches `run-id.*`.

## What would reopen it

An export the harness can check before it runs, or an agent that can't set its own environment for a command.
