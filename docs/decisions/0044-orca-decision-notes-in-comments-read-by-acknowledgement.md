# 0044: In Orca, the loop's notes on a decision record are comments, and acknowledging the answer marks it read

Date: 2026-12-19

The line on goals from earlier runs under Choice was amended on 2026-12-19 (issue 167): it said a `Recorded:` line marks read only the answers given before it. The line's time is to the minute and Orca's `answeredAt` to the millisecond, so an answer recorded in the minute it was given looked later than its line and was acted on again. It now covers every answer up to the end of the line's minute. The cost: an answer the decider gives again after a reopen, after the acknowledgement but still in the line's minute, is taken as read and not acted on. The read mark's `answeredAt` checks catch one that lands before the acknowledgement, unless the run stops between the `Recorded:` line and the acknowledgement: then a re-answer given in the line's minute is taken as read at the next start, the same check-to-acknowledgement window the Trade-offs bullet on `acknowledge_decision` names. A reopen and a new answer inside the rest of that minute are unlikely.

## Context

The Orca guide kept the loop's notes on decision records (`Raised:`, `Applying:`, `Recorded:`, `Asked back:`, `No longer needed:`) as lines in a `## Decisions` section of the project's description, because a decision record took no comments or labels. That section was also the index of the goal's decisions and its read marks: a decision was unread from its `Raised:` line until its `Recorded:` or `No longer needed:` line. A follow-up question meant rewriting the whole background, since a reopen cleared the answer. And `list_decisions` returned at most 200 decisions with no cursor, so the guide needed two fallbacks for a decision filed just before a stop ([0028](0028-orca-loop-state-in-metadata-logs-in-comments.md)).

Orca since added comments on decisions, `acknowledge_decision` with an `acknowledged` filter on `list_decisions`, an exact `askerName` filter and an `after` cursor, `earlierAnswers` kept across a reopen, and `noneOfTheOptions` on an answer to a decision with options (`ky1ejs/orca` decisions 0016 and 0018, PRs 324, 325 and 327). It also made its write replies lean and let `get_task` take `fields` (its decision 0023, PR 331).

## Choice

- The loop's notes on a decision record are `[loop]` comments on the decision, with no `Raised:` note: Orca lists a decision under the goal's asker name as soon as it is filed. A new goal never writes a `## Decisions` section; an older goal adds only the lines that close its decisions there (below).
- `acknowledge_decision` is the read mark for an answered decision, set last when recording an answer, after a `get_decisions` read shows the answer is still the one acted on. A cancelled decision can't be acknowledged, so the loop marks its own withdrawals by prefixing the question with `Withdrawn:` before it cancels; one answered before the cancel lands is acknowledged without acting on it.
- A goal keeps one sign-in for its whole run, since only the filer can acknowledge. A refused acknowledgement stops the run as blocked, naming the account that filed the decision.
- The goal's unread decisions are found once a round with three `list_decisions` calls by `askerName`: open, answered and not acknowledged, and cancelled without the prefix. The cadence check still reads them by ID with `get_decisions`, which now also returns `acknowledgedAt`.
- A follow-up question is an `Asked back:` comment, then a reopen, made only if a fresh read shows the decision still holds the answer asked about. The background stays as it is, since the answer moves to `earlierAnswers`. A decider's comment that reads as an answer gets a `Please answer:` comment, which no reopen follows.
- An answer with `noneOfTheOptions` is read as an answer in the human's own words.
- Decision records need an Orca with `acknowledge_decision` (`31a9f4b` or later). Setup picks decision tasks on an older Orca with records but no acknowledgement.
- A goal from an earlier run keeps reading its `## Decisions` section: a `Raised:` line without `Recorded:` or `No longer needed:` is unread whatever Orca's acknowledgement says, since Orca marked older answers acknowledged; a `Recorded:` line marks read the answers given up to the end of its minute (`answeredAt` cut to the minute is no later than the line's time), and such an answer is acknowledged if it isn't; a `No longer needed:` line is a withdrawal. Recording or withdrawing such a decision also appends its line there, so it stops counting as unread.
- The guide passes `fields` to `get_task`, expects lean write replies, and leaves Orca's webhook tools alone.

## Reason

The decider sees comments and the acknowledgement on the decision itself, which a line in the project's description never showed them. Comments and acknowledgements need no read of the project description, and with the `askerName` filter and cursor the loop finds every decision of its goal without an index it has to keep in step. The `Withdrawn:` prefix keeps the read mark on the decision, where the list call returns it, rather than in state of the loop's own.

## Trade-offs

- A goal's set of unread decisions costs three list calls a round instead of one project read.
- The prefix changes the question the decider sees on a withdrawn decision. It is the loop's own withdrawal, and the comment beside it says why.
- `acknowledge_decision` takes no expected answer, so it marks whatever answer the decision holds. The loop checks `answeredAt` right before and compares the reply's after, and acts at once on an answer that came between. A stop between those two calls can still lose that answer, since nothing lists it as unread again.
- Goals from earlier runs read two places for their notes until they finish.

## What would reopen it

Orca adding a read mark or labels for cancelled decisions, so withdrawals need no prefix, or decisions filed through a shared account, where the filer who acknowledges isn't the loop.
