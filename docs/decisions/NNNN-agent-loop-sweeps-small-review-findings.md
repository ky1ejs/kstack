# NNNN: The agent loop sweeps small review findings into one task per goal

Date: 2026-12-18

Narrows how [0026](0026-delta-checks-confirm-small-blocking-fixes.md)'s and the round-3 rule's "the rest go to follow-up tasks" are carried out in a loop; neither is superseded.

## Context

LOOP.md step 8 and `cold-review`'s ACTION.md gave every review comment one of three outcomes: fix it in the PR, hand it to a follow-up, or dispute it. In a loop, every hand-on was its own tracker task. In a run on ky1ejs/pillar (2026-12-13 to 14), about half of the 19 merged PRs were follow-ups from review nits, several of them a few lines of docs or one test. Each cost a task, an author, a PR, CI, at least one strong-tier review, usually a second round, and three or four tracker writes, and follow-ups spawned their own follow-ups. The owner put the run at 20 to 25% of a weekly plan for 11 merged PRs. The only way not to act on a nit was a dispute, which costs another review (issue 117).

## Choice

- **A sweep task per goal.** Unless `GOAL.md` says `sweep: no`, the parent creates one task titled `Sweep`, labelled `sweep`, at decomposition. A non-blocking finding that no **Done when** check depends on and whose fix is small goes to it as one comment (the finding, evidence, file and line, the PR and the thread link) instead of becoming a task. The sweep is never assigned and never takes a slot. The parent works it once, in the first round where no other task is ready or in flight, as one task per area (folder, module or document), each one PR with its reviews on the narrower bar from the start (`narrow_bar` true). Their non-blocking findings are left for the human, not swept again. **`sweep: yes` is the default**, since the cost it saves is the problem the issue reports.
- **A follow-up depth limit.** `follow-up-depth`, default 1: a decomposed task is depth 0, a follow-up one deeper, written as a `Follow-up depth:` line in its description. A finding on a task at the limit goes to the sweep, or, with no sweep, is left for the human. `0` makes no follow-up tasks.
- **Whether follow-ups count toward done.** `follow-ups: count` (default) works follow-up tasks and the sweep before done. `follow-ups: list`, only when the human gives it, sends every finding no **Done when** check depends on to the sweep (or leaves it for the human with no sweep), never works the sweep, and at the done stop closes it in the cancelled state, naming the setting as the human's choice. A finding a **Done when** check depends on always becomes a follow-up task, whatever the settings.
- **Left for the human.** A finding with nowhere else to go gets a reply saying so and a `Left for the human:` line in the author's task comment. Every stop comment lists those lines.
- **Nothing silently dropped.** The sweep carries the goal's label, so the STATUS block's task listing shows it. Every stop comment names it, its status and the count of entries not yet worked, and a done stop lists each entry not worked.
- **Record and close.** ACTION.md gains a fourth outcome for a non-blocking finding the reviewer marked `sweep` that the author judges not worth any change: the reason goes on the thread with where it is recorded (in a loop, a `Recorded and closed:` line in the author's task comment), and the thread is resolved. A blocking finding can't be closed, and a finding the author thinks wrong is disputed, not closed.
- **The reviewer marks sweep candidates.** REVIEW.md asks the reviewer to end the opening line of a non-blocking finding with `· sweep` when it scored it below about 70, its fix is a few lines, no acceptance criterion depends on it, and waiting leaves nothing worse. A re-review checks each close and raises a finding again where the close doesn't hold.
- The merge gate's rule on replies accepts the sweep task's ID or a close's reason beside a fix commit or a follow-up ID. The harness still checks only that threads are resolved; its refusal names ACTION.md's outcomes.

## Reason

- **One PR per area, reviewed once, replaces many one-line PRs each reviewed one to three times.** The sweep's area tasks start on the narrower bar, so a nit in a sweep PR can't start another round.
- **The depth limit ends chains.** A follow-up of a follow-up was where the pillar run's tail grew; one level keeps a real fix a task and sends the rest to one place.
- **A close with a reason is cheaper than a dispute** and still on the record: the thread holds the reason, the task log holds the line, and the next review checks it.
- **The reviewer's mark is the "low score" the author can see.** The reviewer's confidence is otherwise internal to the review, and the mark ties a close to the reviewer's own view rather than the author's alone.
- **`list` stays the human's choice.** It closes the sweep unworked, which the start prompt's "cancelled by a decision" allows only because the human set it.

## Trade-offs

- Swept findings wait until the end of the goal, so main carries them longer than under one task each.
- An author can sweep a finding that turns out larger than it looked; the area task then holds a bigger PR. The narrower bar still applies to its reviews.
- Entries added after the sweep was worked, from a task that was waiting on the human, aren't worked; the stop comment lists them.
- Nothing checks the `sweep` mark or a close's reason mechanically; the next review does.

## What would reopen it

- A run where swept findings pile into area PRs too large for one review.
- A close that hid a real bug the next review missed.
- Data showing the depth limit sends fixes the goal needed to the human.
