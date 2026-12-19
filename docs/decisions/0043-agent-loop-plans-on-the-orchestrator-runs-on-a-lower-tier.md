# 0043: The agent loop plans on the orchestrator tier and runs its rounds on a lower one

Date: 2026-12-19

Supersedes the parent part of [0020](0020-reserve-top-models-for-the-parent.md): the parent no longer runs on the orchestrator tier for the whole run. The rest of 0020 stands: implementation, advice and reviews stay below the orchestrator tier, model names stay in one mapping per provider, and each goal snapshots the resolved tiers.

## Context

0020 put the whole parent on the orchestrator tier and kept everything else below it, because repeating the top tier's cost on every call adds up. The parent's own rounds repeat it too. In eight loop runs (Dec 10 to 14, 2026, about $2,035 in all) the parent cost $608. Intake and decomposition cost under $3 before the first author started, in most runs. Nearly all the rest was the round loop: rereading a 460k to 580k token context, hand-back turns ($333), CI and merge gate checks ($103) and tracker calls ($90). On the strong tier the same rounds would have cost about $160 less: cache reads cost the same, and cache writes and output cost half. That is an estimate from those runs, not a measurement (issue 141).

`LOOP.md` said "Only the parent may use that model family", so a run couldn't move its parent to the strong tier without sharing a family with strong authors and reviewers.

## Choice

- The parent's work has two stages. The **planning stage**, on the orchestrator tier, does intake, the decisions to settle with the human before the first task, the task breakdown and its graph, and every replan. The **run stage**, on a new `run_parent` tier, does the rounds: assignment, waiting, merges, tracker writes, checking for answers, watching main and status.
- Each provider's `models.json` gets `run_parent`, which names a tier, `strong` by default, or `orchestrator`; never `fast`, and never a model. Intake refuses any other value in a repo or goal override and asks the human. `scripts/reviewer-models.sh` checks it, `scripts/validate.sh` checks that `GOAL.template.md` lists every key of the mapping, and each goal's `GOAL.md` records it with the model it resolves to.
- The planning stage hands over through `GOAL.md` and the tracker. A goal's first session starts on the orchestrator model, plans, and stops with status restart, the same resume path as the restart past the context limit (0025). The next session runs the rounds on the `run_parent` model. Where a harness lets a session clear its own context and switch its model, it does both in place instead.
- A start can tell an unfinished planning from the rounds by what the tracker and the run folder already hold: no `GOAL.md`, no round comment yet, or a newest round comment that is a planning one (`Round <n>, planning`) with no `Planning handed over.` stop after it. Only the hand-over writes that line, so a planning stage that stopped blocked or over budget is still found unfinished. The planning stage doesn't restart past the context limit.
- The run stage never breaks the goal down again. When the goal changes, a task has to become several, or a decision would change the approach or the breakdown, it hands back: it creates a `replan` item in the tracker and starts a planning agent on it, a fresh subagent on the orchestrator tier that reads `GOAL.md` and the tracker, writes tasks, links and decisions, closes the item and reports. No idle planning session is kept for this. Where a replan needs the human, the planning agent links its decision as blocking the replan item and reports with the item open; reconcile starts the next planning agent only once that decision is answered, and the agent makes the answer's planning changes. It can't stop an author, close a PR or remove a worktree, so it leaves the decision unread, and the parent records it once the item closes, finishing what is left, such as dropping a task. Once the item closes, the parent releases its owner and reconcile leaves it alone. While a replan item is open, no task gets its first assignment, apart from a fix to main.
- A start that finds the planning unfinished, in a session below the orchestrator tier, hands it to a planning agent the same way, so a schedule can always start the loop on the `run_parent` model.
- The run parent may share a model family with authors and reviewers. Only the planning stage, and a run parent whose tier is `orchestrator`, uses the orchestrator family.
- A goal whose `GOAL.md` has no `run_parent` line, started before this change, keeps one parent for both stages, on the orchestrator, and never hands over. A session started on such a goal below the orchestrator carries on, says so, and hands any planning to a planning agent.

## Reason

- **The rounds are where the cost is.** Planning is a few dollars of a run; the rounds are hundreds. Moving only the rounds keeps the strongest model on the choices that shape the whole run.
- **Review independence comes from context, not the model.** 0018 makes a reviewer independent by starting it fresh, with none of the author's brief, report or reasoning. A reviewer on the same family as the run parent still reads only what the PR shows, so sharing a family doesn't weaken it. The owner chose to let the run parent share a family with authors and reviewers.
- **A fresh planning start is cheaper than an idle one.** A replan comes rarely, long after the planning stage's cache has expired, so waking an idle session would reread its whole context at full price. A fresh agent reads `GOAL.md` and the tracker, which hold everything the plan needs. The owner chose this over keeping the session alive.
- **A replan as a tracker item survives restarts.** Subagents end with the session that started them. An open replan item with no agent at work is picked up by the next reconcile, as an author's task is. A replan that waits on a decision starts no agent until the answer comes, so a decision left overnight costs no orchestrator-tier sessions.
- **A subagent for replans keeps one model per session.** Handing back by stopping would have every later start pick its model from the round log, which a plain schedule can't do. With a planning agent, every session after the first runs on the `run_parent` model.
- **`run_parent` names a tier, not a model,** so changing the strong model moves the run parent with it, and `fast` is refused because the run stage judges merges, limits and decisions.

## Trade-offs

- The saving is an estimate from eight runs, not a measurement. Whether a strong-tier run parent makes more mistakes in reconcile, merges or decisions isn't known yet.
- A goal's first session and every later one need different models: a wrapper or a schedule has to start the right one (the plugin README shows how).
- A planning agent can't talk to the human in a session; where it must ask, it raises a decision. A replan holds back new tasks until it closes.
- A task added mid-run is still scanned and linked by the run parent (steps 3 and 4 for one task), so where a replan stops and one task's planning starts is a judgment the run parent makes.
- None of this has run live yet.

## What would reopen it

Data from runs on the new split: missed or wrong merges, decisions or replans by the run parent, or a cost that doesn't fall as estimated. A change in model pricing that closes the gap between the tiers, or a harness that lets a session switch its model cheaply in place.
