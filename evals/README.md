# Evals

Scripted evals that run kstack's hooks and harness scripts on recorded and
documented inputs from the outside world: GitHub's API, and each agent's hook
input. The plugins' own tests (`plugins/*/tests/`) check the scripts against
hand-written fakes; these check them against what the outside world actually
sends, so a fake that drifted from reality can't hide a bug. CI runs them on
each pull request that changes a file they read (see AGENTS.md). They call no
model and need only bash, git and jq.

```sh
evals/run.sh
```

```sh
evals/run.sh merge-gate
```

| Suite | What it runs | On what |
| --- | --- | --- |
| `merge-gate/` | agent-loop's `merge-gate.sh`, with `review-verdict.sh` and `lib.sh` | PR 60 and main as GitHub returned them while PR 60 was open and green, then one check changed at a time: every workflow event, check status and conclusion on main, every check state on the PR, and the rest of the gate's refusals |
| `review-rounds/` | cold-review's `fetch-pr.sh` and agent-loop's `review-verdict.sh` | the reviews recorded on PRs 38, 45, 50 and 52, including PR 52 replayed one review at a time through its 15 rounds |
| `hook-inputs/` | the command lines in each plugin's `hooks.json`, from an install path with a space and an apostrophe | each agent's whole hook input as its documentation describes it: Claude Code, Codex, Cursor (with a byte-order mark and an empty `cwd`) and Copilot |

Each suite's `run.sh` says where its inputs came from and how its expected
answers were reached. Expected answers are written from GitHub's and the
agents' documented behaviour, not read from the scripts under test.

## Known gaps

A `known_gap` case is one the code gets wrong today. It is listed on every
run without failing it, and fails once the code gets it right, so the PR with
the fix turns it into a plain `expect`.

## Replaying GitHub

`lib/gh` stands in for the GitHub CLI and answers from a recording: it applies
the caller's `--jq` to each page, prints every page with `--paginate`, keeps
only the fields `gh pr view --json` asks for, and answers a missing response
with a 404, as gh does.

It answers only the exact requests listed in a recording's `api/INDEX`: host,
method, path, every query parameter, the Accept type and every `-f`/`-F`
field. So a script that asks for the wrong commit, page size, repo or PR gets
a 404 and the eval fails, rather than being handed the right answer to the
wrong question. `merge-gate/run.sh` opens with cases that check this. The
header of `lib/gh` lists how recordings are laid out.

To record a pull request again:

```sh
evals/record.sh ky1ejs/kstack <pr> evals/merge-gate/recorded
```

It keeps only the fields the harness reads. Where GraphQL is refused, it
builds `pr-view.json` from the REST API in gh's shape and leaves
`api/graphql.json` for you to write; `SOURCE` records which.
