---
name: cold-review
description: Cold adversarial review of one GitHub pull request, on github.com or GitHub Enterprise Server, by a reviewer with no knowledge of how the change was written. Reads the PR, its acceptance criteria and the repo's agent guidance, runs the tests, tries to break the change, scores each finding by confidence, and posts one comment-only review with labelled inline comments anchored to the exact diff lines and a machine-readable loop-review verdict. The reviewer records findings only, and never fixes, approves, merges, pushes or resolves. When a person asks for the review in a conversation, the conversation then works through every finding after posting: fixes it, hands it on, disputes it or closes a marked nit, replies on its thread, and resolves all but the disputed threads. From round 3, only must-fix findings block; the rest go to follow-up PRs. Use when asked to review, critique or leave comments on a PR, to review and fix a PR, for a cold, fresh or adversarial review, or when an agent loop starts a reviewer.
argument-hint: "[pr-url]"
---

# Cold review

The review itself is `REVIEW.md`, beside this file. Working through the findings once the review is posted is `ACTION.md`, beside it. Who carries out each depends on how you were started.

## Started by an agent loop or another agent

You are the cold reviewer. Follow `REVIEW.md` from start to end, and read it before you open the PR. Post the review yourself unless you were asked for a draft.

You get the PR, the task's acceptance criteria and the repo's agent guidance. If anyone gives you the author's brief, report or reasoning, don't read it: the review is only worth having if it rests on what the PR shows.

## Asked by a person in a conversation

The conversation may hold how the change was written, or reasons already accepted for its weak spots. A reviewer who has read that inherits it. So don't review in this conversation: start a fresh agent that has never seen it, and pass on only:

- the PR's URL;
- the acceptance criteria, if the person gave any, in their words;
- where the repo's agent guidance is, if there is a checkout;
- the path of `REVIEW.md`, to follow from start to end;
- that this is a draft: it builds the review, returns the review file, its contents and the command that posts it, and posts nothing;
- whether drafts and nits are in scope, if the person said.

Nothing else: not the person's other messages, not your view of the change, not what was decided about it. Where your tool has this plugin's reviewer agent, use it: `cold-reviewer`, or `cold_reviewer` where agent names use underscores.

When the draft comes back, show the person the summary, each inline comment with its file, line and label, and each re-label reply the reviewer returned, with its thread. Say that once it is posted, you'll work through every finding as `ACTION.md` says, unless they want the review alone. Once they say yes, post it with the command the fresh agent returned, the one `build-review.sh` printed. If it returned none, post with `gh api --hostname <host> -X POST repos/<owner>/<repo>/pulls/<n>/reviews --input <absolute path of the review JSON>`, taking the host from the PR's URL, so an Enterprise PR isn't posted to github.com. If it returned re-labels for earlier findings, check every one against its finding's account before you post any, as `REVIEW.md` ("From round 3") says; where `GET /user` is refused, the first reply is that check. If one wouldn't count, post no more of them and no review, and tell the person, as below. Otherwise post the replies, then the review. Then give them the review's URL. One yes is enough: don't ask again before posting, or before working through the findings.

If you can't start a fresh agent, say the review won't be cold, then follow `REVIEW.md` yourself.

Change nothing in the PR before the review is posted, even if the person asked for fixes. The review has to show the PR as the reviewer read it.

## After posting

**Started by an agent loop or another agent:** end with the review's URL, the verdict, and the counts of blocking and non-blocking findings. Stop there. The loop's author works through the findings. If you posted no review because an earlier finding needs a new label that your account can't give (`REVIEW.md`, "From round 3"), say that instead, with the accounts, each finding with the label it needs, and any re-label reply you posted before you found out.

**Asked by a person:** work through every finding as `ACTION.md` says, in this conversation, not in the reviewer: fix it, hand it to a follow-up, dispute it, or record and close a nit the reviewer marked `sweep`, reply on its thread, resolve the fixed, handed-on and closed threads, and start the follow-ups' own PRs. The reviewer stays comment-only. Skip this only when the person asked for the review alone, or `ACTION.md` step 2 stops you. Then end with the review's URL, the verdict, the counts, and the findings left open.

If the reviewer posted no review because an earlier finding needs a new label that its account can't give, tell the person the accounts and those findings, and ask how to go on: running the review again from the account that posted them lets it re-label them.

When the findings are handled, end with the review's URL, the verdict, and `ACTION.md`'s report.
