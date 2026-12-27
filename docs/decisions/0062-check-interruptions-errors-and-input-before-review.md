# 0062: Authors check interruptions, errors and outside input before a PR opens

Date: 2026-12-27

## Context

On one repo that runs the agent loop, [Pillar](https://github.com/ky1ejs/pillar), cold reviews were read back over 166 merged pull requests. 92 of them were blocked at their first review. Those took a median of 2 hours from the first review to the merge; the ones that passed with no findings took a minute. About 46% of the 271 blocking findings had one of two causes: a state nobody had tried (cancelled partway, signed out, killed, a failed write, two operations overlapping), or odd or hostile input. A smaller cause was one kind of error handled as another. [Issue 264](https://github.com/ky1ejs/kstack/issues/264) has the numbers and how they were counted.

`REVIEW.md` told the reviewer to try to break a change. Nothing told the author to, and nothing named the cases.

## Choice

- **One list, in one place:** `any-tech.md` (Interruptions, errors and outside input) names the cases to answer. Everything else points at it and repeats none of it.
- **It applies only to a pull request that adds asynchronous work, stored state or outside input.** A call to another service counts as asynchronous work.
- **Each new step, record, call or input gets one entry in Evidence for each of State, Errors and Input that applies to it, naming its tests.** Text needs no entry. A situation with no test goes under Not verified, and one that can't happen is named with the reason, so it can't be mistaken for one the author missed. The pull request template says so, and so does the loop's author brief (`LOOP.md`, step 6).
- **The list is a default,** not a required rule (0015).
- **The loop names the interruptions and failures that matter when it plans a task** (`LOOP.md`, step 2, [issue 265](https://github.com/ky1ejs/kstack/issues/265)): for a task that adds asynchronous work, stored state or calls to another service, the acceptance criteria give the outcome of each case the task can meet. An outcome that is a product choice becomes a question for the human before work starts. A goal's first thin path (0055) names only the cases that would lose, leak or corrupt data. Input cases stay with the author's own check.
- **The cold reviewer goes through the same list** (`REVIEW.md`, step 5, [issue 266](https://github.com/ky1ejs/kstack/issues/266)), and its summary says which cases it checked, which it didn't and why. The next full review starts with those; a delta check only repeats them, so it stays small. Where the reviewer has no engineering rules, or a version from before the list, it falls back on `REVIEW.md`'s own items, rather than a second copy of the list.

## Reason

- **Tell the author, not only the reviewer,** as in 0055. A finding costs a review round; a case answered before the pull request opens costs a test.
- **A list, because the same few cases kept coming back.** "Try to break it" leaves each author and reviewer to think of their own.
- **The reviewer reports what it didn't check,** so a clean result can't be mistaken for an untried case. On Pillar, 113 of the 271 blocking findings came after the first review, and 48 of the 112 that could be compared were on lines that hadn't changed since the review before. A change elsewhere may explain some of the 48.
- **Only some pull requests, because the rest have nothing to answer.** A docs or layout change would fill in the list with "None", and a list people fill in by habit stops being read.

## Trade-offs

- The author decides whether the list applies, so a pull request can skip it by mistake. The cold reviewer checks the change against the engineering rules, this one included.
- The Text line is useful on every pull request, but only those that answer the list are asked it.
- It costs tests and review time on each pull request it applies to. It pays off only if it removes later rounds.
- Breaking a goal into tasks takes longer, and criteria written before the code exists miss some cases. The author's own check covers those.
- The numbers come from one repo, an iOS app and a Go service, and the causes were assigned in one pass, so the shares are approximate.

## What would reopen it

- First reviews on stateful pull requests keep blocking as often as before.
- State, error or input findings keep turning up on pull requests that skipped the list, which would argue for asking it of every pull request.
