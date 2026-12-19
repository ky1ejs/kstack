# 0020 Reserve top models for the loop parent

Date: 2026-12-17

This supersedes the strongest-model requirement in [0018](0018-each-agent-gets-its-own-cold-reviewer.md). Its rules about reviewer independence, installation and author configuration still apply.

Its parent part is superseded by [0043](0043-agent-loop-plans-on-the-orchestrator-runs-on-a-lower-tier.md): the orchestrator tier now plans the run (intake, up-front decisions, the task breakdown and replans), and the parent runs the rounds on the `run_parent` tier, strong by default, which may share a model family with authors and reviewers. The rest of 0020 stands.

## Context

Every PR gets a review. A change after review can trigger another full review or a delta check. Using the parent's model for each of those calls repeats its cost across tasks and rounds.

## Choice

Use the orchestrator tier for the parent. Keep implementation, advice and reviews below that tier. Use the strong tier for large tasks, escalations, fixes to main and independent reviews. Small tasks start on a lighter model. Escalate a failed implementation approach to the strong author for the next approach. Keep existing CI and review thresholds and task state so a resumed loop keeps its place.

Keep model names in one mapping per provider. Generate each native reviewer pin from the strong tier and verify it in CI. This keeps provider releases out of the routing rules. The parent checks installed copies and aliases because static validation cannot see runtime inheritance or account availability. Repo overrides are optional and each goal snapshots the resolved tiers.

## When to revisit

Revisit the mapping when model families change or review results show a quality or cost problem. Compare missed blockers and the number of repeat reviews as well as the cost of each call.
