# 0020 Reserve top models for the loop parent

Date: 2026-12-17

This supersedes the strongest-model requirement in [0018](0018-each-agent-gets-its-own-cold-reviewer.md). Its rules about reviewer independence, installation and author configuration still apply.

## Context

Every PR gets a review. A change after review can trigger another full review or a delta check. Using the parent's model for each of those calls repeats its cost across tasks and rounds.

## Choice

Run the parent on Astra or Fable. Keep implementation, advice and reviews below that tier. Use Sol or Opus for large tasks, escalations, fixes to main and independent reviews. Small tasks start on a lighter model. Escalate a failed implementation approach to the strong author for the next approach. Keep existing CI and review thresholds and task state so a resumed loop keeps its place.

Pin the Codex reviewer to Sol and keep Claude Code on Opus. Check installed copies before starting a loop because an old pin can override the goal. Cursor keeps its existing pin subject to the same tier check.

## When to revisit

Revisit the mapping when model families change or review results show a quality or cost problem. Compare missed blockers and the number of repeat reviews as well as the cost of each call.
