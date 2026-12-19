# 0049: Cold reviewers clone with git, and GraphQL calls name the repo in GH_REPO

Date: 2026-12-19

## Context

0040 has a cold reviewer clone the PR with `gh repo clone <owner>/<repo> <scratch dir>/repo -- --branch <head>`. `gh repo clone` first looks the repo up over GraphQL, and in the cold review of #179 a proxy that refuses GraphQL made it fail (`HTTP 403: GitHub GraphQL is not available`).

In the same run, issue 164 traced "Resource not accessible by personal access token" on the Pillar run to a wrapper in front of `gh` that holds one token per repo owner. It picks the token from `--repo`, a URL or `repos/<owner>/<repo>` path among the arguments (or a bare `<owner>/<repo>` after `gh repo`), then `GH_REPO`, then the origin of the folder the call runs in, and falls back to another owner's token. A GraphQL call names no repo, so from a folder that isn't a checkout of the PR's repo it got the wrong token. That wrapper serves github.com only and reads `GH_REPO` as `<owner>/<repo>`, with or without a leading `github.com/`.

## Choice

- `REVIEW.md` step 4 clones with `GIT_TERMINAL_PROMPT=0 git clone --branch <head> https://<host>/<owner>/<repo>.git <scratch dir>/repo`, and with no `--branch` when the fork is gone. Where git has no credentials for a private repo, the reviewer falls back to `gh repo clone` as 0040 had it. The rest of 0040 stands: a plain clone in the folder it is given, never a worktree, checked against the head SHA and removed after.
- Every GraphQL call in the plugins' scripts (`review-threads.sh`, `resolve-thread.sh`, `merge-gate.sh`, `pr-review-handler`'s `fetch-comments.sh`) sets `GH_REPO` to the PR's repo, over any value the caller set: `<owner>/<repo>` on github.com and `<host>/<owner>/<repo>` on another host. `ACTION.md` tells authors to do the same on their own GraphQL calls.

## Reason

- **A plain clone needs no API call,** so it works where GraphQL is refused, and git's own credential helper supplies the token.
- **`<owner>/<repo>` on github.com** is the form the run showed working and the one a per-owner token picker most plainly reads. Plain `gh` ignores `GH_REPO` on a `gh api --hostname` call with no placeholders, so the value changes nothing there. On another host, `<host>/<owner>/<repo>` is `gh`'s own form, and the github.com-only wrapper has no token to pick there anyway.

## Trade-offs

- A reviewer on a machine where git has no credentials for the host tries the clone twice for a private repo.
- Each script repeats the two lines that pick the `GH_REPO` form, since the plugins share no library.

## What would reopen it

A `gh repo clone` that skips the API lookup, or a token picker that needs another `GH_REPO` form.
