# 0061: Warnings fail CI by default, after every test has run

Date: 2026-12-26

## Context

An iOS app's CI passed with a page of warnings in its log: Swift concurrency warnings in the app and its tests, SwiftUI's warnings from tests that read a view's `body`, and priority inversions from a database pool. Nothing failed on them, so nobody read them. That app, [Pillar](https://github.com/ky1ejs/pillar), now fails its test run on them (its decision 0065). [Issue 228](https://github.com/ky1ejs/kstack/issues/228) asks that the engineering rules say the same for every repo.

## Choice

- `any-tech.md` (Warnings): CI fails on every compiler and linter warning in the repo's own code, and every warning a test run records. Every test runs first, then the run fails with one list.
- `apple.md` (Warnings): where Xcode puts each kind of warning, which compiler settings help, and how to fix the kinds Pillar hit.
- `checks/check-apple-warnings.sh`: Pillar's check, made to work in any repo. Three things differ from the original:
  - It touches the files that warned itself. The original writes a list for the test script to touch before its next build.
  - A log or result bundle it can't read fails the run, where the original skips a missing one.
  - The folders it leaves out are options.
- It is a default, chosen by the owner over a fifth required rule (0015). A repo can depart from it with a stated reason.

## Reason

- **People and agents read what fails.** A warning in a passing log is one nobody fixes.
- **One list per run.** Treating warnings as errors in the compiler runs no test, shows some of the warnings, and misses the ones only a test run records.
- **An incremental build hides warnings.** Pillar found that Xcode doesn't repeat the warnings of a file it doesn't compile again, so a second run passed with the warning still in the code.

## Trade-offs

- A runtime warning that comes and goes fails runs at random. It is handled as a flaky test. The script has no allow list, so a repo that needs one adds it to its copy and records why.
- Warnings in dependencies, and lines in Xcode's log with no file, such as the linker's, aren't counted.
- The script reads text from xcodebuild and JSON from `xcresulttool`. A change in either format could hide warnings, so its header says to plant a warning of each kind when setting it up. `xcresulttool get build-results` would avoid reading the log, but [a report on Apple's forum](https://developer.apple.com/forums/thread/769351) says it leaves out warnings the build printed.
- Its tests run on made-up logs and JSON in Pillar's shape. Nobody has run this version on a Mac yet.
- No script checks the rule on other stacks. Review does.

## What would reopen it

- Enough repos meet the rule that making it required costs none of them a cleanup.
- A kind of runtime warning proves too unstable to fail on by default.
