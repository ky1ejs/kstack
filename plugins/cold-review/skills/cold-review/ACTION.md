# ACTION.md

How to work through a cold review once it is posted. Every finding gets an outcome, a reply on its own thread, and a resolved thread once it is fixed, handed on, or recorded and closed.

Two callers use this file:

- the conversation where a person ran `cold-review` (SKILL.md, "After posting");
- an agent loop's author (the agent loop's `LOOP.md` step 8), which adds the loop's tracker steps around these.

The reviewer never follows this file. It only comments, and its findings are only worth having if someone else judges them.

The scripts named here sit beside this file.

`gh` takes its token by host (a token in the environment, else the login it stored for that host). The folder it runs in picks the repo for a call that names none: `gh pr`, `gh issue` or `gh repo` with no `--repo` and no URL, and `{owner}`, `{repo}` or `{branch}` in a `gh api` endpoint or `-F` value. In a folder whose remotes name another repo, such as an `upstream` remote or a fork, that call reaches the other repo. So name the PR's repo in every call: `gh api --hostname <host>` with the full endpoint, as the scripts and step 5 do, `--repo <host>/<owner>/<repo>` on a `gh pr` command, and the owner and name written out in a GraphQL query's variables (`-f owner=<owner> -f name=<repo>`), not `{owner}` and `{repo}`.

Some machines put a wrapper in front of `gh` that holds one token per repo owner and picks it per call: from `--repo`, then a URL or `repos/<owner>/<repo>` path among the arguments (or a bare `<owner>/<repo>` after `gh repo`), then `GH_REPO`, then the origin of the folder the call runs in, with a default token when none of these names a repo. One such wrapper serves github.com only: it reads `GH_REPO` as `<owner>/<repo>`, drops a leading `github.com/`, and reads any other `<host>/<owner>/<repo>` as naming no repo. A GraphQL call names no repo there, so run outside a checkout of the PR's repo (an agent's shell may start each command in the folder its session began in, not the checkout) it can get another owner's token, and GitHub answers "Resource not accessible by personal access token". The same goes for any other `gh` command that names its repo none of those ways. `review-threads.sh` and `resolve-thread.sh` set `GH_REPO` to the PR's repo on their GraphQL calls for this. Do the same on any `gh api graphql` call of your own: `GH_REPO=<owner>/<repo> gh api --hostname github.com graphql ...` on github.com, and `GH_REPO=<host>/<owner>/<repo>` on another host. Plain `gh` ignores it there.

If a call that names the repo, with `GH_REPO` set for GraphQL, still fails that way, the token can't reach the repo or lacks a permission the call needs, such as write access to pull requests for a reply or a resolved thread: check the token with `gh auth status --hostname <host>`, run with the same `GH_REPO` as the failing call (`GH_REPO=<owner>/<repo> gh auth status --hostname github.com` on github.com), so a per-owner wrapper shows the token that call got; plain `gh` ignores `GH_REPO` there. Then tell whoever started you.

## 1. Read the threads

Run `bash review-threads.sh <pr-url>`. It lists the threads of every review with a `loop-review` line on the PR, from every round, because a re-review judges earlier findings on their own threads rather than opening new ones. For each thread it prints the comment ID, the review that opened it, file, line, label, text, replies oldest first, and whether the thread is resolved. Pass a review ID as a second argument to list only that review's threads. It also prints `rounds`: `rounds.full` is the number of full cold reviews on the PR, which is the round the newest one was. From round 3, step 3 changes (see "From round 3" there).

Each thread's `label` is the newest `**now non-blocking**` or `**now blocking**` reply on it from the account that posted the finding, where there is one, otherwise the comment's own (`originalLabel`). Go by `label`, and ignore a re-label from anyone else.

Go by the thread's newest reply. Tell the reviewer's replies from the author's by what they say, not by their account: both often post as the same one.

- **Resolved thread:** skip it.
- **An outcome (fixed, handed on, disputed, recorded and closed), with nothing newer:** skip it; a later review, where one runs, judges it.
- **The reviewer confirms a fix, or accepts a follow-up or a close:** resolve the thread (step 6), or list it as still to resolve if that fails. Don't work it again.
- **The reviewer withdraws the finding:** resolve the thread (step 6).
- **The reviewer says the finding still stands:** the finding is open again. Pick a new outcome, and fix it if it is blocking.
- **No reply yet:** work through it.

A point in the newest review's summary that has no thread of its own is a finding too (step 5). A case the summary lists as one the reviewer didn't check is not a finding: the next full review starts there.

## 2. Check you can change the PR

Before the first edit, confirm that:

