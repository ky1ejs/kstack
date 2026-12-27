# New decision records are named by date and title

Date: 2026-12-27

## Context

`any-tech.md` asked for numbered decision records, and kstack numbered its own. Two pull requests open at once can both take the next number. Git merges the two files without a conflict, since their names differ, and the clash in the index is easy to settle by keeping both lines. On one repo that follows these rules, [Pillar](https://github.com/ky1ejs/pillar), a taken number was a blocking finding on five pull requests, and `main` holds two records numbered 0097 ([issue 268](https://github.com/ky1ejs/kstack/issues/268)). kstack avoided it by hand: 0058 was taken while an open pull request held 0057.

## Choice

- **A new record is named by its date and a short title,** such as `2026-12-26-domain-icons-asked-once.md`. The date is the day it is written. The owner chose this for the engineering rules and for kstack's own records.
- **Numbered records keep their names.** kstack's are 0001 to 0062. The index lists them first, then the dated ones.
- **A record is referred to by its file name, or by a link.** An old one is still "decision 0053".
- **`scripts/validate.sh` fails** on a kstack record with any other name, on a number used twice, and on a record the index doesn't link. Agents copy the names they see in a folder, and 62 numbered ones are a strong example. The check is kstack's own; the engineering plugin ships none.

This replaces the numbering `any-tech.md` asked for. It ships in engineering 0.20.0.

## Reason

- **A name nobody has to reserve can't be taken twice.** Two records clash only when they share a day and a title, and then they are most likely the same decision, which git shows as a conflict.
- **No check can see the other pull request.** One on a pull request's head runs before the other merges, and one on `main` finds the clash after the merge and leaves someone to renumber the record and its references.

## Trade-offs

- "Decision 0053" is shorter to write than a dated name.
- A folder with both kinds has two styles for good.
- The index follows the order records merged in, so a dated line can sit below a later date. The date in the name says when the record was written.

## What would reopen it

- Dated names prove too long to refer to in code comments and reviews.
- A tracker or host gives each record a unique ID that every repo using these rules has.
