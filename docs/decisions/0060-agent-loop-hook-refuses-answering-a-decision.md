# 0060: the hard stops refuse the loop answering a decision, not reopening one

Date: 2026-12-26

## Context

In a live run on Orca the run parent asked the human in the session, filed the decision afterwards, and called `answer_decision` with their choice, twice (issue 227). `trackers/orca.md` forbids it, but `DECISIONS.md` gave the general path first and that exception last, and the call succeeds because the loop signs in as the decider's own account.

The issue suggests refusing `answer_decision` and `reopen_decision` in the hook, and not counting an answer the loop recorded itself.

## Choice

- While a run is active, `hard-stops.sh` refuses any MCP tool whose name ends in `answer_decision`, for every agent and session in the repo.
- `reopen_decision` passes, with the rest of the decision tools.
- `DECISIONS.md` says to check the tracker guide first in an interactive session, and to raise the decision before pointing the human to it.
- No rule for telling the loop's own answers from the decider's.

## Reason

- **The ending, not the full name:** each client names the MCP server its own way (`mcp__Orca__…`, `mcp__claude_ai_Orca__…`, `MCP:…` or the bare tool name in Cursor). The existing hook wiring already sends every MCP call to the script, so no agent's hook file changes.
- **Reopening is the loop's own step.** It is how the loop asks back when an answer doesn't settle the question, and how it treats a decision closed without an answer (`DECISIONS.md`, "Reading the answer"). Refusing it would leave the loop holding an unclear answer with no way to ask. Reopening records no answer: the old one stays readable, and the decision blocks again.
- **The data can't show who answered.** Orca records the account and the time of an answer (`answeredBy`, `answeredAt`), not the client. The loop often signs in as the decider, so both kinds of answer look the same.

## Trade-offs

- A human who asks a session in the repo to answer a decision for them is refused too while a run is active. They answer in the tracker, or from a session elsewhere.
- An answer sent another way, such as a script calling the tracker's API, isn't seen. `DECISIONS.md` still forbids it.
- The hook is off until intake writes the `loop/active` marker, which happens after the setup is confirmed. So in a run with no interactive session it doesn't cover "Confirm goal setup", or any decision raised beside it, until then. Only the written rule does.
- An answer an earlier run recorded itself is read as the decider's.

## What would reopen it

- Orca recording which client or agent gave an answer.
- A tracker whose guide has the loop pass on the human's words through a tool with this name.
