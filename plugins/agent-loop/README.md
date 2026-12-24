# agent-loop

Runs a long goal as a loop. The parent agent takes a goal, asks only for the gaps, breaks it into tracker tasks, and works them to merged PRs: an author subagent per task that is assigned the tracker task and keeps its status and progress current, a cold adversarial reviewer on every PR, every review comment fixed, handed to a follow-up or a once-per-goal sweep task, or recorded and closed, then merge, with main watched throughout. Progress lives in the team's tracker (Orca, Linear, Jira, Asana or similar), so a fresh agent can pick up from any point.

The procedure is in the skills. The rules a model can get wrong are also enforced by scripts in `harness/`, which the plugin's hooks run before every shell command, file read and write, and merge.

## Files

```
agent-loop/
  plugin.json                        Agent Plugins manifest
  .claude-plugin/plugin.json         Claude Code manifest
  .cursor-plugin/plugin.json         Cursor manifest, to ship hooks
  skills/
    agent-loop/SKILL.md
    agent-loop/LOOP.md               how to run the loop
    agent-loop/GOAL.template.md      what a run needs and where each answer comes from
    agent-loop/DECISIONS.md          the decision: how the loop gets anything from the human
    agent-loop/trackers/             one guide per tracker, read only for the tool in use
      orca.md
      orca-wait-changes.sh           waits in the background for a change in Orca's change feed, then exits
      github-issues.md
      github-projects.md             board layer on github-issues.md
      linear.md
      jira.md
      asana.md
  harness/                           enforcement scripts every tool's hooks call
    lib.sh
    hard-stops.sh                    pre-tool hook: a short deny list, reviewer limits, merge gate
    branch-rules.sh                  checks the repo host's rules on main, prints a ruleset
    config-preflight.sh              lists the secrets and variables main's workflows need and the repo lacks
    merge-gate.sh                    every merge check the repo host can show
    review-verdict.sh                the latest loop-review verdict as JSON
    loop-status.sh                   the repo host's part of the STATUS block
    wait-checks.sh                   waits in the background for one PR's CI, then exits
    wait-answers.sh                  polls the check for answers in the background, exits on a change
    run-export.sh                    hands the run's id, event log and transcript to your export command
    loop-now.sh                      prints the current time the way the loop writes it
    tests/run.sh
  hooks/hooks.json                   hook wiring for Claude Code and Codex
  claude/hooks.json                  Claude Code only: the session-end export
  cursor/hooks.json                  hook wiring for Cursor
  claude/commands/loop-start.md      Claude Code start command
  cursor/commands/loop-start.md      Cursor start command
  templates/ci/loop-review.yml       repo-host check that parses the review verdict
```

## Decisions and tracker guides

A **decision** is the loop's one way to get something from you: a choice the goal leaves open, a yes for a risky step, setup only you can do, a check only you can run, a task at a limit. Each is one tracker item assigned to you, holding the question, its options and what each sets off, the loop's recommendation, the work it blocks and what carries on meanwhile. You answer in the item and close it; the loop notices within minutes, records the answer, changes the plan to match and unblocks the work. You don't need to tell the session you answered. `skills/agent-loop/DECISIONS.md` defines it for any tracker.

How a tracker holds the loop (goal, tasks, decisions, links, statuses, loop state, comments, assignment) differs a lot between tools. `LOOP.md` keeps the conventions generic, and the parent reads one guide from `skills/agent-loop/trackers/` once the settings name the tool, and passes it to each author for its own task writes, so a run on Orca never loads the Jira guide. Each guide marks what was checked against the tool's API and what wasn't.

From 0.15.36, the Orca guide keeps each task's loop state in Orca's task metadata and the task and round logs in Orca comments, and guards owner-dependent writes with `ifUpdatedAt`, so the loop no longer rewrites whole descriptions or reads a task back after each write. It needs an Orca with comments and task metadata (`ky1ejs/orca` at `ee9828e` or later). A run started on an earlier version carries on: before its first run on 0.15.36 reads any loop state, the parent moves every task's `loop-state:` line into metadata and marks the goal task once it is done, and older `## Log` and `## Rounds` sections stay where they are.

From 0.15.49, the loop's notes on Orca decision records are comments on the decision, and acknowledging its answer marks it read, so the decider sees on the decision what the loop did. It needs an Orca with acknowledgements (`ky1ejs/orca` at `31a9f4b` or later) for decision records; on an older one, a new goal uses decision tasks. A goal started earlier keeps reading the `## Decisions` lines in its project's description and adds new notes as comments, plus the `Recorded:` or `No longer needed:` line that closes each decision raised there.

## Requirements

The [`cold-review`](../cold-review/README.md) plugin, installed beside this one: its skill is the reviewer's brief, and it ships the Claude Code reviewer agent. The manifests declare no dependency on it, since whether each client reads one isn't checked, so install both; the loop stops before intake if the `cold-review` skill is missing.

The parent works in two stages (`LOOP.md`, "Planning and run stages"). Start a goal's first session on the orchestrator model: it plans the run, then stops with status restart and hands the rounds to a session on the run-parent tier, `strong` by default. Start every later session, by hand, from a wrapper or on a schedule, on the run-parent model. A replan later in the run goes to a fresh planning subagent on the orchestrator tier, so no later session needs the orchestrator model. The [provider mappings](../cold-review/README.md#model-tiers) supply the defaults. In the Models section of `.loop/settings.md`, set only the tiers the repo overrides, for example `- fast: <model>`, or `- run_parent: orchestrator` to keep one parent for both stages. The loop records the resolved models in each goal. Resuming a goal keeps its snapshot, and a goal started before the split, with no `run_parent` in its `GOAL.md`, keeps one parent on the orchestrator for both stages: start every session of such a goal on the orchestrator model, by hand, from the wrapper or on a schedule.

| Tier | Work |
| --- | --- |
| Orchestrator | The planning stage: intake, the decisions to settle up front, the task breakdown, and replans when the goal changes, a task has to become several or a hard decision comes up |
| Run parent (`run_parent`, default strong) | The run stage: assignment, waiting, merges, tracker writes and status |
| Strong | Large tasks, retries, escalations, fixes to main, advice, full reviews and delta checks |
| Fast | Small tasks |

The run parent may share a model family with authors and reviewers. A cold review stays independent because the reviewer starts in its own session with none of the author's context, not because it runs on another model.

Before launching a reviewer, check the installed pin against the strong tier. On Codex, refresh stale project and user copies of `cold-reviewer.toml`. A plugin update leaves those copies unchanged.

Recommended: the [`engineering`](../engineering/README.md) plugin. Intake reads its rules to plan tasks and the human prerequisites they need, each author reads the areas its task touches, and the cold reviewer checks each PR against them. Without it the loop runs and says so at intake.

`git`, `gh` signed in to the repo host, and `jq`. The scripts run on bash 3.2 or later, so macOS's own bash works. While a run is active and `jq` is missing, the hook blocks every step rather than let one through unchecked. Where `perl` or the `flock` command is installed (macOS has `perl`), the run id's lock (`<run folder>/.run-id.lock`) is the operating system's, so a script killed while holding it never leaves it held. With neither, a lock folder (`.run-id.lock.d`) is used. A script killed holding it leaves it behind, and until you remove that folder every harness call waits 2 seconds and keeps the earlier run's id, in this run and later runs in the same folder. The hard stops won't let the agent remove it.

## How the harness turns on

The hooks do nothing in a repo until a run is active there, so the plugin is safe to leave installed. At intake the parent writes the run's settings to `<run-dir>/GOAL.md`, then the run folder's path to `<git-common-dir>/loop/active`. From then on the hook enforces the hard stops in that repo and every worktree of it, and in any repo nested in its git folder's `loop/` folder, such as a cold reviewer's clone under the run's `work/` folder. The run can't change its own settings or remove the marker.

To end a run's enforcement, remove the marker yourself:

```
rm "$(git rev-parse --path-format=absolute --git-common-dir)/loop/active"
```

The marker stays after the run stops, done included, so the old run's rules keep holding in every session in the clone, and the next goal's start takes the old run up instead of starting intake. Remove it once a run is done; the done stop comment gives the command.

### Changing a running goal's settings

`GOAL.md` is locked once the run starts, and the harness reads only `GOAL.md`, never `.loop/settings.md`. So a change merged to `.loop/settings.md`, or a new harness default in a plugin update, reaches the next goal but not a running one. Each STATUS block's `run settings` section lists where the two differ, whether main's line is looser or stricter, which lines pin a default or hold one that has since changed, and every commit to `.loop/settings.md` since the run started, with its PR and whether that PR came from a loop branch. The loop raises a decision for them, recommending stricter lines and recommending you keep `GOAL.md`'s line against a looser one. Nothing guards `.loop/settings.md` itself, so check who changed a line before you copy a looser rule into `GOAL.md`. To apply a change to the running goal, edit its `GOAL.md` yourself (the path is on that section's `run folder` line). Leave out lines whose value is the default, so later defaults reach you.

The engineering plugin's review gate (`review-gate.yml`, `pr-events.yml`, `.github/scripts/review-gate.cjs`) is protected like `loop-review.yml` without a `- gate-workflow:` line.

Setting `AGENT_LOOP_RUN_DIR` to a run folder also turns the hooks on, for a session that starts with it. When such a session's hook starts outside the repo with no working folder, as Cursor can, the hooks also check each step from every workspace root or project folder that is inside a git repo, and refuse if any of those checks does. A hook that starts inside the repo that holds the run checks only that repo. A hook that starts in another repo can't tell which repo the step runs in, so it checks both.

