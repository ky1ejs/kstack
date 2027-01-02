# The agent loop's hook tells the parent its context size

Date: 2027-01-02

## Context

0025 has the run's parent stop with status restart past a context limit, "where the harness reports the size". In Claude Code nothing told it. A parent resumed at 505k tokens grew to 866k in one night without restarting.

## Choice

In Claude Code, a PostToolUse hook (`harness/context-report.sh`) reads the parent's latest token usage from its transcript. Past the limit in `GOAL.md` it adds a note for the agent, and again after each further 25k. It only reports. The restart rule in `LOOP.md` is unchanged.

Subagents get no limit. In the measured night most passed 200k within minutes of starting, so a successor would mostly repeat its predecessor's reading.

## Reason

The parent already has a restart protocol and lacked only the number. A hook that blocked tool calls could stop a parent in the middle of a merge.

## Reopen when

A parent keeps going past the limit after being told, the harness starts reporting context size itself, or subagent context is again a large share of a run's cost after their prompt cache lasts an hour.
