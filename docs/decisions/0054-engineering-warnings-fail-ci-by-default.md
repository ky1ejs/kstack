# 0054: Warnings fail CI by default, after every test has run

Date: 2026-12-20

## Context

Pillar's `test-ios` job passed with a page of warnings in its log: Swift concurrency warnings in the app and its tests, SwiftUI's "Accessing State's value outside of being installed on a View" from tests that read a view's `body`, and Thread Performance Checker priority inversions from a database pool called at a lower priority than its own queues. Nothing failed on them, so no agent read them. The owner asked that warnings fail the test run after it finishes, by default, and that the engineering rules say so, with the Apple guidance for fixing each kind (Pillar's decision 0063 applies it there).

## Choice

- A new Warnings section in `any-tech.md`: CI fails on every compiler and linter warning in the repo's own code and every warning a test run records. It runs every test first and then fails with one list, counts the repo's code and not its dependencies', keeps an incremental build from hiding a warning, and fixes warnings rather than silencing them. Turning off a whole class of warnings, or adding an allow list, is the repo owner's decision, written in a decision record.
- A Warnings section in `apple.md`: where xcodebuild and the result bundle put each kind of warning, what the treat-as-errors settings and Swift's diagnostic groups (SE-0443, SE-0480) do and don't cover, and how to fix the kinds Pillar hit. The fixes follow the Swift compiler's messages, SwiftUI's runtime warning text and Apple's "Diagnosing performance issues early".
- It is a default, not a fifth required rule (0015): a repo can depart from it with a stated reason, as with any other default.

## Reason

- **An agent reads only what fails.** A warning in a passing log is noise to an agent loop, so warnings pile up until a real one is lost among them.
- **One list per run:** failing at the first warning, as the compilers' treat-as-errors settings do, runs no test and shows one warning per round trip. It also misses runtime warnings, which only a test run records.
- **Incremental builds:** a build that doesn't compile a file again doesn't print its warnings again, so a check over a cached build can pass with a warning still in the code. Pillar found this while adding its check.

## Trade-offs

- A runtime warning that comes and goes between runs of the same code would fail runs at random. Pillar's check has no allow list or retry for it. A repo that hits one records an allow list entry in a decision record, as `any-tech.md` (Warnings) allows.
- Warnings in dependencies aren't counted, so one that matters is caught only by reading their release notes.

## What would reopen it

- Enough repos meet it that making it a required rule costs no repo a cleanup (proposed).
- A runtime warning class proves too unstable to fail on by default (proposed).