Codex runs a plugin's hooks only after you trust them, and Cursor may not load them at all (see "Not yet verified"). So intake checks: right after writing the marker, the parent runs `git push --dry-run origin HEAD:<main>`. The hook must refuse it. If the command runs, the hooks aren't active, and the parent tells you and follows the hard stops itself until you fix it.

## Starting a run

**Claude Code.** Run the parent under `/goal`, so it keeps taking turns until the condition holds:

```
claude -p --max-turns 200 "/goal Follow the agent-loop skill's LOOP.md in <repo>. The goal: <a sentence, a doc or a tracker item>. Done when the latest STATUS block, pasted from command output, shows every task for this goal merged or cancelled by a decision (follow-ups included; a replan item needs only to be closed), no task or decision open, nothing in flight, every Done when check on the goal item passing, and main's CI green. Also stop when the run has stopped with status waiting and its stop comment says it no longer checks for answers, or has posted its own Stopped: restart stop comment in this session (one pasted under the STARTUP CHECK heading is an earlier session's). Also stop when the run, under its STARTUP CHECK heading and from command output, has pasted a newest round-log entry that is a Stopped: done comment, or one that is a Stopped: waiting comment and then a check for answers that shows nothing new: no decision closed, answered or cancelled, and not yet marked read (an open decision, one marked loop-read or the tracker's own read mark, and one that stop comment's Held for a replan item: line lists, while the check shows it still closed and unread, are nothing new). Nothing outside that heading counts, and a stop comment pasted under it is an earlier run's, not this run's stop."
```

Once the parent's context passes the parent context limit in `GOAL.md` (250k tokens by default, where the harness reports the size), it finishes the round and stops with status restart, ending the session with that stop comment, so a fresh session carries on at a fraction of the cost per turn. A schedule picks it up (below), or a start by hand. The planning stage ends the same way, with a restart stop that hands the run to the run parent. To start the next session at once, run the command in a loop that goes round while the session's last line starts `Stopped: restart`, up to a cap of your choosing, starting on the orchestrator model and going on with the run-parent model **(unverified)**:

```
model=<orchestrator model>
for i in 1 2 3 4 5 6 7 8 9 10; do claude -p --model "$model" --max-turns 200 "/goal ..." | tail -n 1 | grep -q '^Stopped: restart' || break; model=<run-parent model>; done
```

For a goal that has already handed over, start the loop with the run-parent model from the first session. For a goal whose `GOAL.md` has no `run_parent`, keep the orchestrator model for every session: leave out the `model=<run-parent model>` step.

In an interactive session, `/agent-loop:loop-start <goal>` starts or resumes the run for one sitting.

**Codex.** Install the plugin manually in the Codex desktop app, then review and trust its hooks: Codex supports plugin hooks only from a manual desktop install, and skips them until you trust them. Then its `/goal` works the same way: give it the condition above.

**Cursor.** `/loop-start` followed by the goal starts or resumes the run, as in Claude Code. A `stop` hook that keeps it going is planned (rule 4).

### Checking for answers

While a decision is open, the parent checks for the goal's answered decisions every 5 minutes (one cheap read, or the few reads a tracker guide names, made in one turn), and while the run waits only on you, every 10 minutes for 1 hour, before it stops with status waiting (`LOOP.md`, "Checking for answers"; both are settings in `GOAL.md`). A cadence intake stored as a default follows the plugin's current default, so goals in a repo set up before a default changed pick up the new one: one marked `[default]` or `[settings: default]`, or taken from `.loop/settings.md` with no source when it equals an old default. A number you gave stays, except that a waiting-check interval of an hour or more stops the run as soon as it waits only on you, since a longer gap would reread the parent's whole context. It needs a way to wait between checks:

- **Claude Code:** start subagents in the background, so the parent is free while they work. Between checks, run a background command that sleeps for the interval and then exits, such as `sleep 300`: Claude Code tells the parent when a background command ends, which wakes it for the check. Where nothing else is running, a foreground `sleep` works too. The shell tool's timeout is 2 minutes by default and 10 minutes at most, so pass the interval as the command's timeout, and split a longer wait into sleeps of at most 10 minutes: a 20-minute wait is two commands. Whether a `claude -p` session keeps running while only a background command is waiting is **unverified**: in print mode, prefer the foreground `sleep`.
- **Any agent, where the tracker guide names a command-line read for the check** (GitHub Issues does): run `harness/wait-answers.sh --seen '<what the last check printed>' -- <the read>` in the background instead of a sleep. It makes the read every minute and exits only when the result holds an entry the last one lacks, or after 30 minutes with nothing new, so a read that finds nothing costs the parent no turn. After a round reopens a decision, the parent restarts it with `--seen` from a read made after the round's writes, so the decision's next close wakes it. If it exits 2 (the read failed three times in a row, such as an expired sign-in), the parent doesn't start it again in that session and waits with a sleep instead. Where the harness can't wake the parent on a background command's end, use a sleep as below.
- **Any agent, on an Orca with a change feed:** run the Orca guide's `trackers/orca-wait-changes.sh` in the background instead, with `ORCA_TOKEN` set in the agent's environment (`trackers/orca.md`, "Waiting for a change"). It reads Orca's change feed every 30 seconds and exits when a watched decision changes, or after 30 minutes, so the backoff isn't needed while it runs.
- **Codex and Cursor:** a foreground `sleep` between checks, split to fit the shell tool's timeout **(unverified in either)**.
- **Any harness without a way to wait:** the parent checks before each round and whenever it gets control back, says so in its round comments, and stops with status waiting as soon as nothing but your answers is left.

