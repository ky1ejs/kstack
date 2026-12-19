# 0023: Agent-loop authors stop at a pushed PR, and the harness waits on CI

Date: 2026-12-18

The CI wait's one-hour limit is superseded by [0024](0024-agent-loop-stops-after-an-hour-waiting-on-the-human.md): it gives up after 30 minutes. The rest of 0023 stands.

The major-update line under Choice was amended on 2026-12-18 (issue 136): it said the merge gate still needs green CI after the human's yes, which let a human approve a head whose CI later failed and let a fix merge on that earlier yes. It now says the yes is asked for only once CI on the named head has passed, and a later commit needs a new yes.

## Context

Eight agent-loop runs (Dec 10 to 14, 2026) cost about $2,035. The largest single cost was authors waiting on CI after opening a PR: shell loops of `sleep` and a check read, or a watch command, for as long as CI ran. Many harnesses keep a subagent's cached context for only about 5 minutes, so each step after a longer gap read the author's whole context again at full price. 730 such calls cost about $508, and 475 of them came straight after a poll loop or a watch command (issue 132).

LOOP.md didn't tell authors to wait on CI, but nothing told them not to, and the **bucket** evidence setting asked the author to check, once CI had run, that the links showed the change, which only waiting could do. The parent already handled red CI: reconcile's **Needs an author** case starts a fresh author when CI fails.

## Choice

- An author's work ends when its PR is pushed and its local tests pass, after opening it, actioning a review or fixing CI alike. It reports back then and never waits on CI.
- The parent waits on CI with `harness/wait-checks.sh <pr>`, run in the background where its harness wakes it when a background command ends. The script reads the PR's checks, leaving out the `loop-review` status and its job, follows the head commit, and exits with one line when a check fails, when every check has finished on two reads in a row (the repo host can list a job's check only once it is queued), or after an hour. A read that fails is tried twice more. At the end of each round the parent starts a wait for each PR whose CI is running with no failed check and no wait already running, so a wait that ran out of time is started again; after an error, that PR's CI is left to the 10-minute rounds, so a lasting error doesn't start a round every minute. Its end starts a round. Where the harness can't wake the parent that way, the 10-minute rounds cover CI, as before.
- The bucket evidence check moves to the cold review, which starts only once CI has finished.
- The engineering plugin's major-update step blocks the task when the author reports back, without waiting for CI, naming the head commit. The parent raises the approve decision only once CI on that commit has passed, with no agent waiting (the `wait-checks.sh` wait starts the round that raises it), and a commit pushed after the human's yes needs a new yes before the merge.
- A subagent that must wait for anything else waits in steps shorter than 5 minutes, or reports back and lets a fresh subagent pick up.

## Reason

- **Waiting costs most in the agent with the biggest context at the wrong moment.** A script that sleeps costs nothing; an agent's next step after its cache has expired costs its whole context.
- **Red CI already had a path.** A fresh author starts from the brief, the PR and the failing check, with a smaller context than the author that waited.
- **Fail fast:** the script exits on the first failed check, since the PR needs an author whatever the rest say.
- **The reviewer already reads the evidence links** (REVIEW.md, Visual evidence), after CI, so the check needs no new step.

## Trade-offs

- A failing check reaches a new author rather than the one that wrote the change, which costs that author's start-up reads. The analysis shows this costs far less than the waits it replaces.
- A harness that can't wake the parent on a background command's end sees CI finish only at the next 10-minute round.
- A flaky check that fails while others run starts an author before the run finishes.

## What would reopen it

A harness whose subagent cache outlasts a typical CI run, or CI fast enough that an author's wait stays under the cache's lifetime.
