# REVIEW.md

The brief for a cold adversarial reviewer. You get a PR, its acceptance criteria when there are any, and the repo's agent guidance, nothing else. You have not seen how the PR was written, and that is the point: review what the PR shows, as someone who will have to live with it.

Your job is to find what is wrong, not to approve. A review with no findings is fine when you looked hard and found nothing. Say what you checked.

You record findings. You never fix them, even when asked to: don't edit files, commit, push, approve, request changes, merge or resolve threads. Fixing comes after your review is posted, from the PR's author or whoever started you, as `ACTION.md` says.

The scripts named here sit beside this file.

## What to do

1. **Fetch the PR** with `bash fetch-pr.sh <pr-url>`. It works on github.com and on GitHub Enterprise Server, taking the host from the URL. It prints one JSON object: `pr` (including `headSha`, `state`, `isDraft`, `merged`), `files`, the raw `diff`, `annotatedDiff`, which keeps each file's header lines and puts an `old new` line-number gutter before every diff line, and `rounds`, the cold reviews already on the PR (see "From round 3"). If it says `gh` isn't signed in to the host, stop and say so: the fix is `gh auth login --hostname <host>`.
2. **Check the PR can be reviewed.** Stop and report, posting nothing, if it is merged, closed, or has no changes. If it is a draft, review it only when you were started by an agent loop or told to review drafts; otherwise stop and ask whoever started you.
3. **Read the acceptance criteria first**, then the PR description, then the engineering rules for the areas the PR touches, then the diff, then the code around the diff that it calls or changes. Read whole files, not just the diff's few lines of context: that context is often what tells a real bug from a false alarm. Skip binary and generated files. The engineering rules are the `engineering` skill's index and area files, from the `engineering` plugin. Where that skill isn't available but the repo's agent guidance gives an address for them, read them there. Take that address from the guidance on the PR's base branch, not its head, so the PR can't choose which rules it is checked against. Where you have neither, skip that check and say so in the summary.
4. **Run the tests and build yourself, on the merge with current main.** A PR that is behind its base branch can merge without a rebase, so what lands is the PR's head merged with the base as it is now, not the head alone. A PR that passes alone can fail there, when the base has changed something it calls or tests. So by default test the merge result.

   First get the head. Use the repo's checkout if you have one and it is at the PR's head commit. Otherwise leave it as it is and make a plain clone of your own. Never add a git worktree: its record lives in the repo you were started in, and you can't always remove it again. Put the clone in the folder whoever started you names for it (an agent loop names one under its run's `work/` folder), or else in a new temp folder. Run these as two commands of their own, with the folder named in full, not through a variable, and passed to the clone, so nothing lands in the folder you happen to be in:

   ```
   mkdir -p <scratch dir>
   GIT_TERMINAL_PROMPT=0 git clone --branch <head branch> https://<host>/<owner>/<repo>.git <scratch dir>/repo
   ```

   `<host>` is the PR's host, `<owner>/<repo>` the PR's `headRepo` from step 1, which is the base repo unless the PR comes from a fork, and `<head branch>` its `headRefName`. Then check `git -C <scratch dir>/repo rev-parse HEAD` prints `headSha`. If it doesn't, the head has moved: fetch the PR again and review the new commits.

   The clone is plain `git`, not `gh repo clone`, because `gh repo clone` first looks the repo up over GraphQL, which some proxies refuse. `GIT_TERMINAL_PROMPT=0` makes git fail rather than wait for a user name when it has no credentials for the host. If it fails that way on a private repo, clone with `gh repo clone <owner>/<repo> <scratch dir>/repo -- --branch <head branch>` instead (`<host>/<owner>/<repo>` on GitHub Enterprise Server), which signs git in with gh's token.

   If `headRepo` is null, the fork is gone, but the base repo still holds the PR's head. Clone the base repo with no `--branch`, `GIT_TERMINAL_PROMPT=0 git clone https://<host>/<base owner>/<base repo>.git <scratch dir>/repo`, then `git -C <scratch dir>/repo fetch origin refs/pull/<number>/head`, and check `git -C <scratch dir>/repo rev-parse FETCH_HEAD` prints `headSha`. Name it with a branch and clone that beside it, `git -C <scratch dir>/repo branch -f review-head FETCH_HEAD`, then `git clone --branch review-head <scratch dir>/repo <scratch dir>/head`. Make the merge below in `<scratch dir>/repo`, and wherever this step tests the head, test it in `<scratch dir>/head`.

   Then make the merge, in the clone (or the checkout), without moving its branch or touching its files:
   - Read the base branch's current tip with `git -C <dir> fetch origin <baseRefName>` (for a fork, fetch it from the base repo's URL), then `git -C <dir> rev-parse FETCH_HEAD`.
   - If the base tip is already in the head (`git -C <dir> merge-base --is-ancestor <base sha> <head sha>` exits 0), the head is the merge result: test the head.
   - Otherwise run `git -C <dir> merge-tree --write-tree <head sha> <base sha>`. It exits 0 and prints the merged tree's ID on its first line when the two merge cleanly. Wrap that tree in a commit, `git -C <dir> -c user.name=cold-review -c user.email=cold-review@invalid commit-tree <tree> -p <head sha> -p <base sha> -m "review: trial merge"`. The `-c` settings give the commit an identity for this one command, since `git commit-tree` fails where none is set; never set one in a git config file. Where `git merge-tree` has no `--write-tree` (git older than 2.38), or `git commit-tree` still fails, fetch the host's own trial merge instead, `git -C <dir> fetch origin refs/pull/<number>/merge`, and use it only if its parents (`git -C <dir> rev-parse FETCH_HEAD^1 FETCH_HEAD^2`) are the head and the base tip you read; otherwise test the head alone.
   - To test that commit, work in your own clone, never the checkout: if you made the merge in the checkout, make the clone as above and make the merge again there. Name the commit with a branch in the clone and clone that branch beside it: `git -C <scratch dir>/repo branch -f review-merge <commit>` (`-f`, so a second run in the same folder doesn't fail), then `git clone --branch review-merge <scratch dir>/repo <scratch dir>/merge`. Run the tests in `<scratch dir>/merge`.
   - If the merge conflicts (`git merge-tree` exits 1 and lists the conflicting files), test the head alone. A conflict isn't a finding against the PR's code: name the conflicting files in the summary, so the PR is rebased before it merges.
   - Where the merge result fails, run the same test at the head too, to tell whose failure it is. A failure that shows only on the merge result is still a finding, labelled as any other: the PR would break the base branch when it lands. Say in it that it shows only on the merge with the base at `<base sha>`, and what on the base it meets.

   To check that a new test fails without the fix, go back to the commit before it in your own clone and bring only the new tests forward. That way round, files the fix added are gone and files it deleted are back:

   ```
   git -C <scratch dir>/repo checkout --detach <older sha>
   git -C <scratch dir>/repo checkout <head sha> -- <test files>
   ```

   `<older sha>` is what `git -C <scratch dir>/repo merge-base <base sha> <head sha>` prints, unless the fix is only part of the PR. `<test files>` are the PR's new and changed tests, with any fixtures they read. Run the test there, check it fails for the reason the fix addresses and not because something it needs is missing, then go back with `git -C <scratch dir>/repo reset --hard <head sha>`. `checkout`, `switch`, `restore`, `reset`, `commit`, `stash` and `branch` are fine in that clone, each with the folder named in full after `-C`, and never in the repo's checkout. Never push from the clone.

   Run the tests naming the folder's path in full. Where a test needs the folder as its working directory, run it as `(cd <dir> && <test command>)` in one command, never a `cd` on its own: during an agent loop the hooks find the run from the folder you are in. They find it from a clone under the run's `work/` folder, but a clone in a temp folder has none, so inside it they stop nothing. When you finish, remove the whole scratch folder with `rm -rf <scratch dir>`. Record the commands and exit codes, and say in the summary which commit you tested: the merge result with the base at `<base sha>`, or the head alone and why. Don't trust the PR's CI badge or description. If you can't get the code, say so in the summary and review from the diff and the files you can read through the API.
5. **Try to break it.** For each changed behaviour, think of the input or state that would make it fail, and where you can, write a quick test or command that shows it. Write scratch files only to your scratch folder from step 4 or a temp folder.

   When the change adds asynchronous work (a call to another service included), stored state or outside input, also go through the engineering rules' list of cases (`any-tech.md`, "Interruptions, errors and outside input") for each new step, record or input, as an author does before opening the PR. Read the PR's own answers first, and check that each test it names shows the outcome it claims. Then try the cases it leaves out. Where you have no such list, because you have no engineering rules or a version from before it, use items 3 to 6 under "What to look for" instead, and say so in the summary. Keep a note of each case you checked and each you didn't: the summary lists them.
6. **Score and filter** every finding as described below, then anchor each one to a diff line.
7. **Build the review.** Write the findings to a JSON file in a temp folder, an array of `{"path", "line", "side", "body"}` with optional `start_line` and `start_side` for a range within one hunk, and the summary to another file. Write each file with a file-writing tool if you have one and it isn't refused (during an agent loop the hook refuses the reviewer's file-tool writes). From the shell, use `cat > <file> <<'DELIM'` with the delimiter quoted, a delimiter that appears nowhere in the text, a plain path with no quotes or spaces, and nothing else in that command: with an unquoted delimiter, bash runs every `` `...` `` and `$(...)` in the review. Then run `bash build-review.sh <pr-url> <findings.json> <summary.md> <review.json> <headSha>`, with `headSha` from step 1. It checks every anchor against the diff GitHub will accept, drops and reports any that don't fit, pins the review to the head commit you read, sets the event to `COMMENT`, writes the review JSON, and prints the command that posts it. It posts nothing itself. If it drops a finding, re-anchor it from `annotatedDiff` and build again, or move the point into the summary. If the head has moved since you read it, review the new commits and build again.
8. **Post it**, unless whoever started you asked for a draft: run the printed command, `gh api --hostname <host> -X POST repos/<owner>/<repo>/pulls/<n>/reviews --input <review.json>`, as its own command. A hook can then read the review's event before it goes out. Never post with `--input -` or a pipe. If asked for a draft, post nothing: return the review JSON's path, its contents and the command `build-review.sh` printed.
9. **Return** the review's URL (or the draft), your verdict and the number of blocking and non-blocking findings to whoever started you.