- the checkout is the PR's repo, on the PR's host;
- it is on the PR's head branch;
- it has no uncommitted changes that aren't yours;
- you can push to that branch (a fork's branch may not be yours).

If any of these fails, change nothing and reply on no thread. Tell whoever started you which findings are left and why.

## 3. Pick each finding's outcome

Each finding gets exactly one:

- **Fix it** in this PR.
- **Hand it to a follow-up.** Only for a non-blocking finding whose fix is out of the PR's scope or would change more than a few lines, or, from round 3, any non-blocking finding. Create the follow-up with the finding, its evidence, the file and lines, and links to the PR and the finding's thread. In an agent loop, `LOOP.md` step 8 says where it goes: a tracker task, an entry on the goal's sweep task, or a list left for the human. Outside one, it is an issue in the tracker the repo's agent guidance names, or in the PR's own repo if the guidance names none, with the `follow-up` label where the repo has one. On the repo host, write the body to a file and post it as its own command: `gh api --hostname <host> -X POST repos/<owner>/<repo>/issues -f title=<title> -F body=@<file>`.
- **Dispute it** with evidence: a test, a command and its output, or the line that shows the finding is wrong.
- **Record and close it.** Only for a finding `review-threads.sh` shows with `sweep` true: a non-blocking finding the reviewer marked `sweep` (`REVIEW.md`, "How to write a finding") as small and safe to leave when it posted it, when you judge it isn't worth any change: a wording preference, a tidy-up the code doesn't need, a case nothing reaches. Your reason goes on the thread, with where it is recorded. In an agent loop that is your task's log, as `LOOP.md` step 8 says. Outside one, the reply and your report (step 8) are the record. This closes the finding without a change or a follow-up, and no further review may follow to check it: whoever started you checks the mark before counting the close, and your reason has to stand on its own. If you think the finding is wrong, rather than not worth fixing, dispute it instead.

A blocking finding is always fixed in this PR, or disputed, never handed on or closed.

Check a finding's claims against the code before you act on it. A fix for a finding that is wrong is a regression, and a dispute is the right outcome for it.

### From round 3

Outside an agent loop, from the third full cold review on the PR (`rounds.full` of 3 or more), the PR stops taking non-blocking fixes, so it can merge instead of starting another round. In an agent loop, this applies only when the loop says the narrower bar does, whatever `rounds.full` is. Then:

- **Hand every non-blocking finding to a follow-up**, however small its fix, or record and close one the reviewer marked `sweep` that isn't worth a change. Don't fix it here and don't dispute it. If you think it is wrong, put your evidence in the follow-up, where whoever works it can close it.
- **Fix every blocking finding** in this PR, as always, or dispute it with evidence. From round 3 the reviewer calls a finding blocking only when merging without the fix would ship a bug, a security hole, lost data, an unmet acceptance criterion or a weaker test (`REVIEW.md`, "From round 3").
- **Group the follow-ups.** Findings one change would fix share one follow-up. Unrelated findings get one each, so each follow-up's PR stays small.

If nothing blocking is left, the PR needs no further review: handing on changes no code, and the latest review already shows 0 blocking. If you fixed a blocking finding with a small change, a delta check can confirm it (`REVIEW.md`, "Delta check", says how small); a disputed blocking finding, or a larger fix, needs a fresh full review. Either uses the round-3 bar too. Outside a loop there is no limit on rounds: the person decides whether to keep going. In an agent loop, `LOOP.md` ("Limits") says when that review needs the human's yes.

## 4. Fix, test and push

Make the fixes, run the repo's tests and build, then commit and push the branch. Push before you reply, so each reply can name its commit. Don't rewrite history the replies point at.

## 5. Reply on each thread

Reply on each finding's own thread. One summary comment for all of them doesn't count: a thread with no reply reads as ignored.

Write each reply to a file, named by its full path with no spaces so a hook can read it, then post it as its own command:

```
gh api --hostname <host> -X POST repos/<owner>/<repo>/pulls/<n>/comments/<comment-id>/replies -F body=@<file>
```

- **Fixed:** what changed, and the commit.
- **Handed on:** the follow-up's link or ID, and why it isn't fixed here.
- **Disputed:** the evidence.
- **Recorded and closed:** why it isn't worth a change, and where it is recorded.

Answer summary points that have no thread in one PR comment (`repos/<owner>/<repo>/issues/<n>/comments`), quoting each point with its outcome.

Never write a `loop-review` line, never open a reply with `**now non-blocking**` or `**now blocking**` (only the reviewer changes a label), and never edit, dismiss or approve a review.

## 6. Resolve fixed, handed-on and closed threads

For each thread you fixed, handed on or recorded and closed, and each one where the reviewer confirmed the outcome or withdrew the finding, run `bash resolve-thread.sh <pr-url> <comment-id>`.

Leave disputed threads open. The next cold review judges each dispute. If it withdraws the finding on its thread, whoever actions that review resolves the thread. If not, the finding stands and must be fixed or handed on.

Resolving needs the host's GraphQL API. If the script exits 3, the host or a proxy refused the call and nothing was resolved. Use another route to resolve the thread if your environment offers one, such as one the refusal names. Otherwise leave the thread, and list it in your report as still to resolve.

## 7. Start the follow-ups

In an agent loop, skip this step: the loop queues each follow-up task and works it to its own PR.

Outside a loop, work each follow-up you created as its own PR once this PR's threads are answered, unless the person asked for the review alone or said to leave follow-ups:

- **Branch.** If the fix doesn't need this PR's changes, branch from the PR's base branch, and open the follow-up's PR against it. Most do need them, since a finding sits on a line this PR changed. Then branch from this PR's head and open the follow-up's PR against this PR's branch, so it shows only the follow-up's change. Say in its description that it is stacked on this PR and must not be merged into this PR's branch: it merges only after this PR has merged and it has been rebased onto the base branch (`git rebase --onto <base branch> <this PR's head commit>`) and retargeted there, if the host hasn't retargeted it already. Merged earlier, its change would land after this PR's last review, and its closing link wouldn't close the follow-up.
- **Fix it.** Make the fix, run the repo's tests and build, and link the follow-up from the PR's description so merging it closes it.
- Run a cold review on that PR as `SKILL.md` says, and work through it with this file. Findings that review hands on become new follow-ups, but don't start them in this conversation, so the chain ends.

## 8. Report

Report:

- the round the review was;
- how many findings you fixed, handed on, disputed, and recorded and closed, with the reason for each one closed;
- the fix commits and each follow-up's link, with its PR and, for a stacked PR, that it merges only after this PR, once rebased and retargeted;
- each thread still open, and why;
- that a fresh cold review is due before merging when any finding was blocking or disputed, since it checks the fixes and judges the disputes. A close starts no review, so the reasons listed above are the person's to check. From round 3, say which blocking findings that review has to confirm, so the person can choose whether to run it.
