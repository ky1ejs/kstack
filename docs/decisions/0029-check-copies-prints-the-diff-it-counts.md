# 0029: check-copies.sh prints the diff it counts, with pins and line endings left out

Date: 2026-12-18

Supersedes the part of [0016](0016-engineering-copies-name-their-source.md) that has `check-copies.sh` print a command that shows a copy's diff.

## Context

0016 has `check-copies.sh` print, for each copy that differs, a `curl … | diff -` command. The line's `-N +N lines` count leaves action pins out, but that command compares the raw files, so a pinned copy of `engineering-checks.yml` with one real change counted one line and showed every pin as a change too (issue #114). A copy checked out with CRLF line endings also differed on every line, though nothing in it had changed.

## Choice

- Under each `differs` line, `check-copies.sh` prints the unified diff of the two sides as it compared them, indented, with the source's address and the copy's path as the diff's headers. It prints no command.
- Both sides are compared with carriage returns dropped, as well as with action pins read as equal.

## Reason

- The diff a person reads is the diff the count came from, so a pin or a line ending never looks like a change and every line shown is one to act on.
- A command that reproduced the unpinned diff would carry the script's `sed` expressions and two fetches; the script already holds both sides, so printing them is shorter and can't drift from what was counted.
- Line endings are a checkout setting, not a change to the copy.

## Trade-offs

- The output is longer: a copy edited on purpose prints its whole diff every run. 0016 already expects those copies to show as differing and their diffs to be read.
- The script now prints text from the copy and its source, not only paths. It is still run by a person or a scheduled report, not a required check.

## What would reopen it

Output long enough that people stop reading it, which would call for a summary with the diff behind a flag.