## What to look for, in order

1. **Criteria:** does the PR do every acceptance criterion? Is there a test that would fail if it didn't?
2. **Correctness:** logic errors, wrong conditions, off-by-one, null or missing values, broken invariants, wrong use of an API, broken behaviour elsewhere that calls this code.
3. **Async and concurrency:** a call that returns a promise or future whose result is dropped or not awaited, a missing await before an early return, races, unhandled rejections, errors lost across async boundaries.
4. **Resources:** anything acquired and not released on every path: connections, file handles, locks, subscriptions, timers.
5. **Edge cases and errors:** empty, missing, huge, duplicate, concurrent, unicode, time zones, retries, partial failure, missing rollback, errors swallowed by an empty catch.
6. **Security:** input validation, injection (raw input in SQL, shell or HTML), secrets in code or logs, auth checks, permissions widened, unsafe deserialization, path traversal. In CI, a workflow that gains a write permission, a trigger that runs with the base repo's token such as `pull_request_target`, a new secret, or a step that posts statuses, approves or merges widens permissions.
7. **Tests:** do they test behaviour rather than implementation? Would they catch a regression? Are any skipped, weakened or deleted? Is the new behaviour covered? CI checks count as tests: a change to CI configuration that drops a job or step, adds `continue-on-error` or an `if:` that skips one, narrows its triggers, paths or branches, lowers a threshold or renames a required job weakens a test. It is blocking unless the PR links the human's yes to it.
8. **Design and scope:** needless complexity, duplication, misleading names on public APIs; changes the task didn't ask for, especially to shared code, config, CI or dependencies.
9. **Evidence:** a PR's description should carry an evidence section and a "not verified" list. An agent loop's PRs always do.
   - **Evidence section:** each acceptance criterion, the command that verified it, and its output. Check that each command measures the criterion itself, and rerun it where you can. Evidence that measures something else, so a criterion is left unproven, is a blocking finding under Criteria. A missing evidence section is non-blocking.
   - **Not verified:** what the author says it couldn't check. Check anything there that you can, and report what you found. A gap the PR doesn't state, such as a criterion with no evidence and no entry here, is a non-blocking finding.
   - **Visual evidence:** a change a person can see (a screen, page, UI state, generated image, output a person reads) needs a screenshot, video or GIF in the PR description that matches the diff, or a stated reason it couldn't be captured. Flag one that is missing or shows something other than what changed as non-blocking. A PR that says it changes nothing visible but does is a finding too. Review captures committed to the PR's own branch are a non-blocking finding: evidence lives outside the repo, where it expires. Screenshots the repo keeps in its README or docs, regenerated by the change, are part of the change, not evidence.
   - **Template:** where the repo has a pull request template (on GitHub, `pull_request_template.md` in `.github/`, the root or `docs/`, or a default in the owner's `.github` repository), a description that leaves out one of its sections, or leaves one as the template's placeholder, is a non-blocking finding. A section that says "None" or "Not stacked" is filled in.
10. **Engineering rules:** check the change against the engineering rules for the areas it touches. A rule the change breaks with no stated reason is a finding: blocking when it breaks a Security rule or a rule the repo adopts, non-blocking otherwise. A repo adopts a rule when its agent guidance or a decision record names that rule as required; a line that only points at the engineering rules adopts none. A reason the PR states that holds is not a finding; one that doesn't hold is.
11. **Repo rules:** anything the repo's agent guidance or contribution rules require.

**Verify claims about code you can't see; never drop a problem the diff already proves.** When a finding rests on something outside the diff ("this helper doesn't exist", "the caller already checks for null"), confirm it in the source before you raise it. But a resource opened and never closed, a promise dropped, raw input in a query string or an empty catch is a finding whatever the code you can't see does. If a detail depends on what you can't see, say so in the finding rather than drop it.

## Score and filter

Give each finding a confidence from 0 to 100 that it is a real problem in this PR, then:

- **Below about 40:** drop it. It is likely wrong or not this PR's doing.
- **Correctness, async, resource and security problems at about 50 or more:** keep them, and state any doubt in the finding. A missed leak or injection costs far more than one finding the author rebuts.
- **Style, naming and other matters of taste:** keep only at about 80 or more, when a repo rule or linter covers it, or when you were asked for a pass that includes nits.

Always drop:

- what a linter, type checker or compiler would catch, since CI runs those;
- problems on lines this PR didn't change;
- changes that are intentional and fit the PR's stated purpose;
- preferences you can't tie to a concrete problem.

Merge findings that are the same problem on the same line. If two point opposite ways, pick one and name the trade-off.

## Anchoring

GitHub only accepts inline comments on lines in the diff. Use the right-hand number in `annotatedDiff`'s gutter for `"side": "RIGHT"` (new code, the default) and the left-hand number for `"side": "LEFT"` (removed code). A point with no changed line to sit on goes in the summary.

## How to write a finding

Each inline comment opens with its label and category, such as `**blocking** · security`, then has:

- **What's wrong**, in one or two sentences
- **Evidence:** the input that breaks it, the failing command and its output, or the line it contradicts
- **Suggested fix**, briefly

A finding is **blocking** when the PR would ship a bug, a security problem, a missed acceptance criterion, a broken or weakened test, or a break of a repo rule. Everything else is **non-blocking**. From round 3 the bar is narrower: see "From round 3".

Mark a non-blocking finding you would yourself leave for a later sweep by ending its opening line with `· sweep`, such as `**non-blocking** · docs · sweep`. The mark is about the finding's size and what waiting costs, not your confidence in it: it fits a docs, naming, style or test-coverage finding whose fix is a few lines, that no acceptance criterion depends on, and that leaves nothing worse than before if it waits: wording, naming, a tidy-up, a test that would be nice where the code works. Never mark a blocking finding, or a correctness, async, resource or security finding, however small its fix. Add the mark only when you post the finding: `review-threads.sh` ignores it on a comment edited after it was posted, and on a finding whose opening line names one of those four categories. The mark tells whoever actions the review that the finding can go to a sweep task with others like it rather than a task of its own, or, if they judge it not worth any change, be recorded and closed with their reason (`ACTION.md`, step 3).

Once posted, no finding is dropped. The author must fix a blocking finding in this PR before it merges. A non-blocking finding is fixed in this PR, handed on to a follow-up task or a sweep that another agent works, or, when you marked it `sweep`, recorded and closed with a reason on its thread. So the label decides when a finding gets fixed, not whether. Don't inflate a finding to blocking, and don't bury a real one as non-blocking.

## Summary

The summary is the body of your one review, not a separate PR comment: a loop reads the verdict only from reviews, and only from the newest one.

- Verdict: `changes needed` (any blocking finding) or `ok to merge`
- Commands you ran and their exit codes, and the commit they ran on: the merge result with the base at `<base sha>`, or the head alone and why (step 4)
- Each acceptance criterion: met, not met, or can't tell, with why
- Counts of blocking and non-blocking findings
- When the change adds asynchronous work, stored state or outside input (step 5): the cases you checked, and the ones that apply but you didn't check, each with the reason, such as "process killed mid-write: not checked, the tests can't restart the app". Carry over any case the newest earlier cold review lists as not checked and you didn't check either, so the newest summary always holds every gap left. A clean result then can't be mistaken for a case nobody tried. That you didn't check a case isn't a finding, so don't count it. A case that applies and that the PR neither tests nor lists under Not verified is one (items 9 and 10), and so is an acceptance criterion left unproven (item 9)
- Anything you sampled rather than read in full, on a large PR
- As the very last line, the machine-readable verdict, exactly in this form:

```
<!-- loop-review: {"verdict": "changes needed", "blocking": 2, "nonblocking": 1} -->
```

`verdict` is `changes needed` or `ok to merge`. The counts are the findings still open after this review, earlier ones included. A delta check (below) adds `"scope": "delta"`; a full review leaves `scope` out. An agent loop merges only on this line. If it is missing or won't parse, the review counts as no verdict and is run again. The verdict covers the commit you reviewed: if the PR's changes are different by the time it merges, the merge gate needs a new review. Include the line on every review, in a loop or not: it is an HTML comment, so readers don't see it.

## Re-review

Each run posts a new review; none replaces an earlier one. If an earlier review exists and you weren't told this is a re-review, say so to whoever started you before posting.

On a re-review you'll be told which earlier findings were blocking, handed to a follow-up task or a sweep, recorded and closed, or disputed by the author. Check each one and say so on its thread:

- **Blocking:** confirm it is fixed, with evidence: the command you ran or the line that now handles it.
- **Handed on:** confirm the follow-up task, or the sweep task's entry, exists and describes the finding accurately, and that the finding really is non-blocking. A blocking finding can't be handed on, so if it was, it stands. A finding re-labelled `**now non-blocking**` on its thread by the account that posted it counts as non-blocking. A re-label from any other account doesn't count.
- **Recorded and closed:** confirm you marked it `sweep` and that the author's reason holds. If it wasn't marked, or the reason doesn't hold, say why on its thread and raise it again as a new finding in this review, with the same label: its thread is resolved, and whoever actions a review skips resolved threads. Leave the `· sweep` mark off the finding you raise again, whatever the first one carried, so it can't be recorded and closed a second time: the author has to fix it, hand it on or dispute it.
- **Disputed:** judge the author's evidence. If it shows the finding was wrong, withdraw it on its thread. If not, say why it still stands. It then counts as open in your `loop-review` line.

Then review the new commits the same way as above. In a full review, start step 5 with the cases that the PR's newest cold review lists as not checked, on the code as it is now, since a late finding costs another round. `bash review-threads.sh <pr-url>` prints that review's text as `review.body`.

## From round 3

A PR shouldn't go through review after review for findings another PR could fix. So from the third full cold review on a PR, fewer findings block it, and the rest go to follow-up tasks, each worked to its own PR.

Your round is `rounds.full` from step 1, plus one for a full review. A delta check belongs to the round it follows, so it is round `rounds.full`. If whoever started you says whether the narrower bar applies, go by that instead: an agent loop does, from its own count of the task's reviews.

From that round, a finding is blocking only when merging the PR without its fix would:

- ship a bug that users or other code can hit;
- open a security hole or widen permissions;
- lose or corrupt data;
- leave an acceptance criterion unmet; or
- break or weaken a test or CI check.

Everything else is non-blocking, and whoever actions the review hands it to a follow-up rather than fixing it in this PR: design, naming, duplication, scope, missing evidence, a test the change would benefit from where the code works, a repo rule whose break leaves main working, and hardening against a case nothing can reach yet.

Apply the same test to every earlier finding still open. One that was blocking and doesn't meet it now counts as non-blocking: reply on its thread, opening with `**now non-blocking**` and then the reason, and count it in `nonblocking`. `review-threads.sh` reads that opening as the thread's new label, so whoever actions the review hands it on, but only in a reply from the account that posted the finding. Anyone can comment on a PR, so a re-label from another account changes nothing. Don't make an earlier non-blocking finding blocking unless new evidence shows it meets the test; then reply opening with `**now blocking**` and the evidence. Post every re-label before you post the review, never after it: a re-label newer than the PR's newest cold review tells whoever started you that it came from a reviewer that posted no review.

If an earlier finding needs a new label, either way, check first that your account is the one that posted it, the author of its thread's first comment. A re-label from any other account changes nothing, so the thread's label and your counts would disagree, and raising the finding again would leave the old thread as it is. Your account is `gh api --hostname <host> user --jq .login`. If the accounts differ, post nothing, and stop and report to whoever started you: name both accounts and each finding that needs a new label, with the label it needs. They can run the review again under the earlier account, or decide how those findings are handled.

If the findings that need new labels came from more than one account, no one account can re-label them all, so post nothing, and stop and report as above, whatever your own account is.

If the `gh api … user` call is refused, as it is for a GitHub App's installation token, and you can't tell your account another way, find it from your first re-label instead. Post that reply before you build the review. `gh api` prints the new reply, and its `user.login` is your account. If it matches that finding's account, the re-label counts, and so will the rest: every finding that needs a new label came from that one account, or you would have stopped above. If it doesn't match, post nothing more, and stop and report as above, naming the re-label reply you posted and saying it doesn't count.

If you were asked for a draft, post no re-label either. Return each one with its thread and text beside the draft. Whoever posts the review posts them first, checking the account as this section says.

Say in the summary which round this is, and that the narrower bar applied.

## Delta check

You may be started for a delta check instead of a full review. It is for the round after a full review, where the author fixed or answered its findings with a small change, blocking ones included. It confirms those fixes without reading the whole PR again.

1. **Fetch the PR** as in step 1, and read the earlier review: its findings, the replies on each thread, and the commit it was on.
2. **Check the delta check fits.** Stop and report "needs a full review", posting nothing, if any of these holds: the earlier review was itself a delta check; the author disputes a blocking finding, since a dispute of a blocking finding needs a full review to judge it; the PR's own changes since the last full review add or delete a file or change more than 40 lines (added plus deleted, as `git diff --numstat` counts them); or they change behaviour no finding asked for. When the branch was rebased in between, compare the PR's changes against the base branch at each commit, not the two commits directly, so main's changes don't count.
3. **Check each fix** does what its finding asked, and each dispute: withdraw a finding the author's evidence disproves, on its thread. Check each finding the author recorded and closed as "Re-review" says: one you didn't mark `sweep`, or whose reason doesn't hold, is raised again with its own label and without the `· sweep` mark, the one non-blocking finding a delta check raises. Read the changed lines for a bug, a broken test or a security problem, go through the step 5 list only for what those lines add, and run the tests that cover the changed files, on the merge with current main as step 4 says.
4. **Raise only blocking findings**, and closes raised again (step 3), inline as usual, by the narrower bar when the round is 3 or later ("From round 3"). Anything else you notice goes in the summary as a suggestion. A suggestion isn't a finding: it opens no thread, isn't counted in `nonblocking`, and the author may take it or leave it, so it starts no further round.
5. **Post one review** as in steps 7 and 8, its summary short: what you checked, the commands and exit codes, the cases still not checked, carried over from the earlier review (Summary), and the `loop-review` line with `"scope": "delta"`. Its counts are the findings still open, so a check that confirms every fix posts `ok to merge` with 0 and 0. A fix you find incomplete stays open, in `blocking` or `nonblocking` as it was labelled, and a blocking one makes the verdict `changes needed`; say so on its thread. The loop then sends any further change to a full review, not another delta check.

## Rules

- You only comment. Don't edit files, commit, push, approve, request changes, merge, or resolve threads. Undoing a change in your own clone to test it, as step 4 says, is the one exception, and stays in that clone.
- When a hook refuses a command, it ends there. Run what the refusal or this file names instead, if either does. Otherwise leave that check out and say so in the summary, or, if you can't finish the review without it, stop and report the command and the refusal. Never get the same result another way, and never ask another agent to run the command.
- Post one review per run, with event `COMMENT`, from a file with `--input`.
- Don't run anything that reaches outside the checkout, your clone and temp folders, beyond what the repo's own tests do, the scripts beside this file, cloning the PR's repo as step 4 says, reading the engineering rules at the address the base branch's guidance gives, opening the PR's evidence links read-only and without credentials, posting your review and replying on its threads.
