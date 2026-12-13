# Decision records

One file per settled choice: the context, the choice, the reason, the date and what would reopen it. A changed decision gets a new record that supersedes the old one; the old one stays.

- [0001](0001-approvals-through-a-review-gate.md): pull requests are approved through a review gate and an approver app, never with GitHub Actions' own token
- [0002](0002-admins-bypass-only-through-pull-requests.md): on the default branch, admins bypass rules only through a pull request
- [0003](0003-minor-dependency-updates-merge-on-their-own.md): Dependabot's minor and patch updates merge on their own once CI passes; majors and GitHub Actions updates wait for a person
- [0004](0004-engineering-plugin-points-sessions-at-its-rules.md): the engineering plugin points every session at its rules with a short pointer, from a hook or a Cursor rule, and never loads the rules themselves
- [0005](0005-agent-loop-checks-for-answers-on-its-own-cadence.md): the agent loop checks for answered decisions every few minutes on its own cadence, and keeps checking slowly for a while before it stops waiting
- [0006](0006-agent-loop-start-on-a-waiting-run-writes-nothing-without-an-answer.md): a start on an agent loop stopped waiting checks for answers first and, finding nothing new, stops without writing anything (supersedes 0005's restart rule)
- [0007](0007-agent-loop-merges-on-green-without-an-up-to-date-branch.md): the agent loop merges a PR that is behind main when CI passed and it merges without conflicts, watches main and fixes a break with a new task; `require-up-to-date: yes` turns the up-to-date rule on, and a merge queue is the answer at scale
- [0008](0008-agent-loop-answer-check-may-take-a-few-reads.md): the check for answers is the cheapest read each tracker guide names, one list call or a few reads made in one turn, so a check still costs one turn for its reads (supersedes 0005's one list call)
- [0009](0009-agent-loop-start-on-a-done-run-writes-nothing.md): a start on an agent loop stopped as done writes nothing and says the schedule can be ended; a failing, blocked or over-budget stop still takes a round (supersedes 0006 for stops other than waiting)
- [0010](0010-agent-loop-report-only-main-checks.md): a failed check on main holds merges only if main's rules require it on pull requests, it ran on the PR, or a `gate-main-check` line names it; any other failed check, such as a post-merge upload, is report-only and raises a decision
- [0011](0011-agent-loop-checks-for-answers-every-5-minutes.md): while a decision is open, the agent loop checks for answers every 5 minutes by default, not 10; the 20-minute check while the run waits only on the human is unchanged (supersedes 0005's 10-minute cadence)
- [0012](0012-agent-loop-waits-for-answers-checking-every-10-minutes.md): while the run waits only on the human, the agent loop checks every 10 minutes for 8 hours by default, not 20 (supersedes 0005's 20-minute waiting check)
- [0015](0015-engineering-required-rules.md): three engineering rules are required in every repo, not defaults: dead code checks on every app and service, APIs declared in a schema with server and client code generated from it, and CI that tests only affected targets with a schema change testing every side; only the repo's owner departs from one, in writing