Every wait and every check is a turn. With the defaults, a 1-hour wait takes about 12 turns, and each hour with a decision open while subagents work takes about 24 more in the first hour after a decision is raised or answered. After that, while the checks keep finding nothing, the check backs off to every 30 minutes and then every 50, about 4 turns an hour and then about 2 (`LOOP.md`, "Checking for answers"); set the decision check to `every 5 minutes, no backoff` in `GOAL.md` to keep it fixed. Raise `--max-turns` (and the start condition's turn count) for long runs or shorten the cadences in `GOAL.md`. Claude Code doesn't tell the parent how many turns are left, so it can't cut a wait short to save them: size the limit to cover the wait plus the work, or a run that hits the limit mid-wait ends without its stop comment. Where a harness does report the turns left, the parent checks only at rounds once fewer than 30 remain.

After the run stops with status waiting, an answer is read only when the loop starts again. The wait is short on purpose: late in a run the parent rereads a large context on every check, and a fresh start reads the same answers for a small part of that cost. So schedule the start command (below) rather than lengthening the wait. Every start first reads the round log's newest entry that starts `Round` or `Stopped:` (on Orca, the round comments on the goal's project, or an older run's `## Rounds` until it has one), so a comment you add on the goal item doesn't hide it. When that is a `Stopped: waiting` one, the start makes the cheap check for answers and, if nothing new has been answered, stops without writing anything or notifying anyone (`LOOP.md`, "Starting a run"). An open decision the run was waiting on isn't new, so this works on trackers whose check shows open decisions as well as on those that list only answers. Nor is an answered decision held for an open replan item that waits only on your other answers: the loop can't act on it until the replan item closes, so the stop comment lists it on a `Held for a replan item:` line and the start counts it as nothing new while it stays closed and unread. Where an open task also blocks that replan item, the stop comment leaves its decisions off the line, so every start takes a round and sees the task move on, such as when you merge its PR by hand. With something new, the run takes the goal up and posts its round comment first.

To have answers read without you starting it, run the start command on a schedule (cron, a CI schedule, or your agent's scheduled tasks) about hourly: a goal left waiting gains no comments while nobody answers, however long the schedule runs, and an answer you give is read within one gap of the schedule. The prompt is the same every time, so any scheduler that can run the start command works. Schedule it on the run-parent model: a firing that finds the planning unfinished hands it to a planning subagent on the orchestrator tier. A goal whose `GOAL.md` has no `run_parent` is the exception: schedule it on the orchestrator model. Two rules keep the schedule safe:

- **Never let a firing start while an earlier one is still running.** A start that finds a round comment newest carries that run's work on, as a restart, so a firing beside a running parent would be a second parent assigning the same tasks. Run the command under a lock that skips a firing while the last one holds it: `flock -n <lock file> <command>` on Linux, `lockf -t 0 <lock file> <command>` on macOS, or a concurrency group that queues rather than cancels in a CI schedule. Use an agent's scheduled tasks only where they never run two of the same task at once. Put any wrapper that restarts the parent inside the lock. The lock can't see a parent started outside it, so turn the schedule on only while no run is going (once the run has stopped waiting), and send every start while it is on, by hand, from a webhook listener or any other way, through the scheduled job and its lock.
- **End the schedule once the run stops for any reason but waiting or restart.** Its stop comment reminds you. A firing after a `Stopped: done` entry writes nothing: it says in the session that the run has stopped and the schedule can be ended, and ends, since a done run has nothing left to act on. A firing after a `failing`, `blocked` or `over budget` stop takes the run up as usual, round comment and stop comment included, with a notification each time. Those stops end on things only a round reads, such as a limit lifted, main fixed, a PR merged or marked ready by hand, or a raised turn limit, so the start can't tell from the check for answers whether anything changed.

**Update a scheduled prompt when this section's start command changes.** A schedule keeps the prompt you gave it, so a plugin update reaches the scheduled session's `LOOP.md` but not the stop clause the session is judged by. A prompt copied before the clause named the `Held for a replan item:` line counts a decision held for a replan item as new: the run's own startup check stops, but the start condition can keep the session going, and a session that goes on takes a round, skips that decision and stops waiting again, posting a round comment and a new stop comment at every firing until the other decision is answered. Copy the command above into the schedule again after updating the plugin.

A parent that ended without a stop comment (a crash, or the turn limit mid-wait) leaves a round comment newest, so the next firing carries it on as a restart would. If it hit the turn limit, raise `--max-turns` first, or each firing ends the same way.

A start by hand on a `Stopped: waiting` run works the same way: with nothing new, it says so in the session and writes nothing. So does a start by hand on a `Stopped: done` run, without a check. If you changed something else for the run, such as merging a PR, adding a task or changing a **Done when** check, add `Take a round even with no new answer.` after the goal, and it takes one round whatever the round log shows.

Where your tracker can send a webhook when a decision closes, a small listener that wakes the parent, or starts the loop, is quicker than polling. Keep the slow check as well, since a missed webhook would leave an answer unread.

## Run data

Each run keeps its own record, so runs can be compared later: cost, time, refusals, review rounds. The harness writes two files in the run folder, which lives in the git common dir and is never committed:

- `run-id`: the run's id, such as `pr-bar-20261218T151036Z-8c1ce3` (the run folder's name, a UTC time and a random suffix). It is made the first time a harness script runs in the run, usually the intake's dry-run push, so the time is close to the run's start but not exactly it. It stays the same across restarts. A goal that reuses an earlier run's folder writes a new `loop/active` marker at intake, so a `run-id` older than the marker is moved aside with that run's event log (`run-id.<old id>`, `events.<old id>.jsonl`) and a new id is made. The lock that guards the move is `.run-id.lock`, so a `run-id.*` glob names only earlier runs' ids. Earlier harness versions kept it at `run-id.lock`; the next harness call removes one left there empty.
- `events.jsonl`: one JSON line per event, each with `ts`, `run_id`, `harness`, `script` and `event`. Events: `refused` (a hard stop, with its reason), `merge_gate` (PR, head, passed or refused, with the reasons), `ci_wait` (PR, result, minutes), `answer_wait` (result and minutes, from `wait-answers.sh`), `orca_wait` (workspace, result and minutes, from the Orca guide's `orca-wait-changes.sh`), `status` (done or not done) and `export`.

Agents can read these, and an earlier run's moved-aside copies, but not write them: the hard stops refuse it, the lock included.

The transcripts hold most of a run's story (tokens, turns, subagents), and they live where the agent keeps them, not in the repo. So the plugin doesn't decide where run data goes. You do, with one command in `AGENT_LOOP_RUN_EXPORT`. `harness/run-export.sh` runs it with `sh -c`:

- at every stop the parent makes (LOOP.md: When to stop), with `--reason <stop reason>`
- in Claude Code, also when a session ends, through the `SessionEnd` hook in `claude/hooks.json`. Claude Code gives a plugin's session-end hook about 1.5 seconds, so the hook starts the export in the background and returns; its output goes to `<run-dir>/work/export.log`

The command gets these variables:

| Variable | Holds |
|---|---|
| `AGENT_LOOP_RUN_ID` | the run's id |
| `AGENT_LOOP_RUN_DIR` | the run folder: `GOAL.md`, `run-id`, `events.jsonl`, `work/` |
| `AGENT_LOOP_REPO_DIR` | the top folder of the repo the run works in |
| `AGENT_LOOP_REPO_URL` | the `origin` remote's URL, with any user name or token removed |
| `AGENT_LOOP_REASON` | the stop reason, or `session-end` |
| `AGENT_LOOP_SESSION_ID` | the agent's session id, where the hook names one |
| `AGENT_LOOP_TRANSCRIPT` | the session transcript's path, where the hook names one |
| `AGENT_LOOP_HARNESS` | the harness version |

The same run is exported more than once (each stop, each session end), so the command should overwrite what it sent before for that run and session. It gets `AGENT_LOOP_RUN_EXPORT_TIMEOUT` seconds (default 90, under a shell tool's usual 2-minute limit), then its whole process group is stopped (TERM, then KILL 5 seconds later) and it counts as failed. If you raise the limit, the parent's shell tool has to allow longer too. The session-end export runs out of the session's process group where `setsid` exists, and ignores the signals a closing session sends.

The `loop/active` marker stays after a done stop until you remove it, so the session-end hook would otherwise export your later, unrelated sessions in that clone. Once a done stop's export has run and one session has ended after it, the hook exports nothing more from that run. With no command set, `run-export.sh` records that in the event log, prints one line saying so, and exports nothing. A failed command never stops the loop: the parent names the failure in its stop comment.

A transcript holds whatever the agent read, secrets included. Send it only somewhere private, encrypt it before it leaves the machine, and give the command a token that can write but not read. Set `AGENT_LOOP_RUN_EXPORT` in the environment the agent runs in, not in the repo. The hard stops refuse a command that sets it (`AGENT_LOOP_RUN_EXPORT=… run-export.sh`, `export`, `env` (behind `timeout`, `nice` or another wrapper too), `printf -v`, `read`, a nameref, or inside `eval` or a shell's `-c` string), since `run-export.sh` would run that command out of their sight. A name built from a variable (`printf -v "$n"`) is out of their reach.

Codex and Cursor have no session-end hook wired here, so only the parent's export at each stop runs there (Not yet verified).

## Making the repo host enforce it too

Hooks only bind the agents that load them. The repo host binds everyone, so it is the loop's real guard. Set these on the main branch's ruleset:

- block force-pushes and deletion
- require a pull request, with conversations resolved, but don't require the branch to be up to date: the loop merges on green and watches main, and fixes a broken main with a new task rather than rebasing every ready PR. Set `require-up-to-date: yes` in `GOAL.md` only if you want that rule; at scale, use a merge queue instead
- require status checks to pass, including `loop-review` from `templates/ci/loop-review.yml`
- no bypass actors, so the agent is bound even when it runs with your token. Your own PRs, Dependabot's and other automations' don't need a bypass once `LOOP_BRANCH_PREFIX` is set (below), because `loop-review` passes them at once
- for a repo where merging deploys, a protected environment with required reviewers

The loop may write CI workflows, so set things up in this order before a goal that changes CI:

1. Add `templates/ci/loop-review.yml` and any other workflow that approves, gates or reports on the loop's PRs to main yourself. List each extra one in `GOAL.md` as `- gate-workflow: .github/workflows/<file>`. The hook refuses every write to these, and to `loop-review.yml` always.
2. Make `loop-review` a required check in the ruleset above.
3. Set the repo variable `LOOP_BRANCH_PREFIX` (Settings, Secrets and variables, Actions, Variables) to the loop's branch prefix exactly as `GOAL.md` has it, `loop/` by default. If `GOAL.md` names a `media-branch` other than `loop-media`, set `LOOP_MEDIA_BRANCH` to it too.
4. Give the token the loop pushes with permission to write workflows: the `workflow` scope on a classic token, "Workflows: Read and write" on a fine-grained token, or the `workflows` permission on a GitHub App. Without it, the host refuses any push that changes a workflow.

A required check binds every pull request to main, not only the loop's. With `LOOP_BRANCH_PREFIX` set, `loop-review.yml` gates only the loop's PRs: those whose head branch starts with that prefix or is the PR media branch (`loop-media`, or `LOOP_MEDIA_BRANCH`). Every other PR, yours, Dependabot's, a release bot's or another session's, gets a passing `loop-review` status at once. The status sits on the head commit, which both PRs share, so when a loop PR is open on the same head commit, the other PR's run sets no status and leaves the loop PR's: both show the loop PR's verdict, and nothing the other PR's reviews say can put a cleared loop PR back to failing. Only the second read below can: when a loop PR shows up on a commit just passed for another PR, it fails the commit until that loop PR's `loop-review-verdict` runs again. When the loop PR leaves the commit, by closing or by a push, its run's `loop-review-handback` job hands the commit back: once no open PR on it is the loop's, it sets the passing status the other PR would have had, so a failing verdict doesn't hold the other PR after the loop PR has gone. It reads the loop PR live first and hands nothing back while that PR is open on the commit again (reopened, or pushed back to it), so it doesn't pass the loop PR's own head; after the pass it reads the loop PR and the commit's PRs again, and if the loop PR came back, or another loop PR showed up on the commit, while the job ran, the job sets `failure` on the commit and fails, and a re-run of `loop-review-verdict` on that loop PR sets its verdict again. The hand-back job sits outside the per-PR concurrency group that cancels older `loop-review-verdict` runs, so neither a second push nor the review replies that follow a push cancel it. A PR that passes at once does the same second read in its own `loop-review-verdict` job. If the `failure` write after either second read fails too, the job says the pass may still stand on the commit and names what to re-run. Each failure a second read sets says in its description to re-run a loop-review job, and when the merge gate finds one set after a review that clears the loop PR, it tells you to re-run `loop-review-verdict` on that PR (or push to it), not to copy the template in again. A closed PR's run never sets a status of its own. If the hand-back can't read the loop PR or the PRs on the commit, or set the status, its job fails and names the commit: re-run it, or re-run the `loop-review-verdict` job on the other PR (or push to it), and the other PR passes. The merge gate counts neither job as CI. The check stays required, so the host still refuses a loop PR the cold review hasn't cleared. With the variable unset or empty, every PR is gated: your own PRs then wait on a cold review too. That is the default because a wrong prefix would let the loop's PRs through unreviewed. Two other guards carry the loop's side of the scoping: the hook lets the loop push, or write files through the API, only to branches with its prefix and to the media branch, and the merge gate reads the review verdict itself, whatever the status says (the decision record on scoping `loop-review` in `docs/decisions/`). Anyone who can push a branch without the prefix skips the check, which is the point for people and bots, and the reason the variable must match `GOAL.md`.

Give the token the loop runs with read access to Actions too: "Actions: Read" on a fine-grained token, or `actions: read` on a GitHub App (a classic token with `repo` has it). The merge gate and `loop-status.sh` read main's workflow runs to tell main's own CI from runs that other events attach to main's latest commit, such as a review gate on `workflow_run`. Without it every run counts, and a cancelled review gate run on main holds every merge.

Intake, and every PR that adds or changes a workflow that runs on main, also run `harness/config-preflight.sh --repo <owner/repo>`: it lists every secret and variable those workflows reference, with each job's environment, and prints the names the repository, its organization or that environment lacks, grouped by where each must be set, so you set them all at once instead of one failed run at a time. It reads names only, never values, and changes nothing. Listing names needs "Secrets: Read", "Variables: Read" and "Environments: Read" on a fine-grained token, or the same read permissions on a GitHub App; without them it exits 2 and intake asks you for them.

Give the loop a token that can't write secrets or change the repo's administration settings: on a fine-grained token, "Secrets" at most Read (config-preflight needs Read) and "Administration" no access or Read; on a GitHub App, the same permissions. No repo rule guards a secret write or a settings change, and the hard stops read a `gh` command the shell builds only best-effort (rule 1), so the token is the guard there. A classic token's `repo` scope can set secrets, and a classic token of a repo admin or owner can change settings and rulesets: with either, the hard stops are the only check on those writes, and some ways around them are known.

The required `loop-review` check is only as strong as the workflows a loop PR can add, since any workflow in the repo posts statuses as GitHub Actions. The hook and the merge gate refuse a workflow change that mentions statuses or check runs, grants a write permission, names `loop-review`, or adds a workflow with no top-level `permissions:`. A workflow already on main with no `permissions:` keeps the repo's default token when the loop edits it, so set the default workflow permissions to read-only in the repo's Actions settings. The checks read text, so a determined workaround can get past them. Where that matters, have a GitHub App post `loop-review` and pin the required check to that App in the ruleset.

On GitHub, intake checks these with `harness/branch-rules.sh --repo <owner/repo> --branch main --check <job>...` and raises a decision for any gap. It never changes them. To apply the ruleset yourself, print it with your CI job names and post it:

```
plugins/agent-loop/harness/branch-rules.sh --print-ruleset --check <job> --check loop-review > ruleset.json
gh api -X POST repos/<owner>/<repo>/rulesets --input ruleset.json
```

Add `--require-up-to-date yes` to the `branch-rules.sh` commands if `GOAL.md` turns the up-to-date rule on.

Pick required jobs that report on every PR. A job in a workflow that runs on pull requests only for some paths (`paths:` or `paths-ignore:` under `pull_request`) never reports on a PR outside them, so as a required check it holds that PR forever. `branch-rules.sh` prints a `warning:` line for each such workflow on main, naming the checks it seems to define. Require a job that always runs instead, such as one that skips its work when nothing it covers changed.

When you upgrade to 0.15.16 or later, run `branch-rules.sh --check ...` again. If main's rules still require an up-to-date branch, either turn that rule off or set `require-up-to-date: yes`. Until you do, from 0.15.18 the merge gate refuses a branch behind main that the host reports as behind, because the host would refuse the merge too.

When you upgrade to 0.15.62 or later, copy `templates/ci/loop-review.yml` into the repo again. After it passes a commit for a PR outside the loop's branches, it now lists that commit's open PRs again and fails the commit if a loop PR has appeared there. Until you copy it, a loop PR that opens on such a commit while the job runs can sit under that pass.

When you upgrade to 0.15.55 or later, copy `templates/ci/loop-review.yml` into the repo again. It now also runs when a PR closes, and a new `loop-review-handback` job passes the people's and bots' PRs that a loop PR held on a commit once it closes or moves to a new commit. Until you copy it, such a PR waits on the loop PR's last status until its job is re-run.

When you upgrade to 0.15.47 or later, copy `templates/ci/loop-review.yml` into the repo again and set `LOOP_BRANCH_PREFIX` if other people or bots open PRs to main. Until you do, every PR stays gated, as before.

When you upgrade to 0.15.34 or later, copy `templates/ci/loop-review.yml` into the repo again. Its check now ignores line numbers that a rebase moved, as the merge gate does. Until you copy it, the old check fails such a PR while the review clears it, so once the status is newer than the review, the merge gate refuses it with a message that names the old workflow, and the loop raises a decision for you.

When you upgrade from 0.1.0, copy `templates/ci/loop-review.yml` into the repo again. Its job is now named `loop-review-verdict`, and the merge gate leaves that job out of its CI count; the old `verdict` job counts as CI, so on its own it would meet `require-ci: yes`.

## What's built

| # | Rule | Built here |
|---|---|---|
| 1 | Hard stops on risky commands | The repo host's rules on main, checked at intake by `branch-rules.sh` (`templates/rulesets/github-main.json` is the ruleset to apply). On top, `hard-stops.sh`: pushes to main or off the loop prefix, force-pushes without a lease, empty commits on loop branches, Actions writes other than re-running failed jobs, host settings and rules, credential files, CI and hook settings, the run's own settings, `- deny:` patterns from `GOAL.md` |
| 2 | Merge gate | `merge-gate.sh`, run by the hook on `gh pr merge` (with `-R` respected), `gh api …/pulls/N/merge` and MCP merge tools. GraphQL merge mutations and auto-merge (`gh pr merge --auto`, the REST auto-merge endpoint and MCP auto-merge tools) are refused outright. The gate reads the PR through GraphQL, so where GraphQL is refused it refuses every merge. Follow-up tasks, acceptance checks and the PR's head branch matching the one recorded on the task stay with the agent |
| 3 | Parsed review verdict | `review-verdict.sh`, and the CI template for the repo host |
| 9 | Ask before a merge that deploys | in `merge-gate.sh` |
| 10 | Reviewer is read-only | Claude Code agent without edit tools, plus the hook on any agent whose type names the cold reviewer |
| 12 | Only remove the loop's own worktrees | in `hard-stops.sh` |
| 4 to 8, 11 | Done check, limits, model tier, author's own branch | Planned: a stop hook on `loop-status.sh` and a subagent gate. Until then the skills carry them. The hook already keeps pushes on the loop prefix, but not on the author's own branch |

The hook reads each command as text, not as the shell would. It cuts the command at `;`, `&`, `|`, parentheses and backticks, drops quotes and redirections, and checks each piece. It refuses when it can't tell: a push whose branch is built from a variable or a glob, a push of `HEAD` after a `cd` or with `git -C`, a review posted from stdin with no heredoc to read. Some plain commands are refused too, such as a commit whose message names `git push origin main`; reword the message or split the command. The body of a heredoc that `cat` writes to a file is data, not commands, so a review that names `gh pr merge` in backticks is not refused. A command that takes more than 40 seconds to check is refused, and asks to be split (`AL_HOOK_TIME_LIMIT` can lower that limit, never raise it). When the hook checks a step again from other workspace folders, those checks share the same limit. The hook catches an agent's ordinary commands, not a determined bypass such as a script that pushes for it. That is the repo host's job, which is why intake checks its rules.

## Testing

```
plugins/agent-loop/harness/tests/run.sh
```

It builds a throwaway repo with an active run and a fake `gh`, and checks each rule both ways.

## Rules the harness should enforce

Each rule below must hold even if the model gets it wrong, so it belongs in a hook, a script or the repo host. Each is also stated in the skills as a plain instruction, because some tools can't enforce it and some setups won't have the hooks installed. Where enforcement can live in general is in the [repo README](../../README.md#harness-rules).

### Summary

| # | Rule | Fallback in the skills | Claude Code | Codex | Cursor | Repo host |
|---|---|---|---|---|---|---|
| 1 | Hard stops on risky commands | LOOP.md: Hard stops, When to ask | Hook | Hook + rules file | Hook | Partial |
| 2 | Merge gate | LOOP.md: step 9, Watching main | Hook | Hook | Hook | Strongest |
| 3 | Parsed review verdict | LOOP.md step 7; cold-review's REVIEW.md: Summary | Script | Script | Script | Required check |
| 4 | Done check, keep going | LOOP.md: Starting a run, When to stop | Stop hook or `/goal` | Stop hook or `/goal` | Stop hook | No |
| 5 | Turn or budget limit | LOOP.md: Starting a run; GOAL.template.md: Run | Flag + stop hook | Token budget + stop hook | Stop hook | No |
| 6 | Failure and review-cycle limits | LOOP.md: steps 6, 8, When to stop; GOAL.template.md: Limits | Hook (planned) | Skills only | Hook (planned) | No |
| 7 | Parallel task limit | LOOP.md step 5; GOAL.template.md: Limits | Hook (planned) | Setting (coarse) | Hook (planned) | No |
| 8 | Model tier and escalation | LOOP.md step 6; GOAL.template.md: Models | Pinned reviewer; hook planned | Pinned reviewer, copied by hand | Pinned reviewer; hook planned | No |
| 9 | Ask before a merge that deploys | LOOP.md: When to ask; GOAL.template.md: Repo | Merge gate | Merge gate | Merge gate | Environment approval |
| 10 | Reviewer is read-only | cold-review's REVIEW.md: Rules | Agent tools + hook | Instructions only | Instructions only | Comment-only identity |
| 11 | Author stays on its own branch, starts no subagents | LOOP.md step 6 | Hook + tool list | Hook; depth unverified | Hook; one nesting level | Partial |
| 12 | Only remove the loop's own worktrees | LOOP.md: Worktrees | Hook | Hook | Hook | No |
| 13 | Hooks cover subagents too | LOOP.md: Hard stops | Yes | Unverified | Unverified | n/a |

### 1. Hard stops on risky commands

**Rule.** The repo host's rules on main are the guard: a required pull request with threads resolved, required checks (on an up-to-date branch only where `GOAL.md` says `require-up-to-date: yes`), no force-pushes or deletion, no bypass. On top, deny and tell the agent to ask the human before: pushing to main or a branch without the loop's prefix, or force-pushing without `--force-with-lease`; making an empty commit on a loop branch (`git commit --allow-empty`), or pushing one there, since a failed check is re-run instead; writing to GitHub Actions other than re-running a run's failed jobs (dispatching, enabling or disabling a workflow, cancelling, deleting or fully re-running a run); merging any way but `gh pr merge <number>`; writing to main through `gh api`, or writing a file through it without naming the branch, to a branch without the loop's prefix (the media branch aside), from `--input`, with a `$` or backtick in its words (an unquoted `-f branch=loop/$X` can split into `--input <file>`), or other than as its own command starting with `gh` (under `eval`, `bash -c`, `sh -c` or `xargs`, which can read its words again or add to them; in a command where `gh api` also sits inside a word or a heredoc, any file write is refused, since the words gh gets there can't be read: a quoted word such as `bash -c '...'`, a `$( )` or backticks, or a heredoc fed to a shell, and so also, over-refused, a `--format` string or another command's message that names `gh api` (the write's own words, and those of another command run straight as `gh`, don't count unless they expand); and in a command that defines a `gh` function or alias, which can add words to it, and so also, over-refused, one where another command's quoted word, such as a commit message, names `gh()` or `alias gh=` (what a command run straight as `gh` sends doesn't count); and in a command that may run a `gh` other than the one on `PATH`, which can do the same: `gh` run by a path (`./gh`, `/tmp/x/gh`), `hash -p`, `enable -f`, `hash` or `enable` with a word the shell builds, or a change to `PATH` or `BASH_CMDS` (`PATH=/tmp/x gh ...`, `export PATH=...`), and so also, over-refused, one that only names `PATH`, such as a commit message (reading `$PATH` doesn't count); and in a command that runs `.` or `source`, whose file can define a `gh` function or alias, or runs `eval` or `trap` on text the shell builds (`eval "$(cat x.sh)"`, `trap "$X" DEBUG`, also after `command -p`, `time -p` or `builtin --`, or a prompt string the shell expands, `${X@P}` or `PS4` with `set -x`, which runs the `${ ...; }` in it; a `trap` string's first word counts as a command, so `trap 'source x' DEBUG` is a `source`; a `trap` whose only signals are `EXIT` or `0`, written out, runs after the write, so `trap 'rm -f "$f"' EXIT` passes, unless its string has an expansion outside double quotes or a `${ ...; }`), or whose command word the shell builds (`E=eval; $E "$X"`, `$(echo eval)`, `$S ./x.sh`, `h=hash; $h -p ...`, a brace expansion such as `{eval,}`, or a pattern such as `ev?l`, which a file named `eval` makes `eval`, and so also, over-refused, `$EDITOR notes.md`; a lone `[` or `[[` is a test, not a pattern, and a path to a file whose name can't be `gh`, such as `"$D/x.sh"` or `./scripts/*.sh`, runs that file, never a builtin, so it passes unless an expansion in it splits at spaces, as an unquoted `$D/x.sh` can), also inside a bash 5.3 `${ ...; }` or `${| ...; }`, which runs in this shell (`X=${ $E "$Y"; }`)); each `gh` command is also read with quotes kept and checked again, so a quoted assignment before `gh` (`X='a gh pr' gh api ...`, also with `command`, `env`, `exec` or `time` between them, or beside a plain call of the same subcommand), a `gh` word before the `gh` that runs (`exec -a gh gh ...`, `env -u gh gh ...`; each `gh` word in a command is read as the one that runs) or a `gh` the shell decodes (`$'gh'`) doesn't hide the call from these checks; running a `gh` command whose command group or subcommand the shell builds (`gh {api,}`, `gh pr {merge,}`, `gh $(echo api)`, `gh $X`, a pattern such as `ap?`, or backticks), anywhere in the command, even inside `bash -c '...'`, since it can be any `gh` command; a command word the shell builds that may be `gh` is read as `gh` with every check above (`G=gh; $G pr merge 3 --auto`, `$(echo gh) secret set ...`, `${G:-gh}`, `"$D/gh"`, `{gh,}`, `g?`, `"$@"`, also as the command a wrapper such as `env`, `nohup`, `timeout 5`, `xargs`, `exec -a x` or `sudo` runs, which is the first word past the wrapper's own options, their values and NAME=value words, so the words after it are that command's arguments and a redirect's target is never a command word (`timeout 600 npm test >"$LOG" 2>&1`, `timeout 60 ./run.sh "$A" "$B"` and `sudo cp "$a" "$b"` pass), first in a `bash -c` string (`bash -c '$0 ...' gh`), inside a `$( )`, an `eval` string, a `trap` string or a heredoc to any command but a plain `cat` that doesn't pipe and writes no file in a command that also runs a file by a path (`$S <<'EOF'`, `tee x.sh <<'EOF'`, `awk '{system($0)}' <<'EOF'`, `cat > x.sh <<'EOF'` then `./x.sh`), or to a `cat` in a `$( )` that is the string after a shell's `-c` or an argument of `eval` (`bash -c "$(cat <<'X'`), and with the value of a variable the command sets to a `gh` command, as in `G='gh pr'; $G merge 3`), judged by the end of the word the shell can't change, so `"$EDITOR" notes.md`, `cp "$a" "$b"` and `"$H/review-verdict.sh" 3` pass, while a second word the shell builds after it (`$G $A ...`, and so, over-refused, `"$P" "$f"`) is refused, since it can be any `gh` command, and so is such a word that splits into more words (unquoted, `"$@"`, `"${a[@]}"`, a brace expansion or a pattern) unless the command sets its value as plain text (`G=gh`), since it may hold `gh`'s command group and subcommand too (`G=$(echo gh secret); $G set ...`), and so, over-refused, `$EDITOR notes.md` (quote it); a built word that may be `gh` anywhere else in a command is read as `gh` for the command group its next words name, as a literal `gh` word is (`find . -exec $G secret set {} +`, `sudo cp $G secret set ...`), and is otherwise an argument, so `shellcheck $FILES`, `make $T` and `docker run $IMG` pass. This reading of a `gh` command word the shell builds is best-effort: the hook refuses the forms above, but other ways bash can build one get past it, such as an argument a command runs as a command line (`parallel $G set ::: FOO`, `ssh host "$G ..."`), a value bash changes after the command sets it (through `IFS`, a nameref or `eval`), a heredoc written to a file by a group's redirect, or an `xargs -I` placeholder in `gh`'s words, so secrets and repo administration settings rest on the token's permissions ("Making the repo host enforce it too", and the decision record on built `gh` words in `docs/decisions/`); `gh` after `xargs` with less than a command group and subcommand is refused, since `xargs` may add them; setting or importing a `gh` alias (`gh alias set`, `gh alias import`), since an alias, `--shell` ones especially, runs a command the hook never reads as that command; changing the repo's settings, rules, protection, secrets, keys or collaborators; reading or writing credential files (`.env*`, keys, `~/.ssh`, cloud and registry credentials); writing a gate workflow (`loop-review.yml`, the engineering plugin's review gate `review-gate.yml`, `pr-events.yml` and `.github/scripts/review-gate.cjs`, and each `- gate-workflow:` in `GOAL.md`) or another CI system's config (`.gitlab-ci.yml`, `.circleci/`, `.buildkite/`); writing a workflow that runs on `pull_request_target` or `workflow_run`, grants a write permission or sets none, names the `loop-review` check, touches commit statuses or check runs, reads a secret other than `GITHUB_TOKEN`, or reviews, approves or merges a PR; writing hook and harness settings, `GOAL.md` or the run marker; anything under **Ask first** in `GOAL.md` that a command pattern can express, such as deploys and real-database migrations; changing `.loop/settings.md` outside intake (the hook can't tell intake from later, so this one is LOOP.md's rule only). MCP tools are covered only for merges (through the gate), auto-merge, and the cold reviewer's limits; an MCP server's file and branch tools rest on the host's rules.

Any other workflow is the loop's to write. Weakening an existing check needs the human, and that rule rests on LOOP.md and the cold review.

**Script.** `harness/branch-rules.sh` at intake for the host's rules. `harness/hard-stops.sh` for the deny list, reading the deny patterns and gate workflows from `<run-dir>/GOAL.md`. It matches text and refuses when unsure, so it stays short; the host's rules catch what it misses. For the run's own state (`GOAL.md`, the marker, `run-id` and its lock, `events.jsonl` and an earlier run's copies) it also reads each command the way the shell splits it, so a quoted path with a space, a relative path after `cd` or `pushd`, a glob, a path under a variable (by its last part, such as `$D/run-id`, and by the path before the variable, such as `<run>/run-id$X`), `dd of=`, a path written out in an interpreter's code (`python3 -c 'open("…")'`) or anywhere else in the command (a heredoc's body), a relative path in a heredoc's body or a here-string after `cd`, and a `cd` inside `$( )`, backticks, a shell's `-c` string or an `eval` string (whose `cd` also moves the commands after it) count, and so do `mkdir`, `touch`, and copying a glob or a folder's contents into the run folder itself. It decodes a `$'…'` quote's escapes as bash does, so `$'\x72un-id'` and `$'\162un-id'` read as `run-id`. It ends a `$( )` where the shell does, so a `)` in a quote (`$'…'` included), a heredoc's body or a `case` pattern inside one hides nothing, a `case` after `if`, `while`, `until` or another keyword, or as a function's body (`f() case …`, `function f case …`), included, and it follows `$( )`, backticks, `-c` and `eval` three levels deep. A command it can't read (a quote or `$( )` it can't close) or nested deeper than that is refused when it names a stem of the state's names, a `cd` or a removal, or the export variable. Still out of reach: a variable set in an earlier command or the environment and used alone (`rm "$F"`), a path an interpreter builds from parts or a `cd` in its code, a path in a heredoc's body built from a variable, a link to the run folder made under another name (`ln -s <run> /tmp/l && rm /tmp/l/run-id`), and folder flags such as `git -C` or `tar -C`. The check is timed like the rest: a command too long to check in time is refused. A PR body or reply that names a run-state path under a variable beside a word such as `rm` may be refused; send it with `--body-file`. For workflows it checks three times: what a file write adds, every workflow the commits in a push add or change (read with git before the push), and, in `harness/merge-gate.sh`, every workflow the PR changes.

- **Claude Code:** `PreToolUse` command hook on `Bash`, `Write`, `Edit` and `Read`, exit 2 to deny. The hook command turns any other non-zero exit, such as a crash, into 2, since Claude Code lets a step through on other exits. Permission deny rules such as `Bash(git push --force *)` add a second layer but miss variants like `git -C . push`, and plugins can't ship them (as far as the docs show), so the hook is the real boundary.
- **Codex:** runs only once the plugin is installed manually in the desktop app and you've trusted its hooks. `PreToolUse` hook on shell, `apply_patch`, `Edit`, `Write` and MCP tools, exit 2 or `permissionDecision: "deny"`. Hosted tools such as web search aren't covered, and Codex's docs call hooks "a guardrail, not a complete enforcement boundary". Back it with a rules file (`prefix_rule(..., decision="forbidden")` in `.codex/rules/`) and `workspace-write` sandboxing, which already makes `.git` and `.codex` read-only.
- **Cursor:** `beforeShellExecution` and `preToolUse` for commands and writes, `beforeReadFile` for credential reads, with `failClosed: true`.
- **Repo host:** a ruleset that blocks force-pushes to main, and protected environments with required reviewers for deploys. These cover the worst cases even with no agent hook installed.

### 2. Merge gate

**Rule.** Merge only when, checked just before the merge: CI passed on the head commit and the host says the PR merges without conflicts, so a branch behind main passes unless main's own rules still require an up-to-date branch (with `require-up-to-date: yes` in `GOAL.md`, it must also be rebased on current main); main isn't red, as `LOOP.md` ("Watching main") defines it: no gating check of main's CI fails, unless this is the `main-fix` PR and every gating check failing on main passed on it; the latest review's `loop-review` line exists and shows 0 blocking; every review comment has a reply with a fix commit, a follow-up task ID, the sweep task's ID, or the reason it is left for the human or recorded and closed (a close only on a finding the reviewer marked `sweep`), and every thread is resolved; each follow-up task named exists in the tracker, linked to this task, and each swept finding has its entry on the sweep task; the PR's head branch is the one the parent recorded on the task; the acceptance checks pass. The author's status in the tracker counts for none of these. Merge one PR at a time.

**Script.** `harness/merge-gate.sh <pr>`, called by a pre-tool hook matching the merge command (`gh pr merge`) and the repo host's MCP merge tool.

- **Claude Code, Codex, Cursor:** pre-tool hook on shell and MCP calls that runs the script and denies on any failure.
- **Repo host (strongest):** a ruleset on main requiring status checks to pass (including `loop-review` from rule 3), branches to be up to date only where `require-up-to-date: yes`, and conversations to be resolved. That covers everything except "each follow-up exists in the tracker", "the head branch is the recorded one" and "acceptance checks pass", which stay with the agent or a CI job. With these set, no agent can merge around the gate, hooks or not.

### 3. Parsed review verdict

**Rule.** The loop reads the verdict and counts from the machine line at the end of the reviewer's review body, `<!-- loop-review: {"verdict": …, "blocking": N, "nonblocking": N} -->`, with `"scope": "delta"` added on a delta check, on the repo host, never from the reviewer's report. Only reviews count, never plain PR comments, and the verdict covers only the commit it was posted on: if the PR's changes differ by merge time, the review runs again. After a rebase, line numbers don't count: one that only moves the PR's lines keeps the verdict. A missing or unparseable line counts as no verdict and the review runs again.

**Script.** `harness/review-verdict.sh <pr> [dir] [owner/repo]`, used by the merge gate and the done check. With `- reviewer-login: <login>` in `GOAL.md`, only that account's reviews count.

- **All three agents:** called from the merge-gate hook. The hook also refuses a `loop-review` line from any named agent but the cold reviewer, and a thread reply from one that opens with a re-label (`**now non-blocking**` or `**now blocking**`, inline, from a `-F body=@<file>` or `--input` file, or by MCP). It reads a `gh api` reply's body as the shell splits the command, so a code span, a bracket or a `-f body=` inside a quoted body stays part of that body. It trusts that split only when `gh` is the command's first word (not `eval`, `bash -c` or another wrapper), in a plain command in which every other command only reads or deletes files (a sourced file can define an alias, and `set -H` turns on history expansion): outside quotes nothing but letters, digits, spaces, newlines, `_ . / : = @ , + % ^ - ; & |`, redirects and heredocs (an unquoted one with no `$`, backtick or backslash in its body), and no `$`, backtick or backslash inside double quotes, with no `alias` outside a heredoc body. In any other command any marker counts, and a body file or stdin counts as unreadable, as does any reply or GraphQL call that holds an `@` or `--input` once quotes and backslashes are taken out, or that holds a `$` or backtick: a `$'...'`, `$(...)`, backtick or variable (one `printf -v` or the environment set) can spell one. A `-f`/`--raw-field` value may hold them, since `gh` never reads it as a file, when `gh` is the first word of its command (under `eval` the value is split again), the rest of the command is plain (`{owner}`, `{repo}` and `{branch}` aside) and the hook ends the value where bash does: each `$(...)` or backtick inside double quotes, holding no `( ) { } $ \ # <`, no `case` (a pattern's `)` doesn't end it in bash) and no unclosed quote, and no unquoted glob, brace or `$name` in the value. So `-f body="Fixed in $(git rev-parse --short HEAD)"` passes, and `-f body=$(git rev-parse HEAD)` is refused, as is a reply with a variable outside a `-f` value. The cost covers any API write from a named agent with a variable in its endpoint, not only replies (`pulls/$PR/...`, `issues/$N/comments`, `issues/$GOAL/sub_issues`): it is refused with its own reason, to write the endpoint's numbers out. A `gh api graphql` call or a thread reply (`.../replies`) counts as a write even when its text reads as a GET, since an escape can hide its fields. A named agent's write also gets the reply checks when its own endpoint holds a `$`, a backtick, or an unquoted glob or brace (`repl?es`, `{repos/.../replies,--input}`), or when it has a second endpoint word while the command holds any of these (`gh api $X <file> repos/...`), since each can hide a flag or the endpoint itself. An endpoint continued onto the next line with a backslash counts as one word, as bash reads it. When the hook can't split the command (a quote never closed, even on a later line that bash reaches only after the call has run), it treats the endpoint as hidden, and the refusal says to close the quote or `$(`. An unquoted query string on a written-out endpoint (`issues/3?x=1`) counts as a glob too, since bash may read its `?` as one, and the refusal says to quote the endpoint or drop the query string. A read goes by the rule below, so `gh api repos/o/r/issues/$N --jq .id` passes, and `N=$(...); gh api repos/o/r/issues/$N` is refused, to write the endpoint's numbers out. The hook reads the word after a `gh api` flag that takes a value (`-t`, `-H`, `--jq`..., also at the end of a group led by `-i`, as in `-iq .id`) as that value, as `gh` does, both for the body and for the endpoint, so in `-t -f --input=<file>` the `--input` names a body file and in `-it '{{.body}}' repos/.../replies` the endpoint is the reply's. It also checks each `gh api` call again with its endpoint and method read with quotes kept, so a header value with a space (`-H 'X: y'`) or one that reads as a flag (`-H 'Y: -X GET'`) can't hide a write from these checks. The first read still drops quotes, so a refusal that rests on such a header read as the endpoint stands: put the header after the endpoint, or leave it out. (The first read also covers `gh` inside `$(...)` or backticks, which the second can't see, so it can't simply be replaced.) Any other `gh api` call that reads as a GET gets the write checks too when bash may pass `gh` a method, field or `--input` the hook can't read: a word that starts with an expansion (`$'--inp\x75t'`, `"$OPT"`) or, outside quotes, with a glob or a brace (`{--input,<file>}`, `''{-X,PUT}`, `?-input`, `[-]-input`), an unquoted `$(...)`, backtick or variable outside the endpoint, or any of these in a command that isn't `gh` or one that only reads files (`eval`, `xargs`). A read stays a read when it is plain (`{owner}`, `{repo}` and `{branch}` aside), or when each expansion is a variable in its endpoint (`issues/$N`), sits in double quotes after the start of a word (`"repos/o/r/pulls/$PR/reviews"`, `-H "Accept: $T"`), or is in a command that only reads files beside it (`| grep "$X"`). An output redirect's target never reaches `gh`, so one that is plain but for a variable in double quotes (`> "$OUT"`, `2>"$LOG"`) doesn't count; one with a `$(...)` or backtick does, since it runs a command. A known gap: an unquoted variable in a read's endpoint (`issues/$N`) is taken as it is, so one that holds a space splits the endpoint, and its later words reach `gh` as flags (`N='3/reviews --input <file>'; gh api repos/o/r/pulls/$N` posts a review). A named agent's write with such an endpoint is refused, but a read can't be told apart from this without refusing every read with a variable in its endpoint. Put the variable in double quotes (`"repos/o/r/pulls/$N"`) and the gap closes; the repo host's rules stay the guard. An unquoted glob (`*`, `?`, `[...]`) outside a `-f` value also makes a reply's or GraphQL call's body file unreadable, since `-F body=*` beside a file named `body=@x.md` is `-F body=@x.md`, unless it is in a command that only reads files and every command is `gh` or one of those. A body file or stdin also counts as unreadable when another command in it could stand in for `gh` or write the file, which is any command but a few that only read or delete files. Where it can't read the body before the command runs (a body made by `$(...)` or a variable, or stdin), any marker in the command counts, and so does a marker in any other command, such as a reply sent with `curl` or a script. With more than one body in the command, or in a GraphQL reply whose body or variables come from a file, a marker anywhere in them counts. A GraphQL call that is only a query gets none of these body checks: its query has no `mutation` in the command or in what the hook reads of it (inline, a file at a full path, a relative one with no `cd` or after a single `cd` to a full path, or stdin from a heredoc, `echo`, `printf`, `cat` of one file or `jq -n` with a filter that is one plain value), and nothing beside it could change the query first (every other command only reads files, or reads the call's output; when the query comes from a file, that command is a filter such as `jq`, `grep`, `sort` or `tr` that doesn't name the query file, since it runs while `gh` reads the query, so one that could move or link a folder on its path, such as `ln`, `mv`, `xargs`, an interpreter, `sed` (its `e` command runs one) or a `sort` or `uniq` flag that runs a program or writes a file (`--compress-program`, `-o`, a second `uniq` file), sends the call through these checks with a reason that names the pipe; an inline or echoed query has no file to swap), and only one word in it could run `gh`, so no wrapper such as `env`, `xargs` or `time` runs a second call. With quotes and backslashes taken out, any word whose last path part is `gh` counts (`gh`, `/usr/bin/'g'h`), also after a `:`, `@`, `%`, `+` or `^`, since a wrapper can make a path of the text before it (`xargs -I: env :gh`); a path through a `gh` folder, a `--jq .data.gh` and the folder of the one `cd` don't. After `xargs`, a flag that sets a placeholder (`-I`, `-i`, `-J`, `--replace` or a shortened form such as `--rep`) counts as a second word, since the placeholder can make any word `gh` (`xargs -IX env Xgh`), and so does `parallel`. It may take a variable from the shell, as `-F n="$PR"`: a written-out key and a value that uses the shell only as `"$NAME"` or `"${NAME}"` inside double quotes, which can't make the query a mutation or the word a flag. Any other `$` or backtick in a GraphQL call's variables, with no `mutation` in its text, is refused with its own reason, to write the value out (`-F n=74`) or quote the variable whole. Only a `gh api` reply whose one inline body it read may mention one partway through. When another command beside the reply stops that (a `cd` or `git` command, say), the refusal says to post the reply as a command of its own. It also refuses a reply or GraphQL write beside anything that turns on bash history or reruns a line from it (`set -H`, `set -o history`, `set -o histexpand`, a flag group holding `H`, an interactive `bash -i` or `sh -i`, `shopt -o history`, `histchars`, `SHELLOPTS`, or `fc` or `history` as a command, also after a variable assignment, a redirect, or `if`, `while`, `until` or `!`, or as the first word of a `trap` string; a brace expansion such as `{set,}` anywhere, or a pattern such as `f?` as a command word, counts too, since the shell builds the word), since a later line such as `^old^new^`, `!!:s/old/new/` or `fc -s old=new` reruns the reply with its text changed after the hook read it. The refusal says to post the reply as a command of its own, without history expansion. In a plain command it doesn't look in what `gh` only sends (its `-f`, `-F` and `--input` values, quoted words and heredoc, or those of a plain `echo`, `printf` or `cat` piped into it), so a reply whose body mentions `history -s` or `histchars` passes. The same holds when the command is plain but for `-f` values holding a `$(...)` or backtick it accepts (as above), except that the text of each substitution is still read, since the shell runs it. It refuses a body it can't read at all: a file at a relative path after `cd`, a path with a space, a path starting with `~` or holding `..`, a folder, a path under `/dev` or `/proc` (or a link to one), a file `gh` reads while its own command redirects input, or stdin from anything but a heredoc the shell doesn't expand or a pipe from a plain `echo`, a one-argument `printf` or `cat` with such a heredoc, with no other command beside it but the `gh` call. On stdin, text that becomes a marker only when the shell or gh reads it (printf escapes or `%s`, an unquoted heredoc with `$(...)`, a JSON `\u` escape on stdin) counts as unreadable. It also refuses a file reply whose command may change the body file, since it can't see what gh will post: a redirect into the file or a link to it, a wrapper such as `bash -c` or `xargs` around the `gh` call, any `$(...)`, backtick or `<(...)`, or any command beside the `gh` call but a few that only read or delete files (`cat`, `head`, `tail`, `wc`, `ls`, `grep`, `jq`, `diff`, `test`, `echo`, `printf`, `rm`...). Write the file in one command and post it in the next. It also refuses to let any named agent but the cold reviewer post or edit a PR review at all (`gh pr review`, `gh api` writes to `pulls/<n>/reviews`, GraphQL review mutations), since a review's body can reach `gh` in ways the hook can't read. Other agents reply on review threads instead.
- **Repo host:** `templates/ci/loop-review.yml` runs on PR and review events, parses the latest review's line and sets a `loop-review` status: failing when blocking > 0, the line is missing, or the review was on different changes. Set the repo variable `LOOP_REVIEWER_LOGIN` to limit it to one account, and `LOOP_BRANCH_PREFIX` to gate only the loop's branches and its media branch and pass every other PR at once. Make it a required check in the ruleset.
- **Limit:** if the author and the reviewer post as the same account, the host can't tell their reviews apart, so only the hook stands between an author and a forged verdict. Give the reviewer its own account and set `reviewer-login` for the strong version.

### 4. Done check, keep going

**Rule.** The parent keeps working until the goal is done, until it is waiting on the human and its slow check for answers has run out, or until its context passes the parent context limit and it stops for a fresh session to carry on (`LOOP.md`, "Keeping your context small"). Done means every task (follow-ups and the sweep task included) merged or cancelled by a decision, no task or decision open, nothing in flight, every **Done when** check passing and main green. Every round ends with a STATUS block of raw command output.

**Script.** `harness/loop-status.sh` queries the tracker and repo host itself and exits 0 for done or waiting, non-zero otherwise. It can't see the parent's context, so a stop hook built on it also lets a session end whose last message ends with a line that starts `Stopped: restart`.

- **Claude Code:** `/goal` works but is the weaker option: its evaluator is a small model that runs no tools and judges only the transcript, which is why `LOOP.md` asks for the STATUS block. A `Stop` command hook that runs `loop-status.sh` and returns `{"decision": "block", "reason": …}` checks the real state instead. Claude Code caps consecutive stop-hook continuations at 8; raise it with `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` for long runs.
- **Codex:** `/goal` (on by default) or a `Stop` hook returning `decision: "block"`, whose reason becomes the next prompt.
- **Cursor:** `stop` hook returning `followup_message`. Its `loop_limit` defaults to 5 follow-ups; set it to `null` and let `loop-status.sh` decide.
- **Repo host:** nothing.

### 5. Turn or budget limit

**Rule.** Stop after the turn or time limit in `GOAL.md` (default 200 turns) and post why.

- **Claude Code:** `claude -p --max-turns 200` in print mode. `/goal` has no limit of its own, so the start command's condition carries one. The stop hook can also count rounds.
- **Codex:** no max-turns setting found; `goals.max_goal_token_budget` caps a goal by tokens. The stop hook can count rounds.
- **Cursor:** the stop hook's `loop_count` input lets `loop-status.sh` stop at the limit.

### 6. Failure and review-cycle limits

**Rule.** A task stops and asks the human after 3 failed tries, or after 3 full cold reviews when the next check would be another full review: a delta check found a blocking issue, a blocking finding is disputed, the latest line won't parse, or the changes need one (limits from `GOAL.md`). When the author's fixes are small, blocking ones included, a delta check confirms them and doesn't count toward the review limit; LOOP.md step 8 says when a change needs a full review instead. The review that reaches the limit, and any delta check after it, use a narrower bar: it blocks only on what must be fixed before merge, and the author hands every other finding to a follow-up task rather than fixing it, so a PR with nothing must-fix left goes straight to the merge gate (`cold-review`'s REVIEW.md and ACTION.md, "From round 3"). The author still fixes the limit review's blocking findings. A delta check confirms small fixes without the human; one that finds a blocking issue, or fixes too large for it, stops the task straight away, so the human's decision is only whether one more full review may confirm them. A failed try is an author approach that failed, an author that died without pushing, or a reviewer that posted no countable review, each recorded in a task comment.

**Script.** `harness/subagent-gate.sh` (planned, not built yet) reads the task's `loop-state` (`tries`, `review_cycle`) from the tracker and the latest verdict from `review-verdict.sh`, and refuses to start another author or reviewer on a task at a limit as LOOP.md's "Limits" defines it: `tries` at the failure limit, or `review_cycle` (full reviews only) at its limit when the next check would be another full review. An author is let through while the review that brought `review_cycle` to its limit isn't yet the task's `handled_review`, since that review is actioned before the task stops, and while it answers non-blocking findings. The author owns its task's status and stage, but only the parent writes these two counts, so an author can't reset its own limit. A hook can't tell which agent wrote a tracker field, so that split rests on the brief.

- **Claude Code:** `PreToolUse` on the `Agent` tool runs the gate. Partial: the gate needs to know which task a subagent is for, so the parent must put the task ID in the description, and that's a convention the model has to follow.
- **Codex:** `SubagentStart` can't deny a subagent, so no gate is possible there. The limits rest on the skills.
- **Cursor:** `subagentStart` can deny. Partial for the same reason as Claude Code.
- **Repo host:** nothing.

### 7. Parallel task limit

**Rule.** At most 3 tasks in flight (from `GOAL.md`), plus the task with the `main-fix` label, which fixes a red main and never waits for a slot.

- **Claude Code:** the subagent gate from rule 6, once built, would count the goal's tasks that have an author `owner` in their loop state and deny a new author past the limit, except on a task with the `main-fix` label. Until then the limit rests on LOOP.md step 5.
- **Codex:** `agents.max_concurrent_threads_per_session` is a native cap, but it counts every subagent, reviewers included, so set it to cover authors plus reviewers.
- **Cursor:** a `subagentStart` gate, as for Claude Code, also planned.

### 8. Model tier and escalation

**Rule.** The fast tier defaults to a lightweight coding model for small tasks. Use strong for large tasks, fixes to main, advice and all reviews. Reserve the orchestrator for the planning stage, and run the rounds on the run-parent tier (strong by default). If a worker model is unavailable or inherits the parent, pause for a same-tier replacement. No router model. A fast-tier task moves to the strong tier when an implementation approach fails, CI fails twice or blocking findings remain after its first review cycle.

- **All three agents:** the `cold-review` plugin ships a reviewer agent for each, with a pinned model (`model` in Claude Code and Cursor agent frontmatter, in Codex's agent TOML). Codex plugins can't ship agents, so Codex's is copied into `~/.codex/agents/` by hand. Authors get no pinned agents: `GOAL.md` sets their tier, and a pinned author agent would override it.
- **Claude Code:** the `Agent` tool input includes `model`, so the subagent gate can check it against the task's size and escalation state.
- **Cursor:** a `subagentStart` gate (planned). Its input has `subagent_type` and `subagent_model`, and it can deny.
- **Codex:** the pinned reviewer only. `SubagentStart` can't deny.
- The escalation decision itself (when to switch) stays in the skill; the gate only refuses a tier that contradicts the recorded state.

### 9. Ask before a merge that deploys

**Rule.** If merging deploys, the loop asks the human first unless `GOAL.md` says the loop may merge anyway.

- **All three agents:** part of `merge-gate.sh`, which reads "Merging deploys" from `GOAL.md`.
- **Repo host:** a protected environment with required reviewers. This doesn't stop the merge, but holds the deploy job until a human approves, which is the part that matters.

### 10. Reviewer is read-only

**Rule.** The cold reviewer comments only: no commits, approvals, merges or resolved threads. It never sees the author's brief, report or reasoning.

- **Claude Code:** the reviewer agent's `disallowedTools` (in the `cold-review` plugin) removes `Edit` and `Write`, and this plugin's hard-stop hook denies `git push`, `gh pr merge`, approvals and thread resolution when the hook input's `agent_type` is the reviewer. The hook reads a review's `--input` file before the command runs, so the reviewer must post it in a command of its own, and the file must be JSON. A `-F event=@file` value is read as the file's text, and `gh pr review` short flags with an `a` or `r` in them (`-a`, `-ab ok`, `-r=true`) are refused. Isolation is native: a subagent starts with a fresh context.
- **Cursor:** the reviewer agent's instructions. `readonly: true` blocks file edits and every state-changing shell command, which would also stop the reviewer's temp worktree, test runs and posted review, so the agent ships without it. The hard-stop hook still runs, but `preToolUse` and `beforeShellExecution` input names no subagent, so it can't tell the reviewer from the parent. Isolation is native: a subagent starts with a clean context.
- **Codex:** the reviewer agent's instructions. A custom agent can't be made read-only on its own, and `PreToolUse` input has no `agent_id` or `agent_type`, so the hook can't tell the reviewer from the parent. The hook matches `cold_reviewer`, Codex's way of writing the name, for when that changes.
- **Repo host:** run reviews under a bot identity whose token can comment but not push or merge.

### 11. Author stays on its own branch and starts no subagents

**Rule.** An author never touches main or another task's branch, and starts no subagents of its own.

- **Claude Code:** the hard-stop hook compares the push target with the branch in the author's worktree. Leave `Agent` out of the author agent's tools, or set `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1`, which stops nesting below the parent's subagents.
- **Cursor:** subagents nest one level only, so the no-subagents half is native. Branch checks via `beforeShellExecution`.
- **Codex:** branch checks via the pre-tool hook. No maximum nesting depth is documented.
- **Repo host:** rulesets can restrict pushes to main; they can't tell one task's agent from another's on the same identity.

### 12. Only remove the loop's own worktrees

**Rule.** Never remove a worktree the loop didn't create (folder and branch carry the `loop-` prefix).

- **All three agents:** the hard-stop hook denies `git worktree remove` on a path without the prefix. Claude Code also has a `WorktreeRemove` event; whether it can block wasn't checked.

### 13. Hooks cover subagents

**Rule.** Every subagent runs under the same hard stops as the parent.

- **Claude Code:** yes. Hooks from settings and plugins fire for subagents' tool calls, with `agent_id` and `agent_type` in the input.
- **Codex, Cursor:** not confirmed in the docs read. Test before relying on it; until then, each subagent's brief repeats the hard stops.

### What stays in the skills on purpose

These are judgment, or need the model's own reading, so no harness enforces them:

- intake: what to infer, what to ask, batching the questions
- decisions: when to raise one, whether an answer settles it, and what it changes in the plan
- decomposing the goal, sizing tasks, the dependency graph
- how to review and what counts as blocking
- fixing, handing on or disputing each comment
- assigning a task and writing its loop state before starting its author, and claiming progress only with evidence (the done check and merge gate catch the worst failures of these)
- an author writing only to its own task, the follow-ups it creates and its entries on the goal's sweep task: tracker tools name items too differently for a hook to tell one from another, so this rests on the brief, and on the parent checking what authors wrote against the repo host before every merge

## Not yet verified

- All three agents: whether the harness shows the parent its context size, which the restart past the parent context limit needs (rule 4), and, in Claude Code, whether the restart wrapper's `claude -p` prints the session's last message so that its last line is the stop comment's first line.
- All three agents: the split between the planning stage and the run stage (`LOOP.md`, "Planning and run stages"): the hand-over restart onto the run-parent model, the wrapper's switch of model, and a planning subagent on the orchestrator tier for a replan. None of it has run live, and its cost saving is an estimate from earlier runs.
- Codex: whether hooks fire inside subagents (rule 13), and whether the reviewer agent loads from `~/.codex/agents/` and runs on its pinned model (rule 8).
- Cursor: whether hooks fire inside subagents (rule 13), whether the plugin's reviewer agent and `/loop-start` command load, and whether the reviewer runs on its pinned model or falls back to another (rule 8).
- Claude Code: whether the `WorktreeRemove` event can block (rule 12), whether a plugin can ship permission deny rules (rule 1), and whether a `claude -p` session stays alive while only a background command is running ("Checking for answers").

- Cursor: whether `.cursor-plugin/plugin.json` ships hooks through its `hooks` field, whether `CURSOR_PLUGIN_ROOT` is set for plugin hooks, and whether `failClosed` applies to every event in `cursor/hooks.json`. Not yet run in Cursor.
- Codex: the hooks were written to its documented input and exit codes but not yet run in Codex. Codex runs them only once the user trusts the plugin's hooks.
- Codex and Cursor: whether the parent runs `run-export.sh` at each stop, the only export they get, and where each keeps a session's transcript for the export command to find (Run data).
- Claude Code: whether the detached session-end export finishes after the session's process exits, on macOS and in cloud sessions (Run data).

Until these are checked, each subagent's brief repeats the hard stops. [The live tests](../../docs/live-tests.md) list how to check each one.

## Sources

Read on 2026-12-09, and again on 2026-12-14 for rules 6, 8, 10 and 11.

- Claude Code: [hooks](https://code.claude.com/docs/en/hooks), [/goal](https://code.claude.com/docs/en/goal), [subagents](https://code.claude.com/docs/en/sub-agents), [permissions](https://code.claude.com/docs/en/permissions), [CLI](https://code.claude.com/docs/en/cli-reference)
- Codex: [hooks](https://learn.chatgpt.com/docs/hooks), [rules](https://learn.chatgpt.com/docs/agent-configuration/rules), [subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents), [goals](https://learn.chatgpt.com/use-cases/follow-goals), [config reference](https://learn.chatgpt.com/docs/config-file/config-reference)
- Cursor: [hooks](https://docs.grok.com/build/agents-window/hooks), [subagents](https://docs.grok.com/build/agents-window/subagents)
