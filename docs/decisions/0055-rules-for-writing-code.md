# 0055: Five rules for how code gets written, from The Pragmatic Programmer

Date: 2026-12-24

## Context

The engineering rules said a lot about how code ships and little about how it gets written. The cold reviewer looked for duplication, swallowed errors and changes the task didn't ask for, but no rule told the author about them first. A comparison with *The Pragmatic Programmer* (20th anniversary edition, David Thomas and Andrew Hunt), made from the authors' tips and excerpts and from readers' notes rather than the book itself, proposed six rules. The repo owner took five and left one out.

## Choice

- **Reuse** (engineering, `any-tech.md`, Writing code): look for existing code before writing new code, and keep each rule, format and constant in one place. Code that looks alike but would change for different reasons stays apart.
- **Errors** (same section): never hide an error to carry on, handle the failures you expect, and stop on a state that should be impossible.
- **Restructuring** (same section): it goes in its own pull request, before the change that needs it. In the agent loop it is its own task, linked as blocking the one that needs it (`LOOP.md`, step 2).
- **A thin path first** (`LOOP.md`, step 2): when a goal's parts have to work together, its first task after repo setup is the smallest working path through all of them.
- **Flaky tests** (`any-tech.md`, CI; `LOOP.md`, steps 6 and 9): a test that fails and then passes on a re-run gets a follow-up the first time. This adds to 0034, which settled the re-run itself. In the loop, the parent hands it on by the same settings as a review finding, so 0037's sweep and depth limit hold. A follow-up task is the usual place, since the size of the fix isn't known.
- **Left out by the owner:** a rule that an author runs each new test without the change to see it fail, and shows both runs in the pull request. They gave no reason, so none is recorded here. The reviewer still asks whether a test would fail if the criterion weren't met (`cold-review`, `REVIEW.md`).

All five are defaults, not required rules (0015). The `any-tech.md` parts ship in engineering 0.14.0 ([PR 239](https://github.com/ky1ejs/kstack/pull/239)), and the `LOOP.md` parts in agent-loop 0.15.75 ([PR 240](https://github.com/ky1ejs/kstack/pull/240)).

## Reason

- **Tell the author, not only the reviewer.** A finding costs a review round; a rule read before the code is written costs a few lines of context.
- **Agents lean the other way.** A session starts with no memory of the codebase, so a second copy is the easy path, and nothing in a task asks for restructuring. [GitClear's 2026 report](https://www.gitclear.com/the_ai_code_quality_maintainability_gap) shows copied code rising and moved code falling since 2022. It is a vendor's report and shows a trend, not a cause.
- **Parallel authors make late integration likelier.** Each sees one part, so a mismatch between parts shows only once they meet.
- **A re-run that passes hides the evidence.** 0034 keeps a flaky check from costing a commit; without a follow-up, nobody looks for the cause.

## Trade-offs

- The thin path holds back the tasks that build on it, so a goal starts with less running in parallel.
- Each restructuring task costs a PR, a CI run and a review of its own.
- A flaky test adds a task or a sweep entry to a goal that may not have caused it. `follow-ups: list` leaves it for the human.
- No script checks these rules. The cold reviewer checks the engineering ones on each PR, but sees neither the task breakdown nor the tracker, so the thin path and the flaky-test hand-on rest on the loop's parent.

## What would reopen it

- Thin-path tasks that keep growing past what a reviewer can read in one sitting.
- Flaky-test follow-ups that take up more of a run than the failures they fix.
- Tests that pass without testing the change getting through review, which would bring the left-out rule back.
