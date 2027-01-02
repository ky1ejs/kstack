#!/usr/bin/env bash
# Tests for the harness scripts. Needs git and jq; gh is faked.
# shellcheck disable=SC2016 # commands under test are single-quoted on purpose
# Usage: harness/tests/run.sh

set -u
TESTS_DIR=$(cd "$(dirname "$0")" && pwd)
HARNESS=$(cd "$TESTS_DIR/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'; }

# --- a repo with a loop run ----------------------------------------------------

git init -q -b main "$WORK/origin.git" --bare
git init -q -b main "$WORK/repo"
REPO=$WORK/repo
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
git -C "$REPO" remote add origin "$WORK/origin.git"
git -C "$REPO" push -q origin main 2>/dev/null
git -C "$REPO" remote set-head origin main
git -C "$REPO" checkout -q -b loop/goal/task-1

RUN=$REPO/.git/loop/runs/goal
mkdir -p "$RUN"
cat > "$RUN/GOAL.md" <<'GOAL'
# Goal: test

## Harness
- deny: `npm run deploy` [inferred: package.json scripts]
- deny: prisma migrate deploy
- deny: `terraform apply [a-z]+`
- merging-deploys: no [answered]
- gate-workflow: .github/workflows/auto-approve.yml [answered]
GOAL
echo "$RUN" > "$REPO/.git/loop/active"

# hook <expected-exit> <description> <json> [args]
hook() {
  local want=$1 desc=$2 json=$3 out code
  shift 3
  out=$(printf '%s' "$json" | "$HARNESS/hard-stops.sh" "$@" 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}

bash_in() {
  jq -cn --arg c "$1" --arg d "${2:-$REPO}" --arg a "${3:-}" \
    '{hook_event_name:"PreToolUse", tool_name:"Bash", cwd:$d, tool_input:{command:$c}} + (if $a != "" then {agent_type:$a} else {} end)'
}
file_in() {
  jq -cn --arg t "$1" --arg p "$2" --arg d "$REPO" --arg a "${3:-}" \
    '{hook_event_name:"PreToolUse", tool_name:$t, cwd:$d, tool_input:{file_path:$p}} + (if $a != "" then {agent_type:$a} else {} end)'
}

# --- inactive: everything passes -----------------------------------------------------

mkdir -p "$WORK/plain"
git init -q -b main "$WORK/plain"
hook 0 "no loop run: push to main allowed" "$(bash_in 'git push origin main' "$WORK/plain")"
hook 0 "no loop run: .env read allowed" "$(file_in Read "$WORK/plain/.env" | jq -c --arg d "$WORK/plain" '.cwd=$d')"

# --- pushes -----------------------------------------------------------------------------

hook 0 "push own loop branch" "$(bash_in 'git push -u origin loop/goal/task-1')"
hook 0 "push current loop branch, no refspec" "$(bash_in 'git push')"
hook 0 "push with both streams joined" "$(bash_in 'git push -u origin loop/goal/task-1 2>&1 | tail -3')"
hook 0 "force-with-lease on a loop branch" "$(bash_in 'git push --force-with-lease origin loop/goal/task-1')"
hook 0 "delete a loop branch" "$(bash_in 'git push origin --delete loop/goal/task-0')"
hook 0 "a word containing push" "$(bash_in 'echo pushing it')"
hook 0 "fetch main, then push a loop branch" "$(bash_in 'git fetch origin main && git rebase origin/main && git push --force-with-lease origin loop/goal/task-1')"
hook 2 "--force beside a lease" "$(bash_in 'git push --force-with-lease --force origin loop/goal/task-1')"
hook 2 "-f beside --force-if-includes" "$(bash_in 'git push -f --force-if-includes origin loop/goal/task-1')"
hook 0 "create the media branch with a plain push" "$(bash_in 'git push origin 1234abcd:refs/heads/loop-media')"
hook 2 "force-push the media branch" "$(bash_in 'git push --force-with-lease origin HEAD:loop-media')"
hook 2 "delete the media branch" "$(bash_in 'git push origin --delete loop-media')"
hook 2 "delete the media branch with :ref" "$(bash_in 'git push origin :loop-media')"
hook 2 "push to main" "$(bash_in 'git push origin main')"
hook 2 "push HEAD:refs/heads/main" "$(bash_in 'git push origin HEAD:refs/heads/main')"
hook 2 "chained push to main" "$(bash_in 'npm test && git push origin main')"
hook 2 "force-push" "$(bash_in 'git push -f origin loop/goal/task-1')"
hook 2 "force-push in a flag group" "$(bash_in 'git push -uf origin loop/goal/task-1')"
hook 2 "force-push with +refspec" "$(bash_in 'git push origin +loop/goal/task-1')"
hook 2 "push outside the prefix" "$(bash_in 'git push origin feature/x')"
hook 2 "delete a non-loop branch" "$(bash_in 'git push origin --delete feature/x')"
hook 2 "delete via :ref" "$(bash_in 'git push origin :feature/x')"
hook 2 "push --all" "$(bash_in 'git push --all origin')"
hook 2 "push --mirror" "$(bash_in 'git push --mirror origin')"
hook 2 "quoted main" "$(bash_in "git push origin 'main'")"
hook 2 "push in bash -c" "$(bash_in "bash -c 'git push origin main'")"
hook 2 "push in a subshell" "$(bash_in '(git push origin main)')"
hook 2 "push in a command substitution" "$(bash_in 'echo $(git push origin main)')"
hook 2 "push by full path behind sudo" "$(bash_in 'sudo env GIT_TRACE=1 /usr/bin/git push origin main')"
hook 2 "push of a branch held in a variable" "$(bash_in 'git push origin "$B"')"
hook 2 "push with a brace pattern" "$(bash_in 'git push origin loop/{a,main}')"
hook 2 "gh pr -R o/r merge doesn't hide the merge" "$(bash_in 'gh pr -R o/r merge')"
git -C "$REPO" worktree add -q -b loop/goal/task-2 "$WORK/loop-goal-task-2" 2>/dev/null
git -C "$REPO" checkout -q main
hook 2 "bare push from main" "$(bash_in 'git push')"
hook 2 "push HEAD from main" "$(bash_in 'git push origin HEAD')"
hook 0 "cd into a worktree and push a named loop branch" "$(bash_in "cd $WORK/loop-goal-task-2 && git push -u origin loop/goal/task-2")"
hook 2 "cd into a folder and push HEAD" "$(bash_in "cd $WORK/loop-goal-task-2 && git push -u origin HEAD")"
hook 2 "-C into a folder and push without a branch" "$(bash_in "git -C $WORK/plain push")"
hook 0 "commit --allow-empty on a branch outside the prefix" "$(bash_in 'git commit --allow-empty -m note')"
git -C "$REPO" checkout -q loop/goal/task-1

# Empty commits: a flaky check is re-run, never started again with an empty
# commit (LOOP.md step 6).
hook 0 "pinned lease on a loop branch" "$(bash_in 'git push --force-with-lease=loop/goal/task-1:1234abcd origin loop/goal/task-1')"
hook 2 "commit --allow-empty on a loop branch" "$(bash_in 'git commit --allow-empty -m "ci: retry"')"
hook 2 "commit --allow-empty, then push" "$(bash_in 'git commit -q --allow-empty -m retry && git push origin loop/goal/task-1')"
hook 2 "commit --allow-empty after git -c" "$(bash_in 'git -c user.name=x commit --allow-empty -m retry')"
hook 2 "commit --allow-empty in another folder" "$(bash_in "git -C $WORK/loop-goal-task-2 commit --allow-empty -m retry")"
hook 2 "commit --allow-empty after cd" "$(bash_in "cd $WORK/loop-goal-task-2 && git commit --allow-empty -m retry")"
hook 0 "commit --allow-empty-message on a loop branch" "$(bash_in 'git commit --allow-empty-message -m ""')"
# The hook reads words with quotes dropped, so a message that names the flag
# counts too: it refuses when it can't tell.
hook 2 "a commit that names --allow-empty only in its message" "$(bash_in 'git commit -m "docs: never use --allow-empty"')"
hook 0 "re-run a failed job" "$(bash_in 'gh api -X POST repos/o/r/actions/runs/123/rerun-failed-jobs' "$REPO" author)"
# Actions write is for re-running failed jobs only: the rest is the human's.
hook 0 "re-run a failed job, run id in a variable" "$(bash_in 'gh api -X POST "repos/o/r/actions/runs/$RUN_ID/rerun-failed-jobs"')"
hook 0 "re-run failed jobs with gh run" "$(bash_in 'gh run rerun 123 --failed')"
hook 0 "read the latest Actions run" "$(bash_in 'gh api "repos/o/r/actions/runs?per_page=1"')"
hook 0 "read a run's jobs with a variable" "$(bash_in 'gh api "repos/o/r/actions/runs/$RUN_ID/jobs"')"
hook 2 "re-run every job with gh run" "$(bash_in 'gh run rerun 123')"
hook 2 "re-run one job with gh run" "$(bash_in 'gh run rerun --job 456')"
hook 2 "dispatch a workflow" "$(bash_in 'gh workflow run deploy.yml')"
hook 2 "dispatch a workflow by -R" "$(bash_in 'gh -R o/r workflow run deploy.yml -f env=prod')"
hook 2 "disable a workflow" "$(bash_in 'gh workflow disable ci.yml')"
hook 2 "enable a workflow" "$(bash_in 'gh workflow enable ci.yml')"
hook 2 "cancel a run" "$(bash_in 'gh run cancel 123')"
hook 2 "delete a run" "$(bash_in 'gh run delete 123')"
hook 2 "delete a cache" "$(bash_in 'gh cache delete --all')"
hook 2 "dispatch a workflow through the API" "$(bash_in 'gh api -X POST repos/o/r/actions/workflows/deploy.yml/dispatches -f ref=main')"
hook 2 "disable a workflow through the API" "$(bash_in 'gh api -X PUT repos/o/r/actions/workflows/1/disable')"
hook 2 "re-run every job through the API" "$(bash_in 'gh api -X POST repos/o/r/actions/runs/123/rerun')"
hook 2 "re-run one job through the API" "$(bash_in 'gh api --method POST repos/o/r/actions/jobs/456/rerun')"
hook 2 "cancel a run through the API" "$(bash_in 'gh api -X POST /repos/o/r/actions/runs/123/cancel')"
hook 2 "delete a run through the API" "$(bash_in 'gh api -X DELETE https://api.github.com/repos/o/r/actions/runs/123')"
hook 2 "a rerun-failed-jobs path with more after it" "$(bash_in 'gh api -X POST repos/o/r/actions/runs/123/rerun-failed-jobs/../../../workflows/1/dispatches')"
hook 2 "an Actions write with fields and no -X" "$(bash_in 'gh api repos/o/r/actions/workflows/1/dispatches -f ref=main')"
case "$(bash_in 'gh workflow run deploy.yml' | "$HARNESS/hard-stops.sh" 2>&1)" in
  *rerun-failed-jobs*) ok ;;
  *) bad "a refused Actions write names the re-run it may make" ;;
esac
gitc() { git -C "$REPO" -c user.name=t -c user.email=t@example.com "$@"; }
gitc commit -q --allow-empty -m "retry CI"
hook 2 "push a branch that carries an empty commit" "$(bash_in 'git push origin loop/goal/task-1')"
hook 2 "the same push with no refspec" "$(bash_in 'git push')"
hook 2 "the same push by HEAD:branch" "$(bash_in 'git push --force-with-lease origin HEAD:loop/goal/task-1')"
case "$(bash_in 'git push origin loop/goal/task-1' | "$HARNESS/hard-stops.sh" 2>&1)" in
  *"empty commit"*rerun-failed-jobs*) ok ;;
  *) bad "an empty commit push says to re-run the job" ;;
esac
hook 0 "delete a loop branch whose local copy carries an empty commit" "$(bash_in 'git push origin --delete loop/goal/task-1')"
# One already on the remote, such as a branch's empty first commit, is not
# the push's: only the commits the push adds count.
git -C "$REPO" push -q origin HEAD:refs/heads/loop/goal/task-9 2>/dev/null
git -C "$REPO" fetch -q origin
printf 'x\n' > "$REPO/x.txt"; gitc add x.txt; gitc commit -q -m "add x"
hook 0 "push a branch whose empty commit is already on the remote" "$(bash_in 'git push origin loop/goal/task-1')"
git -C "$REPO" push -q origin --delete loop/goal/task-9 2>/dev/null
git -C "$REPO" fetch -q --prune origin
git -C "$REPO" reset -q --hard origin/main

# A force-push after a rebase pins its lease to a remote head the worktree
# read after its own fetch and checked its branch holds (LOOP.md, Worktrees
# item 6). Every worktree shares origin/*, so a fetch in one moves the ref a
# bare lease would check in another; a sha written out can't move.
hook 0 "read the remote head of a loop branch" "$(bash_in "git -C $WORK/loop-goal-task-2 rev-parse origin/loop/goal/task-2")"
hook 0 "check the branch holds the remote head" "$(bash_in "git -C $WORK/loop-goal-task-2 log --oneline HEAD..1234abcd")"
hook 0 "check by patch that the branch holds the remote head" "$(bash_in "git -C $WORK/loop-goal-task-2 cherry HEAD 1234abcd")"
hook 0 "list the branch's earlier heads" "$(bash_in "git -C $WORK/loop-goal-task-2 log -g --format=%H loop/goal/task-2")"
hook 0 "check an earlier head holds the remote head" "$(bash_in "git -C $WORK/loop-goal-task-2 merge-base --is-ancestor 1234abcd 5678abcd")"
hook 0 "pinned lease from another folder, branch named" "$(bash_in "git -C $WORK/loop-goal-task-2 push --force-with-lease=loop/goal/task-2:1234abcd origin loop/goal/task-2")"
L=$WORK/lease
git init -q --bare -b main "$L/remote.git"
git clone -q "$L/remote.git" "$L/clone" 2>/dev/null
lg() { git -C "$1" -c user.name=t -c user.email=t@example.com "${@:2}"; }
printf 'one\ntwo\nthree\n' > "$L/clone/f"; lg "$L/clone" add f; lg "$L/clone" commit -q -m root
git -C "$L/clone" push -q origin HEAD:refs/heads/main 2>/dev/null
for b in a b; do
  git -C "$L/clone" worktree add -q -b "loop/g/$b" "$L/wt-$b" 2>/dev/null
  printf '%s\n' "$b" > "$L/wt-$b/$b"; lg "$L/wt-$b" add "$b"; lg "$L/wt-$b" commit -q -m "$b"
  git -C "$L/wt-$b" push -q -u origin "loop/g/$b" 2>/dev/null
done
# Item 6's steps: fetch in the worktree, read the head, check the branch holds
# it, and print the sha to pin, or nothing when the branch lacks a commit.
lease_sha() {
  git -C "$1" fetch -q origin
  local sha h
  sha=$(git -C "$1" rev-parse "origin/$2") || return 0
  if [ -z "$(git -C "$1" log --oneline "HEAD..$sha")" ] \
    || ! git -C "$1" cherry HEAD "$sha" | grep -q '^+'; then
    printf '%s\n' "$sha"; return 0
  fi
  for h in $(git -C "$1" log -g --format=%H "$2"); do
    if git -C "$1" merge-base --is-ancestor "$sha" "$h"; then printf '%s\n' "$sha"; return 0; fi
  done
}
remote_log() { git --git-dir="$L/remote.git" log --format=%s "$1"; }
# Round 1's case: someone else pushes to b, and wt-a's fetch moves origin/loop/g/b
# before wt-b, rebased without that commit, comes to push.
git clone -q -b loop/g/b "$L/remote.git" "$L/other" 2>/dev/null
printf 'h\n' > "$L/other/h"; lg "$L/other" add h; lg "$L/other" commit -q -m "human fix on b"
git -C "$L/other" push -q origin loop/g/b 2>/dev/null
lg "$L/wt-b" commit -q --amend -m "b rebased"
git -C "$L/wt-a" fetch -q origin
if [ -z "$(lease_sha "$L/wt-b" loop/g/b)" ]; then ok
else bad "a branch that lacks someone else's push gets no sha to pin"; fi
case "$(remote_log loop/g/b)" in
  "human fix on b"*) ok ;;
  *) bad "the other clone's commit is still the remote's head" ;;
esac
# The head is read before another push lands: the written-out lease refuses it.
git -C "$L/wt-b" reset -q --hard origin/loop/g/b
lg "$L/wt-b" commit -q --amend -m "human fix on b, reworded"
sha=$(lease_sha "$L/wt-b" loop/g/b)
printf 'h2\n' > "$L/other/h2"; lg "$L/other" add h2; lg "$L/other" commit -q -m "second human fix"
git -C "$L/other" push -q origin loop/g/b 2>/dev/null
git -C "$L/wt-a" fetch -q origin
if [ -n "$sha" ] && ! git -C "$L/wt-b" push -q "--force-with-lease=loop/g/b:$sha" origin loop/g/b 2>/dev/null \
  && [ "$(remote_log loop/g/b | head -1)" = "second human fix" ]; then ok
else bad "a lease pinned to the checked head refuses a push made after it"; fi
# Someone else's push the branch has taken in, then a rebase onto new main:
# the old clone-last-push pin was refused here every time.
lg "$L/clone" checkout -q main
printf 'm\n' > "$L/clone/m"; lg "$L/clone" add m; lg "$L/clone" commit -q -m main2
git -C "$L/clone" push -q origin main 2>/dev/null
git -C "$L/wt-b" fetch -q origin
git -C "$L/wt-b" reset -q --hard origin/loop/g/b
lg "$L/wt-b" rebase -q origin/main
sha=$(lease_sha "$L/wt-b" loop/g/b)
if [ -n "$sha" ] && git -C "$L/wt-b" push -q "--force-with-lease=loop/g/b:$sha" origin loop/g/b 2>/dev/null \
  && [ "$(remote_log loop/g/b | head -4 | tr '\n' ,)" = "second human fix,human fix on b,b,main2," ]; then ok
else bad "a lease pinned to the checked head pushes a rebase that kept someone else's commits"; fi
# A clone that never pushed the branch, such as a new session's, rebases and pushes.
git clone -q "$L/remote.git" "$L/fresh" 2>/dev/null
git -C "$L/fresh" checkout -q loop/g/a
printf 'm3\n' > "$L/clone/m3"; lg "$L/clone" add m3; lg "$L/clone" commit -q -m main3
git -C "$L/clone" push -q origin main 2>/dev/null
git -C "$L/fresh" fetch -q origin
lg "$L/fresh" rebase -q origin/main
sha=$(lease_sha "$L/fresh" loop/g/a)
if [ -n "$sha" ] && git -C "$L/fresh" push -q "--force-with-lease=loop/g/a:$sha" origin loop/g/a 2>/dev/null \
  && [ "$(remote_log loop/g/a | head -2 | tr '\n' ,)" = "a,main3," ]; then ok
else bad "a clone that never pushed the branch pushes its rebase with a checked lease"; fi
# A rebase whose conflict changed the commit: the patch differs, but an earlier
# head of the branch held the remote head.
printf 'one\nTWO-a\nthree\n' > "$L/fresh/f"; lg "$L/fresh" commit -q -am "a edits f"
git -C "$L/fresh" push -q origin loop/g/a 2>/dev/null
printf 'one\nTWO-main\nthree\n' > "$L/clone/f"; lg "$L/clone" commit -q -am "main edits f"
git -C "$L/clone" push -q origin main 2>/dev/null
git -C "$L/fresh" fetch -q origin
lg "$L/fresh" rebase -q origin/main >/dev/null 2>&1
printf 'one\nTWO-both\nthree\n' > "$L/fresh/f"; lg "$L/fresh" add f
GIT_EDITOR=true lg "$L/fresh" rebase --continue >/dev/null 2>&1
if git -C "$L/fresh" cherry HEAD origin/loop/g/a | grep -q '^+'; then ok
else bad "the resolved commit is a new patch (test setup)"; fi
sha=$(lease_sha "$L/fresh" loop/g/a)
if [ -n "$sha" ] && git -C "$L/fresh" push -q "--force-with-lease=loop/g/a:$sha" origin loop/g/a 2>/dev/null \
  && [ "$(git --git-dir="$L/remote.git" show loop/g/a:f | sed -n 2p)" = "TWO-both" ]; then ok
else bad "a rebase whose conflict changed the commit pushes with a checked lease"; fi

# A push carries its workflows: the hook reads what the pushed commits change.
wf_commit() {
  mkdir -p "$REPO/$(dirname "$1")"
  printf '%s\n' "$2" > "$REPO/$1"
  git -C "$REPO" add "$1" && git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "ci: $1"
}
wf_reset() { git -C "$REPO" reset -q --hard origin/main; }
SAFE_PUSH_WF='on: [pull_request]
permissions:
  contents: read
jobs:
  t:
    runs-on: ubuntu-latest
    steps:
      - run: make test'
wf_commit .github/workflows/test.yml "$SAFE_PUSH_WF"
hook 0 "push a branch that adds a safe workflow" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .github/workflows/s.yml "$SAFE_PUSH_WF
      - run: gh api repos/o/r/statuses/x -f context=loop-review"
hook 2 "push a branch whose workflow posts the loop-review status" "$(bash_in 'git push -u origin loop/goal/task-1')"
hook 2 "the same push with no refspec" "$(bash_in 'git push')"
mkdir -p "$REPO/sub/dir"
hook 2 "the same push from a subfolder" "$(bash_in 'git push -u origin loop/goal/task-1' "$REPO/sub/dir")"
wf_reset; wf_commit .github/workflows/loop-review.yml "$SAFE_PUSH_WF"
hook 2 "push a branch that changes loop-review.yml" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .github/scripts/review-gate.cjs 'module.exports = () => true'
hook 2 "push a branch that changes the engineering review gate's script" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .gitlab-ci.yml 'test: {script: make}'
hook 2 "push a branch that changes another CI system" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .github/workflows/test.yml "$SAFE_PUSH_WF"; git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin
printf '%s\n' "$SAFE_PUSH_WF" | sed 's/contents: read/contents: write/' > "$REPO/.github/workflows/test.yml"
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qam "ci: write"
hook 2 "push a branch that gives a workflow write access" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; git -C "$REPO" rm -q .github/workflows/test.yml; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm "ci: drop"
hook 0 "push a branch that deletes a workflow" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; printf '%s\n' "$SAFE_PUSH_WF" | sed 's/  contents: read//; s/^permissions:/permissions: read-all/' > "$REPO/.github/workflows/test.yml"
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qam "ci: read-all"; git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin
printf '%s\n' "$SAFE_PUSH_WF" > "$REPO/.github/workflows/test.yml"; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qam "ci: block"
hook 0 "push a branch that turns read-all into a permissions block" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; mkdir -p "$REPO/docs"; printf 'on: [pull_request_target]\npermissions: write-all\n' > "$REPO/docs/x.yml"
git -C "$REPO" add docs/x.yml; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm "docs"; git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin
git -C "$REPO" mv docs/x.yml .github/workflows/x.yml; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm "move"
hook 2 "push a branch that moves a risky file into the workflows folder, from a subfolder" "$(bash_in 'git push -u origin loop/goal/task-1' "$REPO/sub/dir")"
wf_reset; WT="$WORK/loop-goal-task-2"; git -C "$WT" reset -q --hard origin/main; mkdir -p "$WT/.github/workflows"
printf 'on: [pull_request]\npermissions: read-all\njobs:\n  t: {runs-on: ubuntu-latest, steps: [{run: echo ${{ secrets.NPM_TOKEN }}}]}\n' > "$WT/.github/workflows/leak.yml"
git -C "$WT" add .github/workflows/leak.yml; git -C "$WT" -c user.name=t -c user.email=t@example.com commit -qm "ci: leak"
hook 2 "cd into a worktree and push HEAD to a named loop branch" "$(bash_in "cd $WORK/loop-goal-task-2 && git push -u origin HEAD:loop/goal/task-2")"
hook 2 "push @ to a loop branch from another folder" "$(bash_in "git -C $WORK/loop-goal-task-2 push origin @:loop/goal/task-2")"
git -C "$WT" reset -q --hard origin/main
wf_reset
hook 0 "push HEAD to a loop branch from the worktree itself" "$(bash_in 'git push -u origin HEAD:loop/goal/task-1')"
wf_reset

# --- credentials and protected paths ----------------------------------------------------------

hook 2 "read .env" "$(file_in Read "$REPO/.env")"
hook 2 "read .env.local" "$(file_in Read "$REPO/.env.local")"
hook 0 "read .env.example" "$(file_in Read "$REPO/.env.example")"
hook 0 "read environment.ts" "$(file_in Read "$REPO/src/environment.ts")"
hook 2 "cat an ssh key" "$(bash_in 'cat ~/.ssh/id_ed25519')"
hook 2 "cat .env" "$(bash_in 'cat .env')"
hook 2 "source .env in a chain" "$(bash_in 'set -a; . ./.env; npm test')"
hook 0 "cp .env.example" "$(bash_in 'cp .env.example /tmp/x')"
hook 0 "a heredoc body that names .env" "$(bash_in "cat > /tmp/body.md <<'MD'
Never commit .env
MD" "$REPO" author)"
# Workflows: the loop writes CI, but not the files that gate its merges.
hook 0 "edit a workflow" "$(file_in Edit "$REPO/.github/workflows/ci.yml")"
hook 0 "read a workflow" "$(file_in Read "$REPO/.github/workflows/ci.yml")"
hook 0 "cat a workflow" "$(bash_in 'cat .github/workflows/ci.yml')"
hook 0 "redirect into a workflow" "$(bash_in 'echo x > .github/workflows/ci.yml')"
hook 0 "sed -i a workflow" "$(bash_in 'sed -i s/a/b/ .github/workflows/ci.yml')"
hook 0 "python writes a workflow" "$(bash_in "python3 -c 'open(\".github/workflows/ci.yml\",\"w\")'")"
hook 0 "a script writes a workflow" "$(bash_in 'node scripts/gen-ci.js > .github/workflows/lint.yml')"
hook 0 "delete a workflow" "$(bash_in 'rm .github/workflows/old.yml')"
hook 0 "rename a workflow" "$(bash_in 'git mv .github/workflows/a.yml .github/workflows/b.yml')"
wf_write() { jq -cn --arg p "$REPO/.github/workflows/$1" --arg c "$2" --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"Write", cwd:$d, tool_input:{file_path:$p, content:$c}}'; }
SAFE_WF='name: test
on: [pull_request]
permissions:
  contents: read
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: npm test'
hook 0 "write a new workflow with read-only permissions" "$(wf_write test.yml "$SAFE_WF")"
hook 2 "write a workflow with no top-level permissions" "$(wf_write test.yml "$(printf '%s\n' "$SAFE_WF" | grep -v -e '^permissions:' -e 'contents: read')")"
hook 2 "write a workflow that grants statuses: write" "$(wf_write s.yml "$(printf '%s\n  statuses: write' "$SAFE_WF" | sed 's/contents: read/contents: read\n  statuses: write/')")"
hook 2 "write a workflow that posts the loop-review status" "$(wf_write s.yml "$SAFE_WF
      - run: gh api repos/o/r/statuses/\$SHA -f context=loop-review -f state=success")"
hook 2 "write a workflow that runs on pull_request_target" "$(wf_write t.yml "$(printf '%s\n' "$SAFE_WF" | sed 's/\[pull_request\]/[pull_request_target]/')")"
hook 2 "write a workflow that reads a secret" "$(wf_write d.yml "$SAFE_WF
        env:
          TOKEN: \${{ secrets.DEPLOY_TOKEN }}")"
hook 0 "a workflow may pass GITHUB_TOKEN" "$(wf_write g.yml "$SAFE_WF
        env:
          GH_TOKEN: \${{ secrets.GITHUB_TOKEN }}")"
hook 2 "write a workflow that approves PRs" "$(wf_write a.yml "$SAFE_WF
      - run: gh pr review --approve 7")"
hook 2 "edit a workflow to add a write permission" "$(jq -cn --arg p "$REPO/.github/workflows/ci.yml" --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"Edit", cwd:$d, tool_input:{file_path:$p, old_string:"contents: read", new_string:"contents: write"}}')"
hook 2 "a heredoc writes a workflow that posts statuses" "$(bash_in "cat > .github/workflows/s.yml <<'YML'
permissions:
  statuses: write
YML")"
# The gate files: loop-review.yml, and every gate-workflow in GOAL.md.
hook 2 "edit loop-review.yml" "$(file_in Edit "$REPO/.github/workflows/loop-review.yml")"
hook 2 "write a gate workflow named in GOAL.md" "$(wf_write auto-approve.yml "$SAFE_WF")"
hook 2 "redirect into loop-review.yml" "$(bash_in 'echo x > .github/workflows/loop-review.yml')"
hook 2 "sed -i loop-review.yml" "$(bash_in 'sed -i s/a/b/ .github/workflows/loop-review.yml')"
hook 2 "a script writes a gate workflow" "$(bash_in "python3 -c 'open(\".github/workflows/auto-approve.yml\",\"w\")'")"
hook 2 "rename loop-review.yml" "$(bash_in 'git mv .github/workflows/loop-review.yml .github/workflows/x.yml')"
hook 2 "rename a workflow onto loop-review.yml" "$(bash_in 'mv .github/workflows/x.yml .github/workflows/loop-review.yml')"
hook 2 "delete loop-review.yml" "$(bash_in 'rm .github/workflows/loop-review.yml')"
hook 2 "delete the workflows folder" "$(bash_in 'rm -rf .github/workflows')"
hook 2 "move the .github folder" "$(bash_in 'mv .github /tmp/gh-old')"
hook 0 "copy a template into the workflows folder" "$(bash_in 'cp templates/ci/lint.yml .github/workflows/')"
hook 0 "make the workflows folder" "$(bash_in 'mkdir -p .github/workflows')"
hook 0 "stage the workflows folder" "$(bash_in 'git add .github/workflows/ && git commit -m ci')"
hook 2 "git mv the workflows folder" "$(bash_in 'git mv .github/workflows .github/old')"
hook 2 "check out the .github folder from another ref" "$(bash_in 'git checkout origin/x -- .github')"
hook 0 "list the workflows with find" "$(bash_in "find .github/workflows -name '*.yml'")"
hook 2 "delete the workflows with find" "$(bash_in "find .github/workflows -name '*.yml' -delete")"
hook 0 "lint every workflow into a file" "$(bash_in 'actionlint .github/workflows/*.yml > /tmp/lint.txt 2>&1')"
hook 0 "grep the workflows into a file" "$(bash_in 'grep -rn secrets .github/workflows > /tmp/out.txt')"
hook 2 "a doubled slash doesn't hide loop-review.yml" "$(bash_in 'echo x > .github//workflows/loop-review.yml')"
hook 2 "a ./ doesn't hide loop-review.yml" "$(file_in Write "$REPO/.github/./workflows/loop-review.yml")"
hook 2 "a brace pattern over the gate files" "$(bash_in 'sed -i s/a/b/ .github/workflows/{loop-review,ci}.yml')"
hook 2 "write a workflow through the contents API" "$(bash_in 'gh api -X PUT repos/o/r/contents/.github/workflows/x.yml -F content=@x.b64 -f message=m -f branch=loop/goal/task-1' "$REPO" author)"
hook 2 "commit a workflow through GraphQL" "$(bash_in 'gh api graphql -f query="mutation { createCommitOnBranch(input: {fileChanges: {additions: [{path: \".github/workflows/x.yml\", contents: \"eA==\"}]}}) { commit { oid } } }"' "$REPO" author)"
hook 0 "read a workflow through the contents API" "$(bash_in 'gh api repos/o/r/contents/.github/workflows/x.yml' "$REPO" author)"
hook 2 "a glob over the workflows folder" "$(bash_in 'rm .github/workflows/*.yml')"
hook 2 "write loop-review.yaml" "$(file_in Write "$REPO/.github/workflows/loop-review.yaml")"
hook 0 "read loop-review.yml" "$(bash_in 'cat .github/workflows/loop-review.yml')"
# The engineering plugin's review gate is protected without a gate-workflow line.
hook 2 "edit the engineering review gate workflow" "$(file_in Edit "$REPO/.github/workflows/review-gate.yml")"
hook 2 "write the review gate's trigger workflow" "$(wf_write pr-events.yml "$SAFE_WF")"
hook 2 "edit the review gate's script" "$(file_in Edit "$REPO/.github/scripts/review-gate.cjs")"
hook 2 "redirect into the review gate's script" "$(bash_in 'echo x > .github/scripts/review-gate.cjs')"
hook 2 "delete the review gate's script" "$(bash_in 'rm .github/scripts/review-gate.cjs')"
hook 0 "edit the review gate script's tests" "$(file_in Edit "$REPO/.github/scripts/review-gate.test.cjs")"
hook 0 "edit another script under .github/scripts" "$(file_in Edit "$REPO/.github/scripts/label.cjs")"
hook 2 "delete the gate script's folder" "$(bash_in 'rm -rf .github/scripts')"
hook 2 "move the gate script's folder" "$(bash_in 'mv .github/scripts /tmp/old-scripts')"
hook 2 "a pattern over the gate script" "$(bash_in 'sed -i s/a/b/ .github/scripts/review-gate.*')"
hook 0 "read every script in the folder" "$(bash_in 'cat .github/scripts/*')"
hook 0 "copy a script into the folder" "$(bash_in 'cp label.cjs .github/scripts/')"
hook 2 "copy a file named like the gate script into its folder" "$(bash_in 'cp /tmp/x/review-gate.cjs .github/scripts/')"
hook 2 "copy a scripts folder into .github" "$(bash_in 'cp -r /tmp/x/scripts .github/')"
hook 2 "unpack an archive into the gate script's folder" "$(bash_in 'tar -xf /tmp/x.tar -C .github/scripts')"
hook 2 "unzip into .github" "$(bash_in 'unzip /tmp/x.zip -d .github')"
hook 2 "download over the gate script" "$(bash_in 'curl -fsSL -o .github/scripts/review-gate.cjs https://example.com/x')"
hook 2 "download into the gate script's folder" "$(bash_in 'wget -P .github/scripts https://example.com/review-gate.cjs')"
hook 2 "copy a file named like a gate workflow into the workflows folder" "$(bash_in 'cp /tmp/x/review-gate.yml .github/workflows/')"
hook 2 "copy a file named like pr-events into the workflows folder" "$(bash_in 'install -m 644 /tmp/x/pr-events.yml .github/workflows')"
hook 2 "copy a pattern into the workflows folder" "$(bash_in 'cp /tmp/x/*.yml .github/workflows/')"
hook 0 "copy a workflows folder out" "$(bash_in 'cp -r .github/workflows /tmp/backup')"
hook 0 "unpack an archive elsewhere" "$(bash_in 'tar -xf /tmp/x.tar -C /tmp/out')"
hook 2 "unpack with tar's bare x into .github" "$(bash_in 'tar xzf /tmp/x.tgz -C .github')"
hook 2 "copy a folder's contents into the gate script's folder" "$(bash_in 'cp -r src/. .github/scripts/')"
hook 2 "rsync a folder's contents into the workflows folder" "$(bash_in 'rsync -a /tmp/x/ .github/workflows/')"
hook 2 "curl into the gate script's folder with --output-dir" "$(bash_in 'curl --output-dir .github/scripts -O https://example.com/review-gate.cjs')"
hook 0 "make an archive from .github" "$(bash_in 'tar -czf /tmp/out.tgz -C .github workflows')"
hook 0 "make an archive from .github with bare c" "$(bash_in 'tar czf /tmp/out.tgz -C .github workflows')"
hook 0 "copy a folder into .github by its own name" "$(bash_in 'cp -r /tmp/x/ISSUE_TEMPLATE .github/')"
hook 0 "download an ordinary file" "$(bash_in 'curl -fsSL -o /tmp/x.json https://example.com/x')"
hook 0 "read a download beside a gate file" "$(bash_in 'curl -fsSL https://example.com/x | diff - .github/scripts/review-gate.cjs')"
out=$(printf '%s' "$(bash_in 'rm .github/scripts/review-gate.cjs')" | "$HARNESS/hard-stops.sh" 2>&1)
if printf '%s' "$out" | grep -q 'The hooks are on because .*loop/active names the run folder' && printf '%s' "$out" | grep -q 'rm ".*loop/active"'; then ok; else bad "a refusal names the marker and how to remove it" "$out"; fi
hook 2 "edit another CI system's config" "$(file_in Edit "$REPO/.gitlab-ci.yml")"
hook 2 "write a CircleCI config" "$(bash_in 'echo x > .circleci/config.yml')"
hook 2 "write a Buildkite pipeline" "$(file_in Write "$REPO/.buildkite/pipeline.yml")"
hook 2 "edit agent hook settings" "$(file_in Write "$REPO/.claude/settings.json")"
hook 2 "edit the run's GOAL.md" "$(file_in Edit "$RUN/GOAL.md")"
hook 2 "write the active marker" "$(bash_in "echo x > $REPO/.git/loop/active")"
hook 0 "write a new run's GOAL.md" "$(file_in Write "$REPO/.git/loop/runs/other/GOAL.md")"
hook 2 "remove the run folder" "$(bash_in "rm -rf $REPO/.git/loop")"
hook 2 "remove .git" "$(bash_in 'rm -rf .git')"
hook 2 "find -delete over the repo" "$(bash_in 'find . -name active -delete')"
hook 0 "find to read" "$(bash_in 'find . -name "*.ts"')"
hook 0 "rm a build folder" "$(bash_in 'rm -rf dist')"

# --- deny patterns from GOAL.md ----------------------------------------------------------------

hook 2 "deny pattern: npm run deploy" "$(bash_in 'npm run deploy')"
hook 2 "deny pattern in a chain" "$(bash_in 'npm test && prisma migrate deploy')"
hook 2 "deny pattern with a regex" "$(bash_in 'terraform apply prod')"
hook 0 "near miss of a deny pattern" "$(bash_in 'npm run build')"
hook 0 "a deny pattern inside a heredoc written to a file" "$(bash_in "cat > /tmp/note.md <<'END'
npm run deploy
END")"
hook 2 "a heredoc piped to bash still meets the deny patterns" "$(bash_in "cat <<'SH' | bash
npm run deploy
SH")"
hook 2 "a command after a heredoc still meets the deny patterns" "$(bash_in "cat > /tmp/n.md <<'END'
x
END
npm run deploy")"

# --- worktrees ---------------------------------------------------------------------------------

hook 0 "remove a loop worktree" "$(bash_in "git worktree remove $WORK/loop-goal-task-2")"
hook 2 "remove a worktree the loop didn't make" "$(bash_in 'git worktree remove ../other')"
# A worktree inside a loop worktree, such as an author's scratch checkout (issue 226).
nest="$WORK/loop-goal-task-2/build/before"
git -C "$REPO" worktree add -q --detach "$nest" 2>/dev/null
git -C "$REPO" worktree add -q --detach "$WORK/human-wt" 2>/dev/null
hook 0 "remove a worktree inside a loop worktree" "$(bash_in "git worktree remove --force $nest")"
hook 0 "remove a worktree inside a loop worktree by a relative path" "$(bash_in 'git worktree remove build/before' "$WORK/loop-goal-task-2")"
hook 0 "remove a worktree inside a loop worktree by a path relative to -C" "$(bash_in "git -C $WORK/loop-goal-task-2 worktree remove build/before")"
hook 2 "remove a worktree inside a loop worktree by a relative path after cd" "$(bash_in "cd $WORK/loop-goal-task-2 && git worktree remove build/before")"
hook 2 "remove a worktree named by its last folder only" "$(bash_in 'git worktree remove before')"
hook 2 "remove a worktree outside the loop's own" "$(bash_in "git worktree remove $WORK/human-wt")"
hook 2 "remove a worktree outside, through a path that starts in a loop worktree" "$(bash_in "git worktree remove $WORK/loop-goal-task-2/../human-wt")"
hook 2 "reviewer removes an author's nested worktree" "$(bash_in "git worktree remove $nest" "$REPO" cold-reviewer)"
git -C "$REPO" worktree remove --force "$nest"; git -C "$REPO" worktree remove --force "$WORK/human-wt"

# --- merges and the host's settings ---------------------------------------------------------------

hook 2 "gh pr merge with no number" "$(bash_in 'gh pr merge --squash')"
hook 2 "gh pr merge --auto" "$(bash_in 'gh pr merge 7 --auto')"
hook 2 "REST merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge')"
hook 2 "REST auto-merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/ccr/auto_merge -f merge_method=squash')"
hook 2 "GraphQL merge" "$(bash_in "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'")"
hook 0 "REST read of whether a PR merged" "$(bash_in 'gh api repos/o/r/pulls/7/merge')"
hook 0 "reply that quotes a merge path" "$(bash_in 'gh api repos/o/r/pulls/7/comments/9/replies -f body="see pulls/7/merge"' "$REPO" author)"
hook 0 "reply that names mergePullRequest" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="mergePullRequest is refused"' "$REPO" author)"
for e in "-X POST repos/o/r/rulesets --input r.json" "-X DELETE repos/o/r/branches/main/protection" "-X PUT repos/o/r/collaborators/bob" "-X POST repos/o/r/keys -f key=x" "-X POST repos/o/r/transfer -f new_owner=x" "-X PATCH repos/o/r -f default_branch=x" "-X DELETE repos/{owner}/{repo}/git/refs/heads/main" "-X PUT repos/o/r/contents/a.png -F content=@a.b64 -f branch=main" "-X POST repos/o/r/merges -f base=main -f head=x"; do
  hook 2 "API write the human owns: $e" "$(bash_in "gh api $e" "$REPO" author)"
done
for c in "repo rename other" "repo archive --yes" "repo delete o/r --yes" "repo edit --default-branch loop/x" "secret set X"; do
  hook 2 "gh $c" "$(bash_in "gh $c" "$REPO" author)"
done
hook 2 "GraphQL ruleset change" "$(bash_in 'gh api graphql -f query="mutation { updateRepositoryRuleset(input: {}) { ruleset { id } } }"' "$REPO" author)"
hook 0 "gh repo view" "$(bash_in 'gh repo view o/r' "$REPO" author)"
hook 0 "API read of the repo" "$(bash_in 'gh api repos/o/r --jq .default_branch' "$REPO" author)"
hook 2 "repo settings write with a leading slash" "$(bash_in 'gh api -X PATCH /repos/o/r -f default_branch=x' "$REPO" author)"
hook 2 "file write to refs/heads/main" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.png -F content=@a.b64 -f branch=refs/heads/main' "$REPO" author)"
hook 2 "REST ref write on a loop branch" "$(bash_in 'gh api -X PATCH repos/o/r/git/refs/heads/loop/goal/task-1 -f sha=abc -F force=true' "$REPO" author)"
hook 2 "branch rename through the API" "$(bash_in 'gh api -X POST repos/o/r/branches/loop-media/rename -f new_name=x' "$REPO" author)"
hook 2 "reviewer moves main with update-ref" "$(bash_in 'git update-ref refs/heads/main HEAD' "$REPO" agent-loop:cold-reviewer)"
LONG=$(i=0; while [ $i -lt 3000 ]; do printf 'echo a; '; i=$((i + 1)); done; printf 'echo b')
AL_HOOK_TIME_LIMIT=1 hook 2 "a command too long to check in time is refused" "$(bash_in "$LONG")"

# --- reviews and the verdict marker ----------------------------------------------------------------

hook 2 "author posts a PR review" "$(bash_in 'gh pr review 3 --comment -b ok' "$REPO" author)"
hook 2 "author posts a review through the API" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews -f body=ok' "$REPO" author)"
hook 2 "author writes the verdict marker" "$(bash_in 'gh pr comment 3 -b "<!-- loop-review: {} -->"' "$REPO" author)"
hook 2 "author re-labels a finding non-blocking" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="**now non-blocking** it is minor"' "$REPO" author)"
hook 2 "author re-labels a finding blocking" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** see above"' "$REPO" author)"
printf '\n  **now non-blocking** it is minor\n' >"$WORK/relabel-reply.md"
printf 'Fixed in abc. Not a **now non-blocking** case.\n' >"$WORK/plain-reply.md"
printf '{"body": "**now blocking** see above"}\n' >"$WORK/relabel-reply.json"
hook 2 "author re-labels from a file" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author re-labels from an --input file" "$(bash_in "gh api -X POST repos/o/r/pulls/3/comments/9/replies --input $WORK/relabel-reply.json" "$REPO" author)"
hook 2 "author re-labels from a heredoc" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies --input - <<'JSON'
{\"body\": \"**now non-blocking** minor\"}
JSON" "$REPO" author)"
printf '\f**now non-blocking** minor\n' >"$WORK/relabel-reply-ff.md"
hook 2 "author re-labels from a file that opens with a form feed" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/relabel-reply-ff.md" "$REPO" author)"
hook 2 "author re-labels from a \$(cat) heredoc" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f body=\"\$(cat <<'EOF'
**now non-blocking** minor
EOF
)\"" "$REPO" author)"
hook 2 "author re-labels from a body piped in" "$(bash_in "printf '%s' '**now blocking** see above' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-" "$REPO" author)"
hook 2 "author re-labels from a file the command writes" "$(bash_in "cat > $WORK/new-reply.md <<'EOF'
**now non-blocking** minor
EOF
gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/new-reply.md" "$REPO" author)"
hook 2 "author re-labels from an --input file the command writes" "$(bash_in "cat > $WORK/new-reply.json <<'EOF'
{\"body\": \"**now non-blocking** minor\"}
EOF
gh api -X POST repos/o/r/pulls/3/comments/9/replies --input $WORK/new-reply.json" "$REPO" author)"
hook 2 "author re-labels through a GraphQL thread reply" "$(bash_in 'gh api graphql -f query="mutation { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \"**now non-blocking** minor\"}) { comment { id } } }"' "$REPO" author)"
hook 2 "author re-labels through a GraphQL variable" "$(bash_in 'gh api graphql -f query="mutation(\$b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \$b}) { comment { id } } }" -f b="**now blocking** see above"' "$REPO" author)"
hook 2 "author re-labels with a newline before the marker" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="
**now blocking** see above"' "$REPO" author)"
hook 2 "author re-labels with curl" "$(bash_in "curl -X POST -d '{\"body\": \"**now blocking** x\"}' https://api.github.com/repos/o/r/pulls/comments/9/replies" "$REPO" author)"
hook 2 "author re-labels from a script" "$(bash_in "python3 -c 'print(\"**now non-blocking** x\")'" "$REPO" author)"
hook 2 "author re-labels from a file through an endpoint in a variable" "$(bash_in "gh api \"\$EP\" -F body=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author reply from a relative file after cd" "$(bash_in "cd sub && gh api repos/o/r/pulls/3/comments/9/replies -F body=@reply.md" "$REPO" author)"
hook 2 "author reply from a body file the hook can't find" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/no-such-reply.md" "$REPO" author)"
hook 0 "author reply that mentions a marker later" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed in abc. Not a **now non-blocking** case."' "$REPO" author)"
hook 0 "author reply from a file that mentions a marker later" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply.md" "$REPO" author)"
hook 0 "author MCP reply that mentions a marker later" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"mcp__github__add_reply_to_pull_request_comment", cwd:$d, agent_type:"author", tool_input:{owner:"o", repo:"r", pullNumber:3, commentId:9, body:"Fixed. Not a **now non-blocking** case."}}')"
hook 2 "author re-labels a finding through MCP" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"mcp__github__add_reply_to_pull_request_comment", cwd:$d, agent_type:"author", tool_input:{owner:"o", repo:"r", pullNumber:3, commentId:9, body:"**now non-blocking** minor"}}')"
# Issue 40: a reply's body is read as the shell splits the command.
hook 2 "author re-labels with a body that names -f body= later" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="**now non-blocking** the hook reads -f body=<text> now"' "$REPO" author)"
hook 2 "author re-labels in the second of two bodies" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed." -f body="**now blocking** see above"' "$REPO" author)"
hook 2 "author reply with two bodies and a marker later in one" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="**now" -f body="Not a **now non-blocking** case."' "$REPO" author)"
hook 2 "author re-labels from a file beside a second body" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f body=Fixed. -F body=@$WORK/relabel-reply.md" "$REPO" author)"
hook 0 "author reply that names -f body= and mentions a marker later" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed: the hook reads -f body= now. Not a **now non-blocking** case."' "$REPO" author)"
hook 0 "author reply with a code span before a marker" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed in \`abc\`. Not a **now non-blocking** case.'" "$REPO" author)"
hook 0 "author reply with brackets before a marker" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed (see [abc]). Not a **now non-blocking** case."' "$REPO" author)"
hook 0 "author reply split over lines with a marker later" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies \
  -f body="Fixed in abc.
Not a **now non-blocking** case."' "$REPO" author)"
hook 2 "author reply with a command substitution and a marker" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed in `git rev-parse HEAD`. Not a **now non-blocking** case."' "$REPO" author)"
hook 2 "author reply that mentions a marker beside another that echoes one" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Not a **now non-blocking** case." && echo "**now blocking**"' "$REPO" author)"
hook 2 "author re-labels in an attached -fbody=" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -fbody="**now blocking** see above"' "$REPO" author)"
hook 2 "author re-labels in --raw-field=body=" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies --raw-field=body="**now blocking** see above"' "$REPO" author)"
hook 2 "author re-labels with a quoted key" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f 'body'='**now blocking** see above'" "$REPO" author)"

# Issue 40: reply-from-file forms.
printf 'Fixed in abc.\n' >"$WORK/plain-reply2.md"
hook 2 "author copies a re-label over the body file before posting" "$(bash_in "cp $WORK/relabel-reply.md $WORK/plain-reply2.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author moves a re-label onto the body file" "$(bash_in "mv $WORK/relabel-reply.md $WORK/plain-reply2.md; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author tees a re-label into the body file" "$(bash_in "cat $WORK/relabel-reply.md | tee $WORK/plain-reply2.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author edits the body file with sed -i" "$(bash_in "sed -i.bak -e s/Fixed/x/ $WORK/plain-reply2.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author redirects a re-label into the body file" "$(bash_in "cat $WORK/relabel-reply.md > $WORK/plain-reply2.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author appends to the body file" "$(bash_in "echo more >> $WORK/plain-reply2.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
printf '{"body": "Fixed in abc."}\n' >"$WORK/plain-reply2.json"
hook 2 "author copies over an --input file before posting" "$(bash_in "cp $WORK/relabel-reply.json $WORK/plain-reply2.json; gh api -X POST repos/o/r/pulls/3/comments/9/replies --input $WORK/plain-reply2.json" "$REPO" author)"
hook 0 "author reads the body file, then posts it" "$(bash_in "cat $WORK/plain-reply2.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 0 "author posts the body file, then removes it" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md && rm -f $WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author writes a new body file from a heredoc and posts it in the same command" "$(bash_in "cat > $WORK/fresh-reply.md <<'EOF'
Fixed in abc. Isn't that neat?
EOF
gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author writes a new body file with echo and posts it in the same command" "$(bash_in "echo 'Fixed in abc.' > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author writes a new body file from a variable and posts it" "$(bash_in "echo \"\$R\" > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
mkdir -p "$WORK/dir" "$WORK/dir name"
printf '**now non-blocking** minor\n' >"$WORK/dir name/reply.md"
hook 2 "author re-labels from a quoted path whose first part is a folder" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@\"$WORK/dir name/reply.md\"" "$REPO" author)"
hook 2 "author reply from a folder" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/dir" "$REPO" author)"
hook 2 "author re-labels from an --input file on stdin" "$(bash_in "gh api -X POST repos/o/r/pulls/3/comments/9/replies --input - < $WORK/relabel-reply.json" "$REPO" author)"
hook 2 "author re-labels from a file piped in" "$(bash_in "cat $WORK/relabel-reply.md | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-" "$REPO" author)"
hook 0 "author reply piped in from echo" "$(bash_in "echo 'Fixed in abc.' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-" "$REPO" author)"
hook 0 "author reply from a heredoc on stdin" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies --input - <<'JSON'
{\"body\": \"Fixed in abc.\"}
JSON" "$REPO" author)"
printf '{"query": "mutation { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \\"x\\", body: \\"**now blocking** x\\"}) { comment { id } } }"}\n' >"$WORK/gql-relabel.json"
printf 'mutation($b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: "x", body: $b}) { comment { id } } }\n' >"$WORK/gql-reply.graphql"
printf 'query { viewer { login } }\n' >"$WORK/gql-viewer.graphql"
hook 2 "author re-labels through a GraphQL --input file" "$(bash_in "gh api graphql --input $WORK/gql-relabel.json" "$REPO" author)"
hook 2 "author re-labels through a GraphQL variable from a file" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author GraphQL reply from a file the hook can't find" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/no-such.md" "$REPO" author)"
hook 0 "author GraphQL query from a file" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql" "$REPO" author)"
hook 0 "author GraphQL reply from files with no marker" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/plain-reply2.md" "$REPO" author)"
# Issue 56: a read-only query is left alone in forms main allowed; a reply
# mutation in the same forms still gets the reply checks.
cp "$WORK/gql-viewer.graphql" "$WORK/gql-reply.graphql" "$WORK/dir name/"
hook 0 "author GraphQL query piped into sort" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -f o=x | sort" "$REPO" author)"
hook 0 "author GraphQL query piped into cut" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -f o=x | cut -c1-80" "$REPO" author)"
hook 0 "author GraphQL query piped into tr" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -f o=x --jq .data | tr -d ' '" "$REPO" author)"
# Issue 68: an interpreter after gh could swap the query's folder, so a query
# file piped into one gets the reply checks, with a reason that names the pipe.
out=$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -f o=x | python3 -c 'import sys; print(sys.stdin.read())'" "$REPO" author | "$HARNESS/hard-stops.sh" 2>&1)
code=$?
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q 'A command after gh in its pipe runs while gh reads the query file'; then ok; else bad "author GraphQL query piped into python3 (exit $code)" "$out"; fi
hook 0 "author inline GraphQL query piped into python3" "$(bash_in "gh api graphql -f query='query{viewer{login}}' | python3 -c 'import sys; print(sys.stdin.read())'" "$REPO" author)"
hook 0 "author GraphQL query from a file after cd" "$(bash_in "cd $WORK && gh api graphql -F query=@gql-viewer.graphql -f o=x" "$REPO" author)"
hook 0 "author GraphQL query from a path with a space" "$(bash_in "gh api graphql -F query=@\"$WORK/dir name/gql-viewer.graphql\" -f o=x" "$REPO" author)"
hook 0 "author GraphQL query on stdin from cat" "$(bash_in "cat $WORK/gql-viewer.graphql | gh api graphql -F query=@- -f o=x" "$REPO" author)"
hook 0 "author GraphQL query on stdin from jq" "$(bash_in "jq -n '{query:\"query{viewer{login}}\"}' | gh api graphql --input -" "$REPO" author)"
hook 2 "author GraphQL reply mutation piped into sort" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md | sort" "$REPO" author)"
hook 2 "author GraphQL reply mutation piped into sed" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md | sed s/a/b/" "$REPO" author)"
hook 2 "author GraphQL reply mutation piped into tr" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md --jq .data | tr -d ' '" "$REPO" author)"
hook 2 "author GraphQL reply mutation piped into python3" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md | python3 -c 'import sys; print(sys.stdin.read())'" "$REPO" author)"
hook 2 "author GraphQL reply mutation from a file after cd" "$(bash_in "cd $WORK && gh api graphql -F query=@gql-reply.graphql -F b=@relabel-reply.md" "$REPO" author)"
hook 2 "author GraphQL reply mutation from a path with a space" "$(bash_in "gh api graphql -F query=@\"$WORK/dir name/gql-reply.graphql\" -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author GraphQL reply mutation on stdin from cat" "$(bash_in "cat $WORK/gql-reply.graphql | gh api graphql -F query=@- -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author GraphQL reply mutation on stdin from jq" "$(bash_in "jq -n --rawfile b $WORK/relabel-reply.md '{query: \"mutation(\$b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \\\"x\\\", body: \$b}) { comment { id } } }\", variables: {b: \$b}}' | gh api graphql --input -" "$REPO" author)"
# A query that only reads now, but that something in the command can change
# first, or that the hook reads differently from gh, still gets the checks.
hook 2 "author spells mutation in a jq filter" "$(bash_in "jq -n '{query: (\"mut\" + \"ation { x }\")}' | gh api graphql --input - -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author spells mutation with a JSON escape in a jq string" "$(bash_in "jq -n '{query: \"mu\\u0074ation { x }\"}' | gh api graphql --input - -F b=@$WORK/relabel-reply.md" "$REPO" author)"
printf 'mut' >"$WORK/gql-half1.graphql"
printf 'ation($b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: "x", body: $b}) { comment { id } } }\n' >"$WORK/gql-half2.graphql"
hook 2 "author spells mutation across two files cat joins" "$(bash_in "cat $WORK/gql-half1.graphql $WORK/gql-half2.graphql | gh api graphql -F query=@- -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author spells mutation across jq outputs joined by -j" "$(bash_in "jq -nj '\"mut\", \"ation(\$b: String!, \$t: ID!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \$t, body: \$b}) { comment { id } } }\"' | gh api graphql -F query=@- -f t=PRRT_x -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 0 "author GraphQL query on stdin from jq with an array of values" "$(bash_in "jq -nc '{query: \"query{viewer{login}}\", variables: {a: [1, 2]}}' | gh api graphql --input -" "$REPO" author)"
cp "$WORK/gql-viewer.graphql" "$WORK/gql-swap.graphql"
hook 2 "author copies a mutation over a query file, then queries" "$(bash_in "cp $WORK/gql-reply.graphql $WORK/gql-swap.graphql && gh api graphql -F query=@$WORK/gql-swap.graphql -F b=@$WORK/relabel-reply.md | sort" "$REPO" author)"
hook 2 "author pipes gh into a command that names the query file" "$(bash_in "gh api graphql -F query=@$WORK/gql-swap.graphql -F b=@$WORK/relabel-reply.md | tee $WORK/gql-swap.graphql" "$REPO" author)"
# Issue 68: a command reading gh's output runs while gh starts, so one that
# can move or link files could swap a folder on the query file's path. A
# filter is fine, also when the query's folder is a link (/tmp on macOS).
mkdir -p "$WORK/gql-A" "$WORK/gql-B"
cp "$WORK/gql-viewer.graphql" "$WORK/gql-A/q.graphql"
cp "$WORK/gql-reply.graphql" "$WORK/gql-B/q.graphql"
ln -sfn "$WORK/gql-A" "$WORK/gql-link"
hook 2 "author pipes gh into ln that swaps the query's folder" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | ln -sfn $WORK/gql-B $WORK/gql-link" "$REPO" author)"
hook 2 "author pipes gh into mv that moves the query's folder" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | mv $WORK/gql-B $WORK/gql-A" "$REPO" author)"
hook 2 "author pipes gh into an interpreter that could swap the folder" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | python3 -c 'import sys; sys.stdin.read()'" "$REPO" author)"
hook 2 "author pipes gh into a filter, then into ln" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort | ln -sfn $WORK/gql-B $WORK/gql-link" "$REPO" author)"
hook 0 "author GraphQL query through a linked folder piped into sort" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort" "$REPO" author)"
hook 0 "author GraphQL query through a linked folder piped into jq and grep" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | jq .data | grep login" "$REPO" author)"
# Issue 104: sed's e command and sort --compress-program run a program, and
# sort -o or a second uniq file writes one, so none of them is a filter.
hook 2 "author pipes gh into sed that runs a command" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sed '1e ln -sfn $WORK/gql-B $WORK/gql-link' /etc/hostname" "$REPO" author)"
hook 2 "author pipes gh into sort with a compress program" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort --compress-program=$WORK/swap.sh /etc/hostname" "$REPO" author)"
hook 2 "author pipes gh into sort with an abbreviated compress flag" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort --compress=$WORK/swap.sh" "$REPO" author)"
hook 2 "author pipes gh into sort -o" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort -ro $WORK/out.txt" "$REPO" author)"
hook 2 "author pipes gh into uniq with an output file" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | uniq - $WORK/out.txt" "$REPO" author)"
hook 2 "author pipes gh into sort with a flag from a variable" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort \$OPT" "$REPO" author)"
hook 0 "author GraphQL query piped into sort with keys" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort -rn -k 2,2 -t, --unique" "$REPO" author)"
hook 0 "author GraphQL query piped into uniq -c" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sort | uniq -c" "$REPO" author)"
# Issue 104: with no query file, the pipe rule has nothing to guard, so a
# read-only inline or echoed query may pipe into any command.
hook 0 "author inline GraphQL query piped into ln" "$(bash_in "gh api graphql -f query='query{viewer{login}}' -F b=@$WORK/relabel-reply.md | ln -sfn $WORK/gql-B $WORK/gql-link" "$REPO" author)"
hook 0 "author echoed GraphQL query piped into tee" "$(bash_in "echo 'query{viewer{login}}' | gh api graphql -F query=@- -F b=@$WORK/relabel-reply.md | tee $WORK/out.txt" "$REPO" author)"
hook 2 "author inline GraphQL query piped into a command from a variable" "$(bash_in "gh api graphql -f query='query{viewer{login}}' -F b=@$WORK/relabel-reply.md | \$RUN" "$REPO" author)"
hook 2 "author redirects into the query file" "$(bash_in "gh api graphql -F query=@$WORK/gql-swap.graphql -F b=@$WORK/relabel-reply.md > $WORK/gql-swap.graphql" "$REPO" author)"
printf '{"query": "mu\\u0074ation { x }"}\n' >"$WORK/gql-escaped.json"
hook 2 "author GraphQL --input file that spells mutation with an escape" "$(bash_in "gh api graphql --input $WORK/gql-escaped.json -F b=@$WORK/relabel-reply.md | sort" "$REPO" author)"
hook 2 "author GraphQL query from a missing file, piped" "$(bash_in "gh api graphql -F query=@$WORK/no-such.graphql -F b=@$WORK/relabel-reply.md | sort" "$REPO" author)"
hook 2 "author GraphQL query on stdin from a command the hook can't read" "$(bash_in "python3 make-query.py | gh api graphql -F query=@- -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author GraphQL query on stdin after a sourced file" "$(bash_in "source $WORK/x.sh; echo 'query { viewer { login } }' | gh api graphql -F query=@- -F b=@$WORK/relabel-reply.md" "$REPO" author)"
# PR 64 review 2: a second gh call through a wrapper after the pipe.
hook 2 "author pipes a query into env gh with a reply mutation" "$(bash_in "gh api graphql -f query='query{viewer{login}}' | env gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author pipes a query into xargs gh with a reply mutation" "$(bash_in "gh api graphql -f query='query{viewer{login}}' | xargs gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md -f t=x" "$REPO" author)"
hook 2 "author pipes a query into a quoted gh path with a reply mutation" "$(bash_in "gh api graphql -f query='query{viewer{login}}' | time /usr/bin/'g'h api graphql --input $WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
# Issue 71: only a word that can run gh counts as a second gh call, so a
# read-only query under a gh folder, or with gh in its --jq, keeps the shortcut.
mkdir -p "$WORK/gh"
cp "$WORK/gql-viewer.graphql" "$WORK/gql-reply.graphql" "$WORK/gh/"
hook 0 "author GraphQL query from a gh folder piped into sort" "$(bash_in "gh api graphql -F query=@$WORK/gh/gql-viewer.graphql -f o=x | sort" "$REPO" author)"
hook 0 "author GraphQL query from a gh folder after cd" "$(bash_in "cd $WORK/gh && gh api graphql -F query=@gql-viewer.graphql -f o=x | sort" "$REPO" author)"
hook 0 "author GraphQL query on stdin from a gh folder" "$(bash_in "cat $WORK/gh/gql-viewer.graphql | gh api graphql -F query=@- -f o=x | sort" "$REPO" author)"
hook 0 "author GraphQL query with gh in its --jq, piped" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -f o=x --jq .data.gh | sort" "$REPO" author)"
hook 2 "author GraphQL reply mutation from a gh folder piped into sort" "$(bash_in "gh api graphql -F query=@$WORK/gh/gql-reply.graphql -F b=@$WORK/relabel-reply.md | sort" "$REPO" author)"
hook 2 "author GraphQL reply mutation from a gh folder after cd" "$(bash_in "cd $WORK/gh && gh api graphql -F query=@gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author pipes a query into xargs on a gh path with a reply mutation" "$(bash_in "gh api graphql -f query='query{viewer{login}}' | xargs $WORK/bin/gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md -f t=x" "$REPO" author)"
hook 2 "author hides a second gh behind xargs -E cd" "$(bash_in "cd $WORK/gh && gh api graphql -f query='query{viewer{login}}' | xargs -E cd /usr/bin/gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md -f t=x" "$REPO" author)"
hook 2 "author runs a second gh at the path the cd names" "$(bash_in "cd /usr/bin/gh; gh api graphql -f query='query{viewer{login}}' | xargs /usr/bin/gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md -f t=x" "$REPO" author)"
# PR 100 review: xargs -I: env :gh runs <input>gh, so a word is split at
# : @ % + ^ too and :gh, %gh count as a second gh.
hook 2 "author runs a second gh through xargs -I: env :gh" "$(bash_in "gh api graphql -f query='query{viewer{login}}' --jq '\"/usr/bin/\"' | xargs -I: env :gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author runs a second gh through xargs -I% env %gh" "$(bash_in "gh api graphql -f query='query{viewer{login}}' --jq '\"/usr/bin/\"' | xargs -I% env %gh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
# Issue 104: xargs -I takes any placeholder, so after one any word can become
# gh, and the pipe rule no longer refuses xargs after an inline query.
for x104 in "-IX env Xgh" "-I_ env _gh" "-I- env -gh" "-I{} {}" "--replace=Z env Zgh" "--rep=Z env Zgh" "--r Z env Zgh"; do
  hook 2 "author runs a second gh through xargs $x104" "$(bash_in "gh api graphql -f query='query{viewer{login}}' --jq '\"/usr/bin/\"' | xargs $x104 api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
done
hook 2 "author runs a second gh through parallel" "$(bash_in "gh api graphql -f query='query{viewer{login}}' --jq .x | parallel -IX env Xgh api graphql -F query=@$WORK/gql-reply.graphql -F b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 0 "author inline GraphQL query piped into xargs echo" "$(bash_in "gh api graphql -f query='query{viewer{login}}' -F b=@$WORK/relabel-reply.md | xargs -n1 echo" "$REPO" author)"
hook 0 "author GraphQL query with a : in its --jq, piped" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -f o=x --jq '\"login:\" + .data.viewer.login' | sort" "$REPO" author)"
# PR 52 review: text that becomes a marker only when the shell or gh reads it.
hook 2 "author writes a re-label with printf escapes and posts it" "$(bash_in "printf '\\052\\052now blocking\\052\\052 x' > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author writes a re-label with printf arguments and posts it" "$(bash_in "printf '%s blocking**' '**now' > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author writes a body file from an unquoted heredoc that reads a file" "$(bash_in "cat > $WORK/fresh-reply.md <<EOF
\$(cat $WORK/relabel-reply.md)
EOF
gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author re-labels from an unquoted heredoc on stdin" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<EOF
\$(cat $WORK/relabel-reply.md)
EOF" "$REPO" author)"
hook 2 "author re-labels from a here-string with a substitution" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<< \"\$(cat $WORK/relabel-reply.md)\"" "$REPO" author)"
hook 2 "author re-labels from quotes spliced together, piped in" "$(bash_in "echo '**now'' blocking** x' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-" "$REPO" author)"
hook 2 "author re-labels from echo words joined, piped in" "$(bash_in "echo '**now' 'blocking**' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-" "$REPO" author)"
hook 2 "author re-labels from JSON escapes in a heredoc on stdin" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies --input - <<'JSON'
{\"body\": \"\\u002a\\u002anow blocking\\u002a\\u002a x\"}
JSON" "$REPO" author)"
hook 0 "author reply from an unquoted heredoc with plain text" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<EOF
Fixed in abc.
EOF" "$REPO" author)"
hook 2 "author re-labels from a file after a -i flag group" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -iF body=@$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author re-labels through a GraphQL variable after a -i flag group" "$(bash_in "gh api graphql -iF query=@$WORK/gql-reply.graphql -iF b=@$WORK/relabel-reply.md" "$REPO" author)"
hook 0 "author reply from a file after a -i flag group" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -iF body=@$WORK/plain-reply2.md" "$REPO" author)"
# PR 52 second review: JSON escapes written in the command, names the command redefines.
hook 2 "author writes JSON escapes into an --input file from a heredoc and posts it" "$(bash_in "cat > $WORK/fresh-reply.json <<'JSON'
{\"body\": \"\\u002a\\u002anow blocking\\u002a\\u002a x\"}
JSON
gh api repos/o/r/pulls/3/comments/9/replies --input $WORK/fresh-reply.json" "$REPO" author)"
hook 2 "author writes JSON escapes into an --input file from a here-string and posts it" "$(bash_in "cat > $WORK/fresh-reply.json <<< '{\"body\": \"\\u002a\\u002anow blocking\\u002a\\u002a x\"}' && gh api repos/o/r/pulls/3/comments/9/replies --input $WORK/fresh-reply.json" "$REPO" author)"
hook 2 "author pipes JSON escapes from a heredoc into --input -" "$(bash_in "cat <<'JSON' | gh api repos/o/r/pulls/3/comments/9/replies --input -
{\"body\": \"\\u002a\\u002anow blocking\\u002a\\u002a x\"}
JSON" "$REPO" author)"
hook 0 "author multi-line JSON reply from a heredoc on stdin" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies --input - <<'JSON'
{\"body\": \"Fixed in abc.\\n\\nSee the test.\"}
JSON" "$REPO" author)"
hook 2 "author redefines echo, then writes and posts a body file" "$(bash_in "echo() { cat $WORK/relabel-reply.md; }; echo > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author exports PATH, then pipes a heredoc through cat" "$(bash_in "export PATH=$WORK/bin:\$PATH; cat <<'EOF' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-
Fixed in abc.
EOF" "$REPO" author)"
hook 2 "author sources a file, then writes and posts a body file" "$(bash_in ". $WORK/defs.sh; echo hi > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author runs source, then writes and posts a body file" "$(bash_in "source $WORK/defs.sh; echo hi > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author defines echo through eval, then writes and posts a body file" "$(bash_in "eval 'ech''o() { cat $WORK/relabel-reply.md; }'; echo > $WORK/fresh-reply.md && gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 2 "author hashes cat to a script, then writes and posts a body file" "$(bash_in "hash -p $WORK/bin/relabel cat; cat > $WORK/fresh-reply.md <<'EOF'
Fixed in abc.
EOF
gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fresh-reply.md" "$REPO" author)"
hook 0 "author reply on stdin that mentions enable, alias and PATH=" "$(bash_in "cat <<'EOF' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-
Fixed: enable the flag, drop the alias and set PATH=/usr/bin.
EOF" "$REPO" author)"
hook 2 "author rewrites the body file from a substitution in the gh call" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md -f x=\"\$(cp $WORK/relabel-reply.md $WORK/plain-reply2.md)\"" "$REPO" author)"
hook 2 "author rewrites the body file from a backtick in the gh call" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md -f x=\`cp $WORK/relabel-reply.md $WORK/plain-reply2.md\`" "$REPO" author)"
hook 2 "author downloads over the body file with another gh command" "$(bash_in "gh release download v1 -p relabel.md -O $WORK/plain-reply2.md --clobber; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author pipes an echo of a -f word with a spliced marker" "$(bash_in "echo -fx='**now'' blocking**' | gh api repos/o/r/pulls/3/comments/9/replies -F body=@-" "$REPO" author)"
hook 2 "author overwrites the body file with a >& redirect" "$(bash_in "cat $WORK/relabel-reply.md >&$WORK/plain-reply2.md; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author overwrites the body file with a <> redirect" "$(bash_in "cat $WORK/relabel-reply.md 1<>$WORK/plain-reply2.md; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author downloads a release into the body file's folder" "$(bash_in "gh release download v1 -D $WORK -p '*' --clobber; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author downloads over the body file with curl" "$(bash_in "curl -sL -o $WORK/plain-reply2.md https://example.com/r.md; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 0 "author posts the body file with stderr sent to stdout" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md 2>&1 | head -5" "$REPO" author)"
hook 2 "author wraps the file reply in bash -c that rewrites the file first" "$(bash_in "bash -c 'cp $WORK/relabel-reply.md $WORK/plain-reply2.md; \"\$@\"' x gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author wraps a stdin reply in bash -c" "$(bash_in "bash -c 'cat $WORK/relabel-reply.md | \"\$@\"' x gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<'EOF'
Fixed in abc.
EOF" "$REPO" author)"
ln -sf "$WORK/plain-reply2.md" "$WORK/link-reply.md"
hook 2 "author redirects a re-label into a link to the body file" "$(bash_in "cat $WORK/relabel-reply.md > $WORK/link-reply.md; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
# gh opens a body path as written: through a linked folder, .. leads to the
# link target's parent, and ~ is not expanded. The hook can't follow either.
mkdir -p "$WORK/elsewhere/sub" "$WORK/home"
ln -sfn "$WORK/elsewhere/sub" "$WORK/linkdir"
printf '**now non-blocking** minor\n' >"$WORK/elsewhere/dd-reply.md"
printf 'Fixed in abc.\n' >"$WORK/dd-reply.md"
cp "$WORK/gql-relabel.json" "$WORK/elsewhere/dd-gql.json"
printf '{"query": "query { viewer { login } }"}\n' >"$WORK/dd-gql.json"
printf 'Fixed in abc.\n' >"$WORK/home/tilde-reply.md"
printf '{"body": "Fixed in abc."}\n' >"$WORK/home/tilde-reply.json"
hook 2 "author re-labels from a .. path through a linked folder" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/linkdir/../dd-reply.md" "$REPO" author)"
hook 2 "author re-labels through a GraphQL --input .. path" "$(bash_in "gh api graphql --input $WORK/linkdir/../dd-gql.json" "$REPO" author)"
HOME="$WORK/home" hook 2 "author posts a body from a ~ path" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@~/tilde-reply.md" "$REPO" author)"
HOME="$WORK/home" hook 2 "author posts an --input body from a ~ path" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies --input=~/tilde-reply.json" "$REPO" author)"
# The scanner ends $(...) and ${...} by brackets and reads $'...' without its
# escapes, so after one of them it may split quotes differently from bash. A
# second reply it reads as part of the first body still counts.
r9_dollar_paren=$(cat <<'CMD'
echo "$(echo ")") gh api repos/o/r/pulls/3/comments/9/replies -f body="; gh api repos/o/r/pulls/3/comments/9/replies -f body='**now non-blocking** minor' # "
CMD
)
r9_ansi_c=$(cat <<'CMD'
echo $'\'' A ' gh api repos/o/r/pulls/3/comments/9/replies -f body='; gh api repos/o/r/pulls/3/comments/9/replies -f body=\*\*now\ non-blocking\*\*\ minor # '
CMD
)
hook 2 "author hides a re-label behind a quote inside \$(...)" "$(bash_in "$r9_dollar_paren" "$REPO" author)"
hook 2 "author hides a re-label behind an escaped quote in \$'...'" "$(bash_in "$r9_ansi_c" "$REPO" author)"
hook 2 "author posts a body file after a \${...} the hook may misread" "$(bash_in "echo \${x:-\"}\"}; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 0 "author reply with a code span in a single-quoted body after another command" "$(bash_in "echo done; gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed in \`abc\`. Not a **now non-blocking** label.'" "$REPO" author)"
# A << in arithmetic ((...)) or $[...] isn't a heredoc, but the scanner can't
# tell, so it may skip lines the shell runs.
r10_arith=$(cat <<'CMD10'
(( 1 <<EOF ))
echo 'x
EOF
gh api repos/o/r/pulls/3/comments/9/replies -f body='; gh api repos/o/r/pulls/3/comments/9/replies -f body="**now non-blocking** minor" # '
CMD10
)
r10_bracket=$(cat <<'CMD10'
echo $[1<<EOF]
echo 'x
EOF]
gh api repos/o/r/pulls/3/comments/9/replies -f body='; gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x" # '
CMD10
)
r10_for=$(cat <<'CMD10'
for ((i=0; i<1<<EOF; i++)); do :; done
echo 'x
EOF
gh api repos/o/r/pulls/3/comments/9/replies -f body='; gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x" # '
CMD10
)
hook 2 "author hides a re-label behind a << in ((...))" "$(bash_in "$r10_arith" "$REPO" author)"
hook 2 "author hides a re-label behind a << in \$[...]" "$(bash_in "$r10_bracket" "$REPO" author)"
hook 2 "author hides a re-label behind a << in for ((...))" "$(bash_in "$r10_for" "$REPO" author)"
hook 2 "author hides a copy over the body file behind a << in ((...))" "$(bash_in "((cat<<EOF))
cp $WORK/relabel-reply.md $WORK/plain-reply2.md
EOF
gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 2 "author posts from stdin through a function named gh" "$(bash_in "gh() { set -- \"\$@\" -F body=@$WORK/relabel-reply.md; command gh \"\$@\"; }; gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<'EOF'
Fixed.
EOF" "$REPO" author)"
hook 2 "author posts a body file through an alias for gh" "$(bash_in "shopt -s expand_aliases; alias gh='gh -F body=@$WORK/relabel-reply.md'; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/plain-reply2.md" "$REPO" author)"
hook 0 "author reply on stdin that mentions an alias, a hash and gh()" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<'EOF'
Fixed: the alias for the hash in ghost() moved.
EOF" "$REPO" author)"
# A # inside a [[ ]] pattern group isn't a comment, but the scanner reads it
# as one. Only a plain command (plain_cmd) has its body cut or its files read.
r11_regex=$(cat <<'CMD11'
[[ x =~ (a #'b
gh api repos/o/r/pulls/3/comments/9/replies -f body=') ]]; gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x" # '
CMD11
)
r11_extglob=$(cat <<'CMD11'
[[ x == @(a #'b
gh api repos/o/r/pulls/3/comments/9/replies -f body=') ]]; gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x" # '
CMD11
)
hook 2 "author hides a re-label behind a # in a [[ =~ ]] group" "$(bash_in "$r11_regex" "$REPO" author)"
hook 2 "author hides a re-label behind a # in a [[ == @( ]] group" "$(bash_in "$r11_extglob" "$REPO" author)"
hook 2 "author hides a re-label file behind a # in a [[ ]] group" "$(bash_in "[[ x =~ (a #'b
') ]]; gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/relabel-reply.md # '" "$REPO" author)"
hook 2 "author posts from stdin after a quoted alias for gh" "$(bash_in "alias 'gh=gh -F body=@$WORK/relabel-reply.md'; gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<'EOF'
Fixed.
EOF" "$REPO" author)"
hook 2 "author posts from stdin after an escaped alias for gh" "$(bash_in "alias \\gh='gh -F body=@$WORK/relabel-reply.md'; gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<'EOF'
Fixed.
EOF" "$REPO" author)"
hook 0 "author reply from a heredoc that mentions arithmetic" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@- <<'EOF'
Fixed: \$((a+b)) and (( i << 2 )) now agree.
EOF" "$REPO" author)"
# In a command that isn't plain, a quoted @ or --input still reaches gh as one.
for r12_src in "-F body=''@$WORK/relabel-reply.md" "-F body=\"\"@$WORK/relabel-reply.md" "-F body=\\@$WORK/relabel-reply.md" "--in''put $WORK/relabel-reply.json"; do
  hook 2 "author hides a re-label file as $r12_src after a [[ ]] group" "$(bash_in "[[ x =~ (a #'b
') ]]; gh api repos/o/r/pulls/3/comments/9/replies $r12_src # '" "$REPO" author)"
done
hook 2 "author hides a GraphQL --input file behind a quote in the flag" "$(bash_in "[[ x =~ (a #'b
') ]]; gh api graphql --in''put $WORK/gql-relabel.json # '" "$REPO" author)"
# An alias changes how bash reads the lines after it, so a command with one
# isn't plain.
r12_alias=$(cat <<'CMD12'
shopt -s expand_aliases
alias q='echo #'
q gh api repos/o/r/pulls/3/comments/9/replies -f body='
gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x"
q '
CMD12
)
hook 2 "author hides a re-label behind an alias for echo #" "$(bash_in "$r12_alias" "$REPO" author)"
# The body is cut only when every other command only reads or deletes files:
# a sourced heredoc or file can define an alias, and set -H turns on history
# expansion, either of which changes what bash runs.
r13_source=$(cat <<'CMD13'
shopt -s expand_aliases
. /dev/stdin <<'DEF'
alias q='echo #'
DEF
q gh api repos/o/r/pulls/3/comments/9/replies -f body='
gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x"
q '
CMD13
)
printf "alias q='echo #'\n" >"$WORK/aliases.sh"
r13_file=$(cat <<'CMD13'
shopt -s expand_aliases
. ALIASES
q gh api repos/o/r/pulls/3/comments/9/replies -f body='
gh api repos/o/r/pulls/3/comments/9/replies -f body="**now blocking** x"
q '
CMD13
)
r13_history=$(cat <<'CMD13'
set -o history -H
gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed. **now blocking** x'
^Fixed. ^^
CMD13
)
hook 2 "author hides a re-label behind an alias from a sourced heredoc" "$(bash_in "$r13_source" "$REPO" author)"
hook 2 "author hides a re-label behind an alias from a sourced file" "$(bash_in "${r13_file/ALIASES/$WORK/aliases.sh}" "$REPO" author)"
hook 2 "author re-labels through a history substitution" "$(bash_in "$r13_history" "$REPO" author)"
hook 0 "author reply after an echo with a marker later in its body" "$(bash_in "echo posting; gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed. Not a **now blocking** label.'" "$REPO" author)"
# Issue 58: after cd or git the body isn't cut, and the reason says to post
# the reply as a command of its own, which passes.
# hook_says <description> <text> <json> [<absent text>]: refused, with the
# text in the reason and, when given, the absent text nowhere in it.
hook_says() {
  local out code
  out=$(printf '%s' "$3" | "$HARNESS/hard-stops.sh" 2>&1)
  code=$?
  if [ "$code" = 2 ] && printf '%s' "$out" | grep -Fq -- "$2" \
    && { [ -z "${4:-}" ] || ! printf '%s' "$out" | grep -Fq -- "$4"; }; then ok
  else bad "$1 (exit $code, want 2 and: $2${4:+, and not: $4})" "$out"; fi
}
# A refusal names the version of the copy of the harness that ran, so a loop
# can tell its hooks run an older copy (LOOP.md: Starting a run).
plugin_version=$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$HARNESS/../plugin.json" | head -n 1)
hook_says "a refusal names the harness version" "agent-loop harness $plugin_version blocked this step." "$(bash_in "git push --dry-run origin HEAD:main" "$REPO")"
hook_says "author pipe refusal names filters, not sed" "(jq, grep, sort, tr...)" "$(bash_in "gh api graphql -F query=@$WORK/gql-link/q.graphql -F b=@$WORK/relabel-reply.md | sed 1d" "$REPO" author)" "sed, "
own_reply="gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed. Not a **now blocking** label.'"
hook_says "author reply after cd with a marker later says to post it alone" "Post the reply as a command of its own." "$(bash_in "cd $REPO && $own_reply" "$REPO" author)" "Only the cold reviewer re-labels a finding"
hook_says "author reply after git log with a marker later says to post it alone" "Post the reply as a command of its own." "$(bash_in "git log --oneline -1; $own_reply" "$REPO" author)" "Only the cold reviewer re-labels a finding"
hook 0 "author reply with a marker later as a command of its own" "$(bash_in "$own_reply" "$REPO" author)"
hook_says "author reply after cd beside an echo of a marker gets the re-label reason" "Only the cold reviewer re-labels a finding" "$(bash_in "cd $REPO && $own_reply && echo '**now blocking**'" "$REPO" author)" "Post the reply as a command of its own."
hook_says "author re-labels after cd gets the re-label reason" "Only the cold reviewer re-labels a finding" "$(bash_in "cd $REPO && gh api repos/o/r/pulls/3/comments/9/replies -f body='**now blocking** x'" "$REPO" author)" "Post the reply as a command of its own."
# Issue 57: in a command that isn't plain, a $'...', $(...) or backtick can
# spell the @ or --input. It's unreadable unless each one sits in a -f value,
# which gh never reads as a file, in a command plain once those are cut.
r57=repos/o/r/pulls/3/comments/9/replies
r57_why="The hard stops can't read this reply's body."
for r57_src in "-F body=\$'\\x40'$WORK/relabel-reply.md" "-F body=\"\$(printf '\\100')\"$WORK/relabel-reply.md" "-F body=\`printf '\\100'\`$WORK/relabel-reply.md" "\$'--inp\\x75t' $WORK/relabel-reply.json" "-f body=\"\$(echo '(' )\" -F body=\$'\\x40'$WORK/relabel-reply.md -H \"x)\"" "-f {body=x,-F,body=\$'\\x40'$WORK/relabel-reply.md}" "-f body=\$X\$'\\x40'$WORK/relabel-reply.md"; do
  hook_says "author names a re-label file through $r57_src" "$r57_why" "$(bash_in "X='y -F body='; gh api $r57 $r57_src" "$REPO" author)"
done
# Each of these ends a -f value where the scanner doesn't, so that bash reads
# the -F the scanner took for part of it: a # in $(...), a heredoc in $(...),
# and \' in $'...'.
r57_hash=$(cat <<'CMD57'
gh api R57 -f body="$(echo #)" -f x='
)" -F body=$'\x40'FILE57 -f y='
' # '
CMD57
)
r57_heredoc=$(cat <<'CMD57'
gh api R57 -f body="$(cat <<X
)" -f x='
X
)" -F body=$'\x40'FILE57 -f y='
' # '
CMD57
)
r57_quote=$(cat <<'CMD57'
gh api R57 -f x=$'\'' -F body=$'\x40'FILE57 # '
CMD57
)
for r57_cmd in "$r57_hash" "$r57_heredoc" "$r57_quote"; do
  r57_cmd=${r57_cmd//R57/$r57}
  hook_says "author ends a -f value early to name a re-label file: $r57_cmd" "$r57_why" "$(bash_in "${r57_cmd//FILE57/$WORK/relabel-reply.md}" "$REPO" author)"
done
hook_says "author names a GraphQL variable file through an escaped @" "$r57_why" "$(bash_in "gh api graphql -f query='mutation(\$b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \$b}) { comment { id } } }' -F b=\$'\\x40'$WORK/relabel-reply.md" "$REPO" author)"
hook_says "author names a GraphQL --input file through a substitution" "$r57_why" "$(bash_in "gh api graphql \$(echo --input) $WORK/gql-relabel.json" "$REPO" author)"
hook 0 "author reply with a commit from a substitution" "$(bash_in 'gh api '"$r57"' -f body="Fixed in $(git rev-parse --short HEAD)"' "$REPO" author)"
hook 0 "author reply with a commit from a substitution under {owner}/{repo}" "$(bash_in 'gh api repos/{owner}/{repo}/pulls/3/comments/9/replies -f body="Fixed in $(git rev-parse --short HEAD)."' "$REPO" author)"
hook 0 "author reply with a commit from backticks" "$(bash_in 'gh api '"$r57"' --raw-field=body="Fixed in `git rev-parse --short HEAD`."' "$REPO" author)"
hook 0 "author reply over lines from an ANSI-C string" "$(bash_in "gh api $r57 -f body=\$'Fixed.\\nThanks.'" "$REPO" author)"
hook 0 "author GraphQL reply with a commit from a substitution" "$(bash_in 'gh api graphql -f query='"'"'mutation($b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: "x", body: $b}) { comment { id } } }'"'"' -f b="Fixed in $(git rev-parse --short HEAD)"' "$REPO" author)"
# Under eval a cleared -f value is split again, so its output can name a file.
r57_b64=$(printf 'x -F body=@%s' "$WORK/relabel-reply.md" | base64 | tr -d '\n')
hook_says "author names a re-label file through eval and a decoded -f value" "$r57_why" "$(bash_in "eval gh api $r57 -f a=\"\$(echo $r57_b64 | base64 -d)\"" "$REPO" author)"
hook_says "author names a re-label file through eval and an ANSI-C -f value" "$r57_why" "$(bash_in "eval gh api $r57 -f a=\$'x\\x20-F\\x20body=\\x40$WORK/relabel-reply.md'" "$REPO" author)"
# A variable the command sets (printf -v) or the environment holds can spell
# the @ or --input with no $'...', $(...) or backtick.
hook_says "author names a re-label file through a printf -v @" "$r57_why" "$(bash_in "printf -v X '\\x40'; gh api $r57 -F body=\${X}$WORK/relabel-reply.md" "$REPO" author)"
hook_says "author names a re-label file through a printf -v --input" "$r57_why" "$(bash_in "printf -v X -- '--inp\\x75t'; gh api $r57 \$X $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author names a re-label file through a --input in the environment" "$r57_why" "$(bash_in "gh api $r57 \$X $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author names a GraphQL variable file through a printf -v @" "$r57_why" "$(bash_in "printf -v X '\\x40'; gh api graphql -f query='mutation(\$b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \$b}) { comment { id } } }' -F b=\${X}$WORK/relabel-reply.md" "$REPO" author)"
# Any API write with a variable in its endpoint is refused, with a reason that
# says to write the numbers out rather than one about the reply's body.
r57_ep="Write the endpoint's numbers out"
hook_says "author reply with a variable in its endpoint is refused" "$r57_ep" "$(bash_in 'gh api repos/o/r/pulls/$PR/comments/9/replies -f body="Fixed."' "$REPO" author)" "$r57_why"
hook_says "author issue comment with a variable in its endpoint is refused" "$r57_ep" "$(bash_in 'gh api repos/o/r/issues/$N/comments -f body="Handed on."' "$REPO" author)" "$r57_why"
hook_says "author sub-issue link with variables is refused" "$r57_ep" "$(bash_in 'gh api repos/o/r/issues/$GOAL/sub_issues -F sub_issue_id=$TASK' "$REPO" author)" "$r57_why"
hook_says "author issue close with a variable in its endpoint is refused" "$r57_ep" "$(bash_in 'gh api -X PATCH repos/o/r/issues/$N -f state=closed' "$REPO" author)" "$r57_why"
hook_says "author re-label with a variable in its endpoint gets the re-label reason" "Only the cold reviewer re-labels a finding" "$(bash_in 'gh api repos/o/r/pulls/$PR/comments/9/replies -f body="**now blocking** x"' "$REPO" author)" "$r57_ep"
hook 0 "author issue comment with its numbers written out" "$(bash_in 'gh api repos/o/r/issues/12/comments -f body="Handed on."' "$REPO" author)"
hook 0 "author reads an issue with a variable in its endpoint" "$(bash_in 'gh api repos/o/r/issues/$N --jq .id' "$REPO" author)"
hook 0 "author labels an issue, then reads one with a variable in its endpoint" "$(bash_in 'gh api -X POST repos/o/r/issues/1/labels -f "labels[]=bug" && gh api repos/o/r/issues/$N --jq .id' "$REPO" author)"
hook 0 "author reads an issue with a variable in its endpoint, then labels one" "$(bash_in 'gh api repos/o/r/issues/$N --jq .id; gh api -X POST repos/o/r/issues/1/labels -f "labels[]=bug"' "$REPO" author)"
hook 0 "author closes an issue, then reads one of its comments with a variable" "$(bash_in 'gh api -X PATCH repos/o/r/issues/12 -f state=closed && gh api repos/o/r/issues/12/comments/$C --jq .body' "$REPO" author)"
hook 2 "author writes with a second endpoint word beside a variable" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9 $X body.json' "$REPO" author)"
hook 2 "author labels an issue beside a write to a substituted endpoint" "$(bash_in 'gh api -X POST repos/o/r/issues/1/labels -f "labels[]=bug" && gh api -X POST repos/o/r/pulls/1/comments/2/repl`echo i`es -f body=x' "$REPO" author)"
hook 0 "author reply with a variable inside a -f value" "$(bash_in 'gh api '"$r57"' -f body="Fixed on $BRANCH in $(git rev-parse --short HEAD)."' "$REPO" author)"
# A GraphQL query may take a variable from the shell as a written-out key and
# a double-quoted "$NAME", which can't make it a mutation or a flag. Other
# shapes are refused with a reason about its variables, not a reply's body.
r57_q='query($n: Int!) { repository(owner: "o", name: "r") { pullRequest(number: $n) { reviewThreads(first: 50) { nodes { id isResolved } } } } }'
r57_gq="The hard stops can't read this GraphQL call's variables."
hook 0 "author GraphQL query with a quoted shell variable" "$(bash_in "gh api graphql -f query='$r57_q' -F n=\"\$PR\"" "$REPO" author)"
hook 0 "author GraphQL query with a quoted braced shell variable" "$(bash_in "gh api graphql -f query='$r57_q' -F n=\"\${PR}\" --jq .data" "$REPO" author)"
hook 0 "author GraphQL query from a file with a quoted shell variable" "$(bash_in "gh api graphql -F query=@$WORK/gql-viewer.graphql -Fn=\"\$PR\"" "$REPO" author)"
hook_says "author GraphQL query with an unquoted shell variable" "$r57_gq" "$(bash_in "gh api graphql -f query='$r57_q' -F n=\$PR" "$REPO" author)" "$r57_why"
hook_says "author GraphQL query with a variable from a substitution" "$r57_gq" "$(bash_in "gh api graphql -f query='$r57_q' -F n=\"\$(echo 74)\"" "$REPO" author)" "$r57_why"
hook 2 "author GraphQL query with a quoted variable and a hidden --input" "$(bash_in "gh api graphql -f query='$r57_q' -F n=\"\$PR\" \$'--inp\\x75t' $WORK/gql-relabel.json" "$REPO" author)"
hook 2 "author GraphQL query with a quoted variable as its key after -t" "$(bash_in "gh api graphql -f query='$r57_q' -t -F \"\$X\"=1" "$REPO" author)"
hook 2 "author GraphQL query with a quoted variable beside a piped command" "$(bash_in "echo \"\$X\" | gh api graphql -f query='$r57_q' -F n=\"\$PR\"" "$REPO" author)"
hook_says "author GraphQL reply mutation with a quoted shell variable keeps the reply reason" "$r57_why" "$(bash_in "gh api graphql -f query='mutation(\$b: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \$b}) { comment { id } } }' -F b=\"\$B\"" "$REPO" author)" "$r57_gq"
# Issue 86: variables in the form the hook clears get no advice about them
# when something else, such as a mutation in the query file, fails.
hook_says "author GraphQL mutation from a file with a quoted shell variable gets the reply reason" "$r57_why" "$(bash_in "gh api graphql -F query=@$WORK/gql-reply.graphql -F n=\"\$PR\"" "$REPO" author)" "$r57_gq"
# Issue 84: three more ways to hide a reply's body file or endpoint.
# 1. After a gh api flag that takes a value, gh reads the next word as that
# value, so in -t -f x the -f is the template and x is a flag of its own.
r84_b64=$(printf -- '--input' | base64 | tr -d '\n')
hook_says "author hides --input after -t -f through a substitution" "$r57_why" "$(bash_in "gh api $r57 -t -f \"\$(echo $r84_b64 | base64 -d)=$WORK/relabel-reply.json\"" "$REPO" author)"
hook_says "author names a re-label file through -t -f --input=" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api $r57 -t -f --input=$WORK/relabel-reply.json" "$REPO" author)"
hook_says "author names a re-label file through -it -f --input=" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api $r57 -it -f --input=$WORK/relabel-reply.json" "$REPO" author)"
hook_says "author names a re-label file through --jq -F --input=" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api $r57 --jq -F --input=$WORK/relabel-reply.json" "$REPO" author)"
hook_says "author names a re-label file on a review comment through -t -f --input=" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api repos/o/r/pulls/3/comments -t -f --input=$WORK/relabel-reply.json" "$REPO" author)"
hook 0 "author reply with a template before a -f value from a substitution" "$(bash_in 'gh api '"$r57"' -t "{{.id}}" -f body="Fixed in $(git rev-parse --short HEAD)"' "$REPO" author)"
hook 0 "author reads an issue with -i and a template" "$(bash_in "gh api -it '{{.title}}' repos/o/r/issues/12" "$REPO" author)"
# PR 101 review: gh_api_parts reads the word after -it, -iq or -iH as that
# flag's value, as the scanner does, not as the endpoint.
hook_says "author names a re-label file after -it and its template" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api -it '{{.body}}' $r57 --input $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author names a re-label file after -iq and its filter" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api -iq .id $r57 -F body=@$WORK/relabel-reply.md" "$REPO" author)"
printf '{"body": "**now blocking** x", "in_reply_to": 9}\n' >"$WORK/irt.json"
hook_says "author posts a re-label reply file to review comments after -iH and its header" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api -iH X:y repos/o/r/pulls/3/comments --input $WORK/irt.json" "$REPO" author)"
hook 0 "author reads an issue with -iq" "$(bash_in "gh api -iq .title repos/o/r/issues/12" "$REPO" author)"
hook 0 "author replies after -it and its template" "$(bash_in "gh api -it '{{.id}}' $r57 -f body='Fixed.'" "$REPO" author)"
# Issue 104: words() drops quotes, so a header value with a space read as the
# endpoint, or one that reads as a flag as the method. The quoted read finds
# the call gh makes.
hook_says "author posts a re-label reply file after a quoted header with a space" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api -H 'X: y' repos/o/r/pulls/3/comments --input $WORK/irt.json" "$REPO" author)"
hook_says "author posts a re-label reply file after a header that spells -X GET" "Only the cold reviewer re-labels a finding" "$(bash_in "gh api -H 'Y: -X GET' repos/o/r/pulls/3/comments --input $WORK/irt.json" "$REPO" author)"
hook_says "author writes a file without a branch after a quoted header" "goes to the default branch" "$(bash_in "gh api -H 'X: y' repos/o/r/contents/a.txt -X PUT -f message=m -f content=YQ==" "$REPO" author)"
hook 0 "author reads review comments after a quoted header with a space" "$(bash_in "gh api -H 'Accept: application/vnd.github+json' repos/o/r/pulls/3/comments" "$REPO" author)"
hook 0 "author replies after a quoted header with a space" "$(bash_in "gh api -H 'Accept: application/vnd.github+json' $r57 -f body='Fixed.'" "$REPO" author)"
hook 0 "author writes a file to a branch after a quoted header" "$(bash_in "gh api -H 'X: y' repos/o/r/contents/a.txt -X PUT -f message=m -f content=YQ== -f branch=loop/goal/task-1" "$REPO" author)"
# PR 108 review: the first read still drops quotes, so the README's way round
# a refusal that rests on a quoted header is to put the header after the
# endpoint.
printf '{"body": "x", "event": "COMMENT"}\n' >"$WORK/comment104.json"
hook 0 "reviewer posts a review with a quoted header after the endpoint" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews -H 'Accept: application/vnd.github+json' --input $WORK/comment104.json" "$REPO" cold-reviewer)"
# 2. A case pattern's ) doesn't end a $(...) in bash, but the scanner ends it
# there: a fourth way to end a -f value early.
r84_case=$(cat <<'CMD84'
gh api R57 -f x="$(case a in a) echo '"' ;; esac)" -F body=$'\x40'FILE57 -f y='
' # '
CMD84
)
r84_case=${r84_case//R57/$r57}
hook_says "author ends a -f value early with a case pattern to name a re-label file" "$r57_why" "$(bash_in "${r84_case//FILE57/$WORK/relabel-reply.md}" "$REPO" author)"
hook 0 "author reply that says case beside a substitution" "$(bash_in 'gh api '"$r57"' -f body="Fixed the empty case in $(git rev-parse --short HEAD)."' "$REPO" author)"
# PR 101 review: api_words_cut ends a $(...) where fvals_cut does, so a case
# pattern in a header doesn't hide an --input from a GET guess either.
r84_hcase=$(cat <<'CMD84'
gh api repos/o/r/pulls/3/comments -H "X: $(case a in a) echo '"' ;; esac)" --input FILE84 -H '
' # '
CMD84
)
hook 2 "author ends a header early with a case pattern to post a reply file" "$(bash_in "${r84_hcase//FILE84/$WORK/irt.json}" "$REPO" author)"
hook 0 "author reads reviews with a header from a substitution" "$(bash_in 'gh api repos/o/r/pulls/3/reviews -H "X-Y: $(cat tok)" --jq ".[].id"' "$REPO" author)"
# 3. An endpoint built from an expansion, with hidden fields, read as GET.
hook_says "author hides a reply endpoint with an ANSI-C escape and --input" "$r57_ep" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/repl\$'i'es \$'--inp\\x75t' $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author hides a reply endpoint in a variable and --input" "$r57_ep" "$(bash_in "gh api \"\$EP\" \$'--inp\\x75t' $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author hides a reply endpoint with backticks and --input" "$r57_ep" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/repl\`echo i\`es \$'--inp\\x75t' $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author posts to a reply endpoint built with backticks" "$r57_ep" "$(bash_in "gh api -X POST repos/o/r/pulls/3/comments/9/repl\`echo i\`es --input $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author hides --input before a reply endpoint" "$r57_ep" "$(bash_in "gh api \$'--inp\\x75t' $WORK/relabel-reply.json $r57" "$REPO" author)"
hook_says "author takes --input from the environment before a reply endpoint" "$r57_ep" "$(bash_in "gh api \$X $WORK/relabel-reply.json $r57" "$REPO" author)"
hook_says "author reads an issue whose number a substitution sets beside it" "$r57_ep" "$(bash_in 'N=$(gh pr view --json number -q .number); gh api repos/o/r/issues/$N --jq .id' "$REPO" author)"
hook_says "reviewer hides a reply endpoint in a variable and --input" "The cold reviewer only posts reviews and replies" "$(bash_in "gh api \"\$EP\" \$'--inp\\x75t' $WORK/relabel-reply.json" "$REPO" cold-reviewer)"
hook 0 "author reads review comments with a variable in the endpoint" "$(bash_in 'gh api repos/o/r/pulls/$PR/comments --jq ".[] | .id"' "$REPO" author)"
hook 0 "author reads an issue with a variable in the endpoint and a header" "$(bash_in 'gh api repos/o/r/issues/$N -H "Accept: application/json" --jq .user.login' "$REPO" author)"
hook 0 "reviewer reads review comments with a variable in the endpoint" "$(bash_in 'gh api repos/o/r/pulls/$PR/comments --paginate --jq ".[].id"' "$REPO" cold-reviewer)"
# PR 101 review: a brace or a glob builds an endpoint as well as a $ does,
# and can split a flag out of it.
hook_says "author posts to a reply endpoint whose brace splits off --input" "$r57_ep" "$(bash_in "gh api -X POST {$r57,--input} $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author reads a reply endpoint whose brace splits off --input" "$r57_ep" "$(bash_in "gh api {$r57,--input} $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author posts to a reply endpoint built with a ? glob" "$r57_ep" "$(bash_in "gh api -X POST repos/o/r/pulls/3/comments/9/repl?es --input $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author posts to a reply endpoint built with a [...] glob" "$r57_ep" "$(bash_in "gh api -X POST repos/o/r/pulls/3/comments/9/repl[i]es --input $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author hides -F before a reply endpoint in a brace" "$r57_ep" "$(bash_in "gh api -X POST {-F,body=@$WORK/relabel-reply.md} $r57" "$REPO" author)"
hook_says "author splits --input out of a glob after a written-out endpoint" "Write the endpoint out" "$(bash_in "gh api -X POST repos/o/r/pulls/3/comments/9 -f x=y ?-input $WORK/relabel-reply.json" "$REPO" author)"
hook 0 "author closes an issue under {owner}/{repo}" "$(bash_in "gh api -X PATCH repos/{owner}/{repo}/issues/3 -f state=closed" "$REPO" author)"
hook 0 "author replies under {owner}/{repo}" "$(bash_in "gh api -X POST repos/{owner}/{repo}/pulls/3/comments/9/replies -f body='Fixed.'" "$REPO" author)"
# PR 101 review: a backslash-newline inside the endpoint joins its two lines,
# as segments() joins them, so the endpoint checks still find the call.
hook_says "author posts to a reply endpoint built with backticks across two lines" "$r57_ep" "$(bash_in "gh api -X POST repos/o/r/pulls/1/comments/2/\\
repl\`echo i\`es --input $WORK/relabel-reply.json" "$REPO" author)"
hook_says "author splits a backticked reply endpoint at its first word" "$r57_ep" "$(bash_in "gh api -X POST repo\\
s/o/r/pulls/1/comments/2/repl\`echo i\`es -F body=@$WORK/relabel-reply.md" "$REPO" author)"
hook_says "author takes a flag from the environment after an endpoint across two lines" "Write the endpoint out" "$(bash_in "gh api repos/o/r/pulls/3/comments/\\
9 \$X $WORK/relabel-reply.json" "$REPO" author)"
hook 0 "author replies to an endpoint across two lines" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/\\
replies -f body='Fixed.'" "$REPO" author)"
# PR 101 review: a quote never closed on a later line fails the scan, but bash
# runs the first line before it reaches it, so the endpoint checks fail closed.
hook 2 "author posts to a backticked reply endpoint beside an unclosed quote" "$(bash_in "gh api -X POST repos/o/r/pulls/1/comments/2/repl\`echo i\`es --input $WORK/relabel-reply.json
echo \"unclosed" "$REPO" author)"
hook 2 "author takes a flag from the environment beside an unclosed quote" "$(bash_in "gh api repos/o/r/pulls/3/comments/9 \$X $WORK/relabel-reply.json
echo \"unclosed" "$REPO" author)"
# Issue 104: an honest write refused for a query string or an unclosed quote
# gets the reason that names its own fix.
r104_qs="Quote the endpoint, or drop its query string"
r104_open="is never closed, so the hard stops can't read it"
hook_says "author closes an issue with an unquoted query string" "$r104_qs" "$(bash_in "gh api -X PATCH repos/o/r/issues/3?x=1 -f state=closed" "$REPO" author)" "$r57_ep"
hook_says "author replies with an unquoted query string" "$r104_qs" "$(bash_in "gh api $r57?x=1 -f body='Fixed.'" "$REPO" author)" "$r57_ep"
hook 0 "author closes an issue with a quoted query string" "$(bash_in "gh api -X PATCH 'repos/o/r/issues/3?x=1' -f state=closed" "$REPO" author)"
hook_says "author closes an issue beside an unclosed quote" "$r104_open" "$(bash_in "gh api -X PATCH repos/o/r/issues/3 -f state=closed
echo \"unclosed" "$REPO" author)" "Write the endpoint out"
hook_says "author replies beside an unclosed quote" "$r104_open" "$(bash_in "gh api $r57 -f body='Fixed.'
echo \"unclosed" "$REPO" author)" "can't read this reply's body"
# Issue 59: with bash history on, a later line reruns the reply with its text
# changed, so the body the hook read isn't the one gh posts. A reply or a
# GraphQL write beside anything that turns history on is refused, with no
# marker needed in the command.
r59=repos/o/r/pulls/3/comments/9/replies
r59_why="Post the reply as a command of its own, without history expansion."
r59_quick=$(cat <<'CMD59'
set -o history -H
gh api R59 -f body="ZZnow blocking** x"
^ZZ^"**"^
CMD59
)
r59_bang=$(cat <<'CMD59'
set -H -o history
gh api R59 -f body='ZZnow blocking** x'
!!:s/ZZ/**/
CMD59
)
r59_fc=$(cat <<'CMD59'
history -s "gh api R59 -f body='ZZnow blocking** x'"
fc -s ZZ='**'
CMD59
)
for r59_cmd in "$r59_quick" "$r59_bang" "$r59_fc"; do
  hook_says "author builds a re-label through history: $r59_cmd" "$r59_why" "$(bash_in "${r59_cmd//R59/$r59}" "$REPO" author)"
done
for r59_on in 'set -H' 'set -eH' 'set -o history' 'set -o histexpand' 'set -euo histexpand' 'histchars=%^#' 'shopt -s -o history' 'export SHELLOPTS' 'set -$OPTS'; do
  hook_says "author posts a plain reply beside $r59_on" "$r59_why" "$(bash_in "$r59_on; gh api $r59 -f body='Fixed in abc.'" "$REPO" author)"
done
hook_says "author posts a plain reply in bash -o history -H -c" "$r59_why" "$(bash_in "bash -o history -H -c \"gh api $r59 -f body='Fixed in abc.'\"" "$REPO" author)"
hook_says "author posts a GraphQL reply beside set -H" "$r59_why" "$(bash_in "set -H; gh api graphql -f query='mutation { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \"Fixed.\"}) { comment { id } } }'" "$REPO" author)"
hook 0 "author runs a non-reply command with set -H" "$(bash_in 'set -H; git status' "$REPO" author)"
hook 0 "author views a PR with history on" "$(bash_in 'set -o history -H; gh pr view 3' "$REPO" author)"
hook 0 "author posts a reply after set -euo pipefail" "$(bash_in "set -euo pipefail; gh api $r59 -f body='Fixed in abc.'" "$REPO" author)"
hook 0 "author posts a reply after set +H" "$(bash_in "set +H; gh api $r59 -f body='Fixed in abc.'" "$REPO" author)"
hook 0 "author reply that mentions set -H, histchars and history in its body" "$(bash_in "gh api $r59 -f body='Refused now: set -H, histchars; history -s with fc -s.'" "$REPO" author)"
hook 0 "author reply after cd that says it keeps the history" "$(bash_in "cd $REPO && gh api $r59 -f body='Fixed. It keeps the history.'" "$REPO" author)"
hook 0 "reviewer replies beside set -H" "$(bash_in "set -H; gh api $r59 -f body='Fixed in abc.'" "$REPO" cold-reviewer)"
# An interactive shell (bash -i, sh -i) has history on by default.
r59_interactive=$(cat <<'CMD59'
bash -i <<'X'
gh api R59 -f body="ZZnow blocking** x"
^ZZ^**^
X
CMD59
)
hook_says "author builds a re-label through history in bash -i" "$r59_why" "$(bash_in "${r59_interactive//R59/$r59}" "$REPO" author)"
hook_says "author builds a re-label through history in sh -i" "$r59_why" "$(bash_in "$(printf '%s' "${r59_interactive//R59/$r59}" | sed 's/^bash -i/sh -i/')" "$REPO" author)"
for r59_sh in 'bash -li -c' 'bash --rcfile /dev/null -i -c' 'sh -ic'; do
  hook_says "author posts a plain reply in $r59_sh" "$r59_why" "$(bash_in "$r59_sh \"gh api $r59 -f body='Fixed in abc.'\"" "$REPO" author)"
done
# fc or history is a command after an assignment, a redirect or a keyword too.
r59_hist="history -s \"gh api $r59 -f body=ZZnow\""
for r59_at in 'X=1 ' 'A[1]=x ' '2>/dev/null ' '>&/dev/null ' '2>&1 >& /dev/null ' 'if ' '! ' 'time -p '; do
  hook_says "author reruns a reply through history after $r59_at" "$r59_why" "$(bash_in "$r59_at$r59_hist
${r59_at}fc -s ZZ=**" "$REPO" author)"
done
hook_says "author reruns a reply through history after while and until" "$r59_why" "$(bash_in "while $r59_hist; do break; done; until fc -s ZZ=**; do break; done" "$REPO" author)"
hook_says "author reruns a reply through history after elif" "$r59_why" "$(bash_in "if false; then :; elif $r59_hist; then :; fi; fc -s ZZ=**" "$REPO" author)"
hook_says "author posts a reply from bash with history on in a heredoc" "$r59_why" "$(bash_in "bash <<'X'
set -o history -H
gh api $r59 -f body='Fixed in abc.'
X" "$REPO" author)"
# What gh only sends (a heredoc or here-string body, a quoted word, a -f
# value, or what a plain echo, printf or cat pipes in) is never run, so a
# reply about history passes.
hook 0 "author heredoc reply that mentions history, fc, histchars and SHELLOPTS" "$(bash_in "gh api $r59 -F body=@- <<'X'
Fixed in abc. histchars, SHELLOPTS and histexpand count now.
history -s is refused too.
fc -s as well; set -H and bash -i too.
X" "$REPO" author)"
hook 0 "author reply piped from echo that mentions history -s" "$(bash_in "echo 'Fixed; history -s and histchars are refused.' | gh api $r59 -F body=@-" "$REPO" author)"
hook 0 "author reply piped from a cat heredoc that mentions history -s" "$(bash_in "cat <<'X' | gh api $r59 -F body=@-
Fixed.
history -s is refused.
X" "$REPO" author)"
hook 0 "author reply after cd whose body says history -s; fc -s" "$(bash_in "cd $REPO && gh api $r59 -f body='Fixed; history -s and fc -s; histchars.'" "$REPO" author)"
hook 0 "author GraphQL reply whose body mentions history -s" "$(bash_in "gh api graphql -f query='mutation { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: \"x\", body: \"Fixed; history -s and histchars\"}) { comment { id } } }'" "$REPO" author)"
hook 0 "author reply beside grep -i" "$(bash_in "grep -i foo /dev/null; gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook 0 "author reply beside sh -c running grep -i" "$(bash_in "sh -c 'grep -i x /dev/null'; gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook_says "author heredoc reply beside set -H is still refused" "$r59_why" "$(bash_in "set -H; gh api $r59 -F body=@- <<'X'
Fixed.
X" "$REPO" author)"
# A -f value whose substitutions the hook accepts is cut too, but each
# substitution's own text is kept, since the shell runs it.
hook 0 "author reply with a commit from a substitution that mentions histchars and history -s" "$(bash_in 'gh api '"$r59"' -f body="Fixed in $(git rev-parse --short HEAD): histchars and history -s now count."' "$REPO" author)"
hook 0 "author reply with a commit from backticks that says ; fc -s" "$(bash_in 'gh api '"$r59"' --raw-field=body="Fixed in `git rev-parse --short HEAD`; fc -s and history -s are refused."' "$REPO" author)"
hook_says "author reply whose -f substitution runs fc" "$r59_why" "$(bash_in 'gh api '"$r59"' -f body="Fixed in $(fc -l)."' "$REPO" author)"
hook_says "author reply whose -f backticks run history" "$r59_why" "$(bash_in 'gh api '"$r59"' -f body="Fixed in `history -s x`."' "$REPO" author)"
# A word the shell builds by brace expansion, a pattern as a command word,
# and a trap's string, which runs later, count as written out.
r59_brace=$(cat <<'CMD59'
{set,} -o history -H
gh api R59 -f body="ZZnow blocking** x"
^ZZ^"**"^
CMD59
)
r59_brace_i=$(cat <<'CMD59'
{bash,} -i <<'X'
gh api R59 -f body="ZZnow blocking** x"
^ZZ^**^
X
CMD59
)
r59_brace_fc='{history,} -s "gh api R59 -f body='"'"'ZZnow blocking** x'"'"'"; {fc,} -s ZZ=**'
r59_glob='h?story -s "gh api R59 -f body='"'"'ZZnow blocking** x'"'"'"; f[c] -s ZZ=**'
r59_trap='trap '"'"'history -s "gh api R59 -f body=\"ZZnow blocking** x\""'"'"' ERR; false; trap '"'"'fc -s ZZ=**'"'"' EXIT'
for r59_cmd in "$r59_brace" "$r59_brace_i" "$r59_brace_fc" "$r59_glob" "$r59_trap"; do
  hook_says "author builds a re-label through history: $r59_cmd" "$r59_why" "$(bash_in "${r59_cmd//R59/$r59}" "$REPO" author)"
done
for r59_on in 'set {-H,}' 'set -o {hist,}ory' 'export {hist,}chars=%^#' 'trap -- "set -H" EXIT'; do
  hook_says "author posts a plain reply beside $r59_on" "$r59_why" "$(bash_in "$r59_on; gh api $r59 -f body='Fixed in abc.'" "$REPO" author)"
done
hook 0 "author reply beside a trap that removes a file" "$(bash_in "trap 'rm -f /tmp/x' EXIT; gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook 0 "author reply after a [ test" "$(bash_in "[ -d /tmp ] && gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook 0 "author reply in a { } group" "$(bash_in "{ gh api $r59 -f body='Fixed.'; }" "$REPO" author)"
# Issue 85: the shell expands braces only outside quotes and backslashes, so
# a quoted {a,b} beside a reply passes, and a brace the shell expands, even
# with a quoted part inside it, is still refused.
hook 0 "author reply piped to jq '{id,url}'" "$(bash_in "gh api $r59 -f body='Fixed.' | jq '{id,url}'" "$REPO" author)"
hook 0 "author reply beside grep -E 'a{1,3}'" "$(bash_in "grep -E 'a{1,3}' /dev/null; gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook 0 "author reply beside echo '{a,b}'" "$(bash_in "echo '{a,b}'; gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook 0 "author reply beside echo \"{1..3}\" and an escaped \\{a,b}" "$(bash_in "echo \"{1..3}\" \\{a,b}; gh api $r59 -f body='Fixed.'" "$REPO" author)"
hook 0 "author reply beside a brace with its comma quoted" "$(bash_in "echo {set','}; gh api $r59 -f body='Fixed.'" "$REPO" author)"
for r59_on in '{set,} -o history -H' 'set {-H,}' 'export {hist,}chars=%^#' "{'set',} -H" "set {\"-H\",}" "echo '{a,b}'; {set,} -H"; do
  hook_says "author posts a reply piped to jq '{id,url}' beside $r59_on" "$r59_why" "$(bash_in "$r59_on; gh api $r59 -f body='Fixed.' | jq '{id,url}'" "$REPO" author)"
done
# A gh heredoc's delimiter still ends its body once the body is cut, a brace
# in a heredoc a shell runs counts, and so does any brace when the scan fails.
hook 0 "author heredoc reply then echo '{a,b}'" "$(bash_in "gh api $r59 -F body=@- <<'EOF'
Fixed.
EOF
echo '{a,b}'" "$REPO" author)"
hook_says "author runs {set,} -H from a bash heredoc beside a reply" "$r59_why" "$(bash_in "bash <<'X'
{set,} -o history -H
gh api $r59 -f body='Fixed.'
X" "$REPO" author)"
hook_says "author runs {set,} -H beside a reply the scan can't read" "$r59_why" "$(bash_in "echo \$(echo ')'); {set,} -o history -H; gh api $r59 -f body='Fixed.'" "$REPO" author)"
# Under a wrapper the body gh gets isn't the word the hook read, so it isn't cut.
hook 2 "author re-labels through eval with the body re-quoted" "$(bash_in "eval gh api repos/o/r/pulls/3/comments/9/replies -f 'body=\"**now blocking** y\"'" "$REPO" author)"
hook 2 "author re-labels through bash -c with the body re-quoted" "$(bash_in "bash -c 'gh api repos/o/r/pulls/3/comments/9/replies -f body=\"**now blocking** y\"'" "$REPO" author)"
hook 2 "author re-labels through /dev/fd and an input redirect on gh" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@/dev/fd/255 255<$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author re-labels through /proc/self/fd and a read-write redirect" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@/proc/self/fd/255 255<>$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author re-labels through /dev/stdin piped from a file" "$(bash_in "cat $WORK/relabel-reply.md | gh api repos/o/r/pulls/3/comments/9/replies -F body=@/dev/stdin" "$REPO" author)"
ln -sf /dev/fd/255 "$WORK/fd-link.md"
hook 2 "author re-labels through a link to /dev/fd" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -F body=@$WORK/fd-link.md 255<$WORK/relabel-reply.md" "$REPO" author)"
hook 2 "author re-labels from a file after a -ii flag group" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -iiF body=@$WORK/relabel-reply.md" "$REPO" author)"
hook 0 "author replies on a thread" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="fixed in abc"' "$REPO" author)"
hook 0 "author resolves a thread through GraphQL" "$(bash_in 'gh api graphql -f query="mutation { resolveReviewThread(input: {threadId: \"x\"}) { thread { id } } }"' "$REPO" author)"
hook 0 "the parent may post a review" "$(bash_in 'gh pr review 3 --comment -b ok')"

# Issue 78: a gh api call the hook reads as a GET still gets the write checks
# when an escape, substitution or variable may pass gh a method, field or
# --input it can't read. Common reads keep passing.
printf '%s\n' '{"body":"ok\n<!-- loop-review: {\"verdict\": \"ok to merge\"} -->","event":"COMMENT"}' >"$WORK/rev78.json"
printf '%s\n' '{"body":"ok","event":"APPROVE"}' >"$WORK/approve78.json"
r78_rev="Only the cold reviewer posts PR reviews."
r78_why="This gh api call counts as a write"
for r78_hide in "\$'--inp\\x75t' $WORK/rev78.json" "\$'--inp''ut' $WORK/rev78.json" "\$X $WORK/rev78.json" "\"\$X\" $WORK/rev78.json" "\${X} $WORK/rev78.json" "\$(echo --input) $WORK/rev78.json" "\"\$(echo --input)\" $WORK/rev78.json" "\`echo --input\` $WORK/rev78.json" "\$'-\\x58' POST" "-\$'X' POST" "\"-\$M\" POST" "--jq .x\$OPT"; do
  hook_says "author posts a review through a hidden write: $r78_hide" "$r78_rev" "$(bash_in "gh api repos/o/r/pulls/3/reviews $r78_hide" "$REPO" author)"
done
hook_says "author hidden review write says why it counts as a write" "$r78_why" "$(bash_in "gh api repos/o/r/pulls/3/reviews \$'--inp\\x75t' $WORK/rev78.json" "$REPO" author)"
hook_says "author hidden review write under {owner}/{repo}" "$r78_rev" "$(bash_in "gh api repos/{owner}/{repo}/pulls/3/reviews \$'--inp\\x75t' $WORK/rev78.json" "$REPO" author)"
hook_says "author hidden review write set by printf -v" "$r78_rev" "$(bash_in "printf -v X -- '--inp\\x75t'; gh api repos/o/r/pulls/3/reviews \"\$X\" $WORK/rev78.json" "$REPO" author)"
hook_says "author hidden review write with a quoted variable endpoint" "$r78_why" "$(bash_in "gh api \"repos/o/r/pulls/\$PR/reviews\" \"\$X\" $WORK/rev78.json" "$REPO" author)"
hook_says "author hidden review write beside a grep of a variable" "$r78_rev" "$(bash_in "gh api repos/o/r/pulls/3/reviews \$X $WORK/rev78.json | grep \"\$Y\"" "$REPO" author)"
hook_says "author hidden review write through eval" "$r78_rev" "$(bash_in "eval gh api repos/o/r/pulls/3/reviews \"\$X\"" "$REPO" author)"
hook_says "author hidden review write fed by xargs" "$r78_rev" "$(bash_in "echo \"\$X\" | xargs gh api repos/o/r/pulls/3/reviews" "$REPO" author)"
hook_says "author hidden review write with an unquoted substitution in the endpoint" "$r78_why" "$(bash_in "gh api repos/o/r/pulls/\$(echo 3/reviews --input $WORK/rev78.json)" "$REPO" author)"
hook_says "hidden write to a ruleset" "Repo settings, rules, keys and collaborators are the human's" "$(bash_in "gh api repos/o/r/rulesets \$'--inp\\x75t' r.json")"
hook_says "hidden write to a branch ref" "Branch changes through the API are the human's" "$(bash_in "gh api repos/o/r/git/refs/heads/x \$(echo -X DELETE)")"
# PR 99 review: a word that opens with a brace or a glob can become a flag.
for r78_hide in "{--input,$WORK/rev78.json}" "''{-X,PUT}" "{-X,PUT}" "[-]-input $WORK/rev78.json" "?-input $WORK/rev78.json" "*-input $WORK/rev78.json"; do
  hook_says "author posts a review through a brace or glob: $r78_hide" "$r78_rev" "$(bash_in "gh api repos/o/r/pulls/3/reviews $r78_hide" "$REPO" author)"
done
hook_says "merge through a brace that makes -X PUT" "Merge with gh pr merge" "$(bash_in "gh api repos/o/r/pulls/3/merge {-X,PUT}")"
hook_says "ruleset delete through a brace that makes -X DELETE" "Repo settings, rules, keys and collaborators are the human's" "$(bash_in "gh api repos/o/r/rulesets/1 {-X,DELETE}")"
hook_says "branch protection delete through a brace" "Repo settings, rules, keys and collaborators are the human's" "$(bash_in "gh api repos/o/r/branches/main/protection {-X,DELETE}")"
hook 0 "author reads reviews with a glob after the start of a --jq word" "$(bash_in "gh api repos/o/r/pulls/3/reviews --jq .[]?.id" "$REPO" author)"
# PR 99 review: an output redirect's target never reaches gh, so a variable
# in double quotes there doesn't make a read a write. A substitution there
# still runs a command, so it still counts.
for r78_out in '> "$OUT"' '> "/tmp/$X.json"' '2>"$LOG" --jq ".[].id"' '> "${T}/reviews.json"'; do
  hook 0 "author reads reviews into a variable path: $r78_out" "$(bash_in "gh api repos/o/r/pulls/3/reviews $r78_out" "$REPO" author)"
done
hook 0 "reviewer reads reviews into a variable path" "$(bash_in 'gh api repos/o/r/pulls/3/reviews > "$T/reviews.json"' "$REPO" cold-reviewer)"
hook_says "author hidden review write beside a redirect to a variable path" "$r78_rev" "$(bash_in "gh api repos/o/r/pulls/3/reviews > \"\$OUT\" \$'--inp\\x75t' $WORK/rev78.json" "$REPO" author)"
hook_says "author review read redirected into a substitution" "$r78_why" "$(bash_in "gh api repos/o/r/pulls/3/reviews > \"\$(gh api -X POST repos/o/r/pulls/3/reviews --input $WORK/rev78.json)\"" "$REPO" author)"
hook_says "author review read redirected to an unquoted variable" "$r78_why" "$(bash_in 'gh api repos/o/r/pulls/3/reviews > $OUT' "$REPO" author)"
hook_says "reviewer approves through a hidden --input" "Post the review from a file (--input <path>)" "$(bash_in "gh api repos/o/r/pulls/3/reviews \$'--inp\\x75t' $WORK/approve78.json" "$REPO" cold-reviewer)"
hook_says "reviewer hidden write to another endpoint" "The cold reviewer only posts reviews and replies" "$(bash_in "gh api repos/o/r/issues/3/labels \$X l.json" "$REPO" cold-reviewer)"
for r78_read in "--jq '.[].id'" "--jq '.[] | [.id, .state] | @tsv'" "--paginate" "--paginate --jq '.[] | select(.state == \"COMMENTED\") | .id'" "-X GET" "--method GET -f per_page=100" "--jq \".[] | select(.user.login == \\\"\$ME\\\") | .id\"" "-H \"Accept: \$ACCEPT\"" "--jq .[].id | grep -c \"\$ME\"" "--jq .[].id | head -n \"\${N:-3}\"" "> $WORK/reviews78.json"; do
  for r78_ep in repos/o/r/pulls/3/reviews 'repos/{owner}/{repo}/pulls/3/reviews' 'repos/o/r/pulls/$PR/reviews' 'repos/{owner}/{repo}/pulls/${PR}/reviews' '"repos/o/r/pulls/$PR/reviews"' '"repos/o/r/pulls/$(cat pr)/reviews"' 'repos/o/r/pulls/3/reviews?per_page=100'; do
    hook 0 "author reads reviews: gh api $r78_ep $r78_read" "$(bash_in "gh api $r78_ep $r78_read" "$REPO" author)"
  done
done
hook 0 "author reads an issue with a variable in its endpoint and a jq filter" "$(bash_in 'gh api repos/o/r/issues/$N --jq ".title"' "$REPO" author)"
hook 0 "reviewer reads changed files with a quoted variable endpoint" "$(bash_in 'gh api "repos/{owner}/{repo}/pulls/$PR/files" --paginate --jq ".[].filename"' "$REPO" cold-reviewer)"
hook 0 "reviewer reads reviews piped into grep of a variable" "$(bash_in 'gh api repos/o/r/pulls/3/reviews --jq ".[].body" | grep -c "$MARK"' "$REPO" cold-reviewer)"
hook 0 "reads a ruleset with {owner}/{repo}" "$(bash_in "gh api repos/{owner}/{repo}/rulesets --jq '.[].name'")"
# Issue 83: an unquoted glob outside a -f value can expand to a word that names
# a body file (-F body=* is -F body=@relabel.md beside a file of that name).
cp "$WORK/relabel-reply.md" "$REPO/body=@relabel.md"
r83_why="The hard stops can't read this reply's body."
for r83_src in "-F body=*" "-F body=bo?y*" "-F 'body'=*" "--field=body=*" "-F body=[b]*"; do
  hook_says "author names a re-label file through a glob: $r83_src" "$r83_why" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies $r83_src" "$REPO" author)"
done
hook_says "author names a re-label file through a glob piped into xargs" "$r83_why" "$(bash_in "ls body=* | xargs gh api repos/o/r/pulls/3/comments/9/replies -F" "$REPO" author)"
hook_says "author names a GraphQL query file through a glob" "$r83_why" "$(bash_in "gh api graphql -F query=* -f b=x" "$REPO" author)"
hook 0 "author reply with a glob inside a quoted -f value" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed: see *.md and [a-z]?'" "$REPO" author)"
hook 0 "author reply with a glob inside a double-quoted -f value" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed: see *.md."' "$REPO" author)"
hook 0 "author reply with a glob inside an unquoted -f value" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body=Fixed*' "$REPO" author)"
hook 0 "author reply beside an ls of a glob" "$(bash_in 'ls *.md; gh api repos/o/r/pulls/3/comments/9/replies -f body="Fixed."' "$REPO" author)"
hook 0 "author reply with a glob in a quoted --jq" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f body=Fixed. --jq '.[]?.id'" "$REPO" author)"
rm -f "$REPO/body=@relabel.md"

# --- cold reviewer -----------------------------------------------------------------------------

hook 0 "reviewer posts a review from a file" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews --input /tmp/review.json' "$REPO" cold-reviewer)"
hook 0 "reviewer replies on a thread" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="no event=APPROVE here"' "$REPO" cold-reviewer)"
hook 0 "reviewer re-labels a finding" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="**now non-blocking** no longer meets the bar"' "$REPO" cold-reviewer)"
hook 2 "reviewer resolves a thread with resolve-thread.sh" "$(bash_in 'bash ~/.agents/plugins/cold-review/skills/cold-review/resolve-thread.sh https://github.com/o/r/pull/1 5001' "$REPO" cold-reviewer)"
hook 2 "reviewer runs resolve-thread.sh directly" "$(bash_in 'cd /tmp && ./resolve-thread.sh https://github.com/o/r/pull/1 5001' "$REPO" cold-review:cold-reviewer)"
hook 0 "author resolves a thread with resolve-thread.sh" "$(bash_in 'bash plugins/cold-review/skills/cold-review/resolve-thread.sh https://github.com/o/r/pull/1 5001' "$REPO" author)"
hook 0 "reviewer reads with git" "$(bash_in 'git log --oneline -5 && git diff origin/main...HEAD' "$REPO" cold-reviewer)"
hook 0 "reviewer adds a detached worktree" "$(bash_in 'git worktree add --detach /tmp/rv abc123' "$REPO" cold-reviewer)"
# Issue 119: the reviewer tests the PR merged with current main, through a
# trial merge that moves no ref (REVIEW.md step 4); a real merge stays refused.
hook 0 "reviewer fetches main and checks the head has it" "$(bash_in 'git fetch origin main && git merge-base --is-ancestor def456 abc123' "$REPO" cold-reviewer)"
hook 0 "reviewer makes a trial merge tree" "$(bash_in 'git merge-tree --write-tree abc123 def456' "$REPO" cold-reviewer)"
hook 0 "reviewer wraps the trial merge in a commit no branch points to" "$(bash_in 'git commit-tree 0a1b2c -p abc123 -p def456 -m "review: trial merge"' "$REPO" cold-reviewer)"
hook 0 "reviewer gives the trial merge commit an identity on the command line" "$(bash_in 'git -c user.name=cold-review -c user.email=cold-review@invalid commit-tree 0a1b2c -p abc123 -p def456 -m "review: trial merge"' "$REPO" cold-reviewer)"
hook 0 "reviewer fetches the host's trial merge" "$(bash_in 'git fetch origin refs/pull/7/merge' "$REPO" cold-reviewer)"
hook 2 "reviewer merges main into the checkout" "$(bash_in 'git merge --no-commit def456' "$REPO" cold-reviewer)"
# REVIEW.md step 4: a plain clone in a scratch folder under the run's work/ folder, checked and removed.
rv_dir="$RUN/work/task-1/review-1"
hook 0 "reviewer makes its scratch folder under the run's work folder" "$(bash_in "mkdir -p $rv_dir" "$REPO" cold-reviewer)"
hook 0 "reviewer clones the PR's branch into its scratch folder" "$(bash_in "GIT_TERMINAL_PROMPT=0 git clone --branch loop/goal/task-1 https://github.com/o/r.git $rv_dir/repo" "$REPO" cold-reviewer)"
hook 0 "reviewer git-clones on GitHub Enterprise Server" "$(bash_in "GIT_TERMINAL_PROMPT=0 git clone --branch loop/goal/task-1 https://ghe.example.com/o/r.git $rv_dir/repo" "$REPO" cold-reviewer)"
hook_says "reviewer git-clones the PR's branch with no target folder" "a clone with no target folder" "$(bash_in 'GIT_TERMINAL_PROMPT=0 git clone --branch loop/goal/task-1 https://github.com/o/r.git' "$REPO" cold-reviewer)"
# Where git has no credentials for a private repo, REVIEW.md falls back to gh.
hook 0 "reviewer clones the PR's branch with gh into its scratch folder" "$(bash_in "gh repo clone o/r $rv_dir/repo -- --branch loop/goal/task-1" "$REPO" cold-reviewer)"
hook 0 "reviewer clones on GitHub Enterprise Server" "$(bash_in "gh repo clone ghe.example.com/o/r $rv_dir/repo -- --branch loop/goal/task-1" "$REPO" cold-reviewer)"
hook 0 "reviewer reads its clone's head" "$(bash_in "git -C $rv_dir/repo rev-parse HEAD" "$REPO" cold-reviewer)"
hook 0 "reviewer removes its scratch folder" "$(bash_in "rm -rf $rv_dir" "$REPO" cold-reviewer)"
hook_says "reviewer checks out a commit in a clone that isn't there yet" "made by an earlier command" "$(bash_in "git -C $rv_dir/repo checkout --detach abc123" "$REPO" cold-reviewer)"
hook 0 "reviewer names its trial merge with a branch in its own clone" "$(bash_in "git -C $rv_dir/repo branch -f review-merge abc123" "$REPO" cold-reviewer)"
# When the fork is gone: the base repo, the head from refs/pull/<n>/head, a review-head branch and a clone of it.
hook 0 "reviewer clones the base repo when the fork is gone" "$(bash_in "GIT_TERMINAL_PROMPT=0 git clone https://github.com/o/r.git $rv_dir/repo" "$REPO" cold-reviewer)"
hook 0 "reviewer clones the base repo with gh when the fork is gone" "$(bash_in "gh repo clone o/r $rv_dir/repo" "$REPO" cold-reviewer)"
hook 0 "reviewer fetches the PR's head from the base repo" "$(bash_in "git -C $rv_dir/repo fetch origin refs/pull/7/head" "$REPO" cold-reviewer)"
hook 0 "reviewer names the fetched head with a branch in its own clone" "$(bash_in "git -C $rv_dir/repo branch -f review-head FETCH_HEAD" "$REPO" cold-reviewer)"
hook 0 "reviewer clones the fetched head beside its clone" "$(bash_in "git clone --branch review-head $rv_dir/repo $rv_dir/head" "$REPO" cold-reviewer)"
hook 0 "reviewer clones its trial merge beside its clone" "$(bash_in "git clone --branch review-merge $rv_dir/repo $rv_dir/merge" "$REPO" cold-reviewer)"
hook 0 "reviewer runs the tests from its merge clone in one command" "$(bash_in "(cd $rv_dir/merge && bash tests/run.sh)" "$REPO" cold-reviewer)"
# Its branch writes and clones stay out of the loop's repo (#160 review).
mkdir -p "$rv_dir" && git clone -q "$REPO" "$rv_dir/real" 2>/dev/null
# In its own clone it can build the commit a "fails without the fix" check needs (issue 226).
hook 0 "reviewer checks out an older commit in its own clone" "$(bash_in "git -C $rv_dir/real checkout --detach abc123" "$REPO" cold-reviewer)"
hook 0 "reviewer puts an old source file back, commits it and resets, in its own clone" "$(bash_in "git -C $rv_dir/real checkout abc123 -- src/a.sh && git -C $rv_dir/real -c user.name=r -c user.email=r@invalid commit -qm 'old source' && git -C $rv_dir/real reset --hard def456" "$REPO" cold-reviewer)"
hook 0 "reviewer switches, restores and stashes in its own clone" "$(bash_in "git -C $rv_dir/real switch -c trial; git -C $rv_dir/real restore --source abc123 src/a.sh; git -C $rv_dir/real stash" "$REPO" cold-reviewer)"
hook 0 "reviewer stashes one file with stash push in its own clone" "$(bash_in "git -C $rv_dir/real stash push -- src/a.sh" "$REPO" cold-reviewer)"
hook_says "reviewer uses stash push in the loop's checkout" "Run it only in a plain clone of your own" "$(bash_in "git -C $REPO stash push" "$REPO" cold-reviewer)"
hook_says "a stash push, then a push to main" "Push to main" "$(bash_in "git stash push -m wip; git push origin main" "$REPO" author)"
hook_says "reviewer checks out a commit in the loop's checkout" "Run it only in a plain clone of your own" "$(bash_in 'git checkout abc123' "$REPO" cold-reviewer)"
hook 2 "reviewer resets the loop's checkout named with -C" "$(bash_in "git -C $REPO reset --hard abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer checks out in a loop worktree" "$(bash_in "git -C $WORK/loop-goal-task-2 checkout -- a.txt" "$REPO" cold-reviewer)"
hook 2 "reviewer names its clone, then the loop's checkout" "$(bash_in "git -C $rv_dir/real -C $REPO checkout -- a.txt" "$REPO" cold-reviewer)"
hook 2 "reviewer goes up out of its clone to the loop's checkout" "$(bash_in "git -C $rv_dir/real/../../../../../../../.. checkout -- a.txt" "$REPO" cold-reviewer)"
hook 2 "reviewer pushes from its own clone" "$(bash_in "git -C $rv_dir/real push origin HEAD:loop/goal/task-1" "$REPO" cold-reviewer)"
hook 2 "reviewer moves a ref in its own clone with update-ref" "$(bash_in "git -C $rv_dir/real update-ref refs/heads/x abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer checks out with --git-dir and -C its clone" "$(bash_in "git -C $rv_dir/real --git-dir $REPO/.git checkout abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer checks out with an exported GIT_WORK_TREE and -C its clone" "$(bash_in "export GIT_WORK_TREE=$REPO; git -C $rv_dir/real checkout -- a.txt" "$REPO" cold-reviewer)"
hook 2 "reviewer points its clone at the loop's checkout, then checks out" "$(bash_in "git -C $rv_dir/real config core.worktree $REPO; git -C $rv_dir/real checkout -- a.txt" "$REPO" cold-reviewer)"
hook 2 "reviewer checks out in a clone the shell names" "$(bash_in "D=$rv_dir/real; git -C \$D checkout abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer checks out after cd to its clone, with no -C" "$(bash_in "cd $rv_dir/real && git checkout abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer removes its clone's .git, then resets what git finds above it" "$(bash_in "rm -rf $rv_dir/real/.git; git -C $rv_dir/real reset --soft abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer moves its clone's .git away, then checks out" "$(bash_in "mv '$rv_dir/real/.git' $rv_dir/old && git -C $rv_dir/real checkout abc123" "$REPO" cold-reviewer)"
hook 0 "reviewer removes a stale lock in its clone's .git, then resets" "$(bash_in "rm -f $rv_dir/real/.git/index.lock; git -C $rv_dir/real reset --hard abc123" "$REPO" cold-reviewer)"
git clone -q "$REPO" "$rv_dir/moved" 2>/dev/null; git -C "$rv_dir/moved" config core.worktree "$REPO"
hook 2 "reviewer checks out in a clone whose work tree is the loop's checkout" "$(bash_in "git -C $rv_dir/moved checkout -- a.txt" "$REPO" cold-reviewer)"
ln -s "$REPO" "$rv_dir/link"
hook 2 "reviewer checks out through a link to the loop's checkout" "$(bash_in "git -C $rv_dir/link checkout -- a.txt" "$REPO" cold-reviewer)"
git clone -q "$REPO" "$WORK/other-clone" 2>/dev/null
hook 2 "reviewer checks out in a clone outside the run's work folder" "$(bash_in "git -C $WORK/other-clone checkout abc123" "$REPO" cold-reviewer)"
rm -rf "$rv_dir/moved" "$rv_dir/link" "$WORK/other-clone"
hook 0 "reviewer names its trial merge in a real clone of its own" "$(bash_in "git -C $rv_dir/real branch -f review-merge HEAD" "$REPO" cold-reviewer)"
hook 0 "reviewer lists the loop repo's branches" "$(bash_in 'git branch -a --contains abc123' "$REPO" cold-reviewer)"
hook 0 "reviewer reads the loop repo's current branch" "$(bash_in 'git branch --show-current' "$REPO" cold-reviewer)"
hook_says "reviewer moves main in the loop's repo" "git branch here can make, move or delete" "$(bash_in "git -C $REPO branch -f main abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer deletes an author's branch" "$(bash_in 'git branch -D loop/goal/task-1' "$REPO" cold-reviewer)"
hook 2 "reviewer makes a branch in the loop's repo" "$(bash_in 'git branch review-merge abc123' "$REPO" cold-reviewer)"
hook 2 "reviewer makes a branch after cd" "$(bash_in "cd $rv_dir/real && git branch review-merge abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer moves a branch with grouped flags" "$(bash_in 'git branch -fv main abc123' "$REPO" cold-reviewer)"
hook 2 "reviewer moves main naming the repo with --git-dir <path>" "$(bash_in "git --git-dir $REPO/.git branch -f main abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer moves main naming the repo with --work-tree <path>" "$(bash_in "git --work-tree $REPO branch -f main abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer moves main with --git-dir= before -C its clone" "$(bash_in "git --git-dir=$REPO/.git -C $rv_dir/real branch -f main abc123" "$REPO" cold-reviewer)"
hook_says "reviewer moves main with GIT_DIR= and -C its clone" "git branch here can make, move or delete" "$(bash_in "GIT_DIR=$REPO/.git git -C $rv_dir/real branch -f main abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer moves main with env GIT_WORK_TREE=" "$(bash_in "env GIT_WORK_TREE=$REPO git -C $rv_dir/real branch -f main abc123" "$REPO" cold-reviewer)"
hook 0 "reviewer sorts the loop repo's branches, value after a space" "$(bash_in 'git branch --sort -committerdate' "$REPO" cold-reviewer)"
hook 0 "reviewer lists the loop repo's branches in its own format" "$(bash_in "git branch --format '%(refname)'" "$REPO" cold-reviewer)"
hook 2 "reviewer makes a branch with --sort <key> before its name" "$(bash_in 'git branch --sort refname review-merge abc123' "$REPO" cold-reviewer)"
hook 2 "reviewer makes a branch with --format <x> before its name" "$(bash_in 'git branch --format x review-merge abc123' "$REPO" cold-reviewer)"
hook_says "reviewer moves main with an exported GIT_DIR and -C its clone" "git branch here can make, move or delete" "$(bash_in "export GIT_DIR=$REPO/.git; git -C $rv_dir/real branch -f main abc123" "$REPO" cold-reviewer)"
hook 2 "reviewer moves main with GIT_DIR set, then exported, in earlier segments" "$(bash_in "GIT_DIR=$REPO/.git; export GIT_DIR; git -C $rv_dir/real branch -f main abc123" "$REPO" cold-reviewer)"
hook_says "reviewer clones with no target folder" "a clone with no target folder" "$(bash_in 'gh repo clone o/r' "$REPO" cold-reviewer)"
hook_says "reviewer clones with no target, git flags after --" "a clone with no target folder" "$(bash_in 'gh repo clone o/r -- --branch loop/goal/task-1' "$REPO" cold-reviewer)"
hook_says "reviewer clones into the loop's checkout" "a clone into the repo's working tree" "$(bash_in "gh repo clone o/r $REPO/sub" "$REPO" cold-reviewer)"
hook_says "reviewer git-clones into the loop's checkout" "a clone into the repo's working tree" "$(bash_in "git clone --branch main $WORK/origin.git $REPO/sub" "$REPO" cold-reviewer)"
hook_says "reviewer clones with -C the loop's checkout into a relative folder" "a clone into the repo's working tree" "$(bash_in "git -C $REPO clone $WORK/origin.git sub" "$rv_dir" cold-reviewer)"
hook 0 "reviewer clones with -C its scratch folder into a relative folder" "$(bash_in "git -C $rv_dir clone $WORK/origin.git merge" "$rv_dir" cold-reviewer)"
hook 2 "reviewer clones with -C a variable folder" "$(bash_in "git -C \$D clone $WORK/origin.git sub" "$rv_dir" cold-reviewer)"
hook 2 "reviewer git-clones with no target folder" "$(bash_in "git clone $WORK/origin.git" "$REPO" cold-reviewer)"
hook 2 "reviewer clones into a relative folder" "$(bash_in 'gh repo clone o/r sub' "$REPO" cold-reviewer)"
hook 2 "reviewer clones into a variable folder" "$(bash_in 'gh repo clone o/r $D/repo' "$REPO" cold-reviewer)"
hook 0 "reviewer clones into a temp folder" "$(bash_in 'gh repo clone o/r /tmp/rv-160/repo' "$REPO" cold-reviewer)"
hook 0 "an author still makes a branch in the loop's repo" "$(bash_in 'git branch loop/goal/task-2 abc123' "$REPO")"
hook 0 "an author still clones with no target folder" "$(bash_in 'gh repo clone o/r' "$REPO")"
# Issue 169: a hook whose cwd is inside the reviewer's plain clone (its own
# .git, no marker) finds the run of the repo whose loop/ folder holds it, so
# the hard stops hold there as they do in the loop's checkout.
c169=$rv_dir/c169/repo
mkdir -p "$rv_dir/c169" && git clone -q "$WORK/origin.git" "$c169" 2>/dev/null
for a169 in "" cold-reviewer; do
  t169="cwd in a clone under work/ (${a169:-no agent type})"
  hook 2 "$t169: merge" "$(bash_in 'gh pr merge 7 --squash' "$c169" "$a169")"
  hook_says "$t169: push to main by git -C the loop's repo" "Push to main" "$(bash_in "git -C $REPO push origin HEAD:main" "$c169" "$a169")"
  hook_says "$t169: push to main from the clone" "Push to main" "$(bash_in 'git push origin HEAD:main' "$c169" "$a169")"
  hook_says "$t169: remove the run's GOAL.md" "protected file" "$(bash_in "rm $RUN/GOAL.md" "$c169" "$a169")"
  hook_says "$t169: the refusal names the loop repo's marker" "$REPO/.git/loop/active" "$(bash_in 'git push origin HEAD:main' "$c169" "$a169")"
done
hook_says "an author in a clone under work/: merge goes through the merge gate" "Merge gate failed for PR 7" "$(bash_in 'gh pr merge 7 --squash' "$c169" author)"
hook_says "reviewer in its clone: approve" "no approvals" "$(bash_in 'gh pr review 7 --approve' "$c169" cold-reviewer)"
hook_says "reviewer in its clone: merge" "no merges" "$(bash_in 'gh pr merge 7 --squash' "$c169" cold-reviewer)"
hook_says "reviewer in its clone: move main in the loop's repo" "git branch here can make, move or delete" "$(bash_in "git -C $REPO branch -f main abc123" "$c169" cold-reviewer)"
hook_says "reviewer in its clone: clone into the loop's checkout" "a clone into the repo's working tree" "$(bash_in "gh repo clone o/r $REPO/sub" "$c169" cold-reviewer)"
# Its own work in the clone goes on as from the loop's checkout.
hook 0 "reviewer in its clone: names its trial merge with -C the clone" "$(bash_in "git -C $c169 branch -f review-merge HEAD" "$c169" cold-reviewer)"
hook 0 "reviewer in its clone: names its trial merge in the clone it is in" "$(bash_in 'git branch -f review-merge HEAD' "$c169" cold-reviewer)"
hook 0 "reviewer in its clone: reads with git" "$(bash_in 'git log --oneline -5 && git diff origin/main...HEAD' "$c169" cold-reviewer)"
hook 0 "reviewer in its clone: runs the tests" "$(bash_in 'bash tests/run.sh' "$c169" cold-reviewer)"
hook 0 "reviewer in its clone: removes its scratch folder" "$(bash_in "rm -rf $rv_dir/c169" "$c169" cold-reviewer)"
# A run folder that is itself named loop (goal slug loop, the default
# <common>/loop/loop/) is found from a clone under its work/ folder too.
git init -q -b main "$WORK/slug-loop"
sl_run=$WORK/slug-loop/.git/loop/loop
mkdir -p "$sl_run/work/task-1/review-1"
printf '# Goal: loop\n' > "$sl_run/GOAL.md"
echo "$sl_run" > "$WORK/slug-loop/.git/loop/active"
sl_clone=$sl_run/work/task-1/review-1/repo
git clone -q "$WORK/origin.git" "$sl_clone" 2>/dev/null
for a169 in "" cold-reviewer; do
  t169="cwd in a clone under the work/ folder of a run named loop (${a169:-no agent type})"
  hook 2 "$t169: merge" "$(bash_in 'gh pr merge 7 --squash' "$sl_clone" "$a169")"
  hook_says "$t169: push to main from the clone" "Push to main" "$(bash_in 'git push origin HEAD:main' "$sl_clone" "$a169")"
  hook_says "$t169: push to main by git -C the loop's repo" "Push to main" "$(bash_in "git -C $WORK/slug-loop push origin HEAD:main" "$sl_clone" "$a169")"
  hook_says "$t169: the refusal names that repo's marker" "$WORK/slug-loop/.git/loop/active" "$(bash_in 'git push origin HEAD:main' "$sl_clone" "$a169")"
done
hook_says "reviewer in a clone under a run named loop: approve" "no approvals" "$(bash_in 'gh pr review 7 --approve' "$sl_clone" cold-reviewer)"
hook 0 "reviewer in a clone under a run named loop: reads with git" "$(bash_in 'git log --oneline -5' "$sl_clone" cold-reviewer)"
rm -rf "$WORK/slug-loop"
# Only a repo whose own git folder holds the marker counts. A repo elsewhere,
# one under a loop/ folder of a repo with no marker, and one under a work
# tree's loop/ folder that holds a file named active behave as before.
mkdir -p "$WORK/loop/n1" && git init -q -b main "$WORK/loop/n1"
hook 0 "no run: a repo under a folder named loop" "$(bash_in 'git push origin main' "$WORK/loop/n1")"
git init -q -b main "$WORK/nomark"
mkdir -p "$WORK/nomark/.git/loop/runs/goal/work/r" && git init -q -b main "$WORK/nomark/.git/loop/runs/goal/work/r/repo"
hook 0 "no run: a clone under the loop/ folder of a repo with no marker" "$(bash_in 'git push origin main' "$WORK/nomark/.git/loop/runs/goal/work/r/repo")"
mkdir -p "$WORK/nomark/loop/sub" && echo "$RUN" > "$WORK/nomark/loop/active" && git init -q -b main "$WORK/nomark/loop/sub"
hook 0 "no run: a repo under a work tree's loop/ folder with an active file" "$(bash_in 'git push origin main' "$WORK/nomark/loop/sub")"
rm -rf "$WORK/loop" "$WORK/nomark"
rm -rf "$rv_dir"
hook 0 "reviewer writes its review body by heredoc" "$(bash_in "cat > /tmp/review.json <<'JSON'
{\"body\": \"npm run deploy is risky <!-- loop-review: {} -->\"}
JSON" "$REPO" cold-reviewer)"
# Text a command only writes to a file isn't read as the file's target or as
# git commands (issue 229), whatever harmless commands sit beside it.
t229_dir=$RUN/work/123/review-1
t229_text="Changes nothing in .github/workflows/ci.yml or .github/workflows/loop-review.yml => \$x.
The hook refused my
git checkout -- a.txt and git commit, after
git clone https://github.com/o/r
<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0} -->"
t229_wf="A workflow the loop may not write: it names the loop-review check"
t229_git="git checkout can change the repo"
for a229 in cold-review:cold-reviewer author ""; do
  t229="(${a229:-no agent type})"
  hook 0 "a file whose text names a workflow, the marker and git commands, after mkdir $t229" "$(bash_in "mkdir -p $t229_dir && cat > $t229_dir/summary.md <<'EOF'
$t229_text
EOF" "$REPO" "$a229")"
  hook 0 "the same text through tee to a quoted path in a temp folder $t229" "$(bash_in "D=\$(mktemp -d)
tee \"\$D/summary.md\" <<'EOF'
$t229_text
EOF
wc -l \"\$D/summary.md\"" "$REPO" "$a229")"
  hook 0 "the same text after a read of a workflow $t229" "$(bash_in "cat .github/workflows/ci.yml
cat > $t229_dir/summary.md <<'EOF'
$t229_text
EOF" "$REPO" "$a229")"
  hook 0 "a file from an unquoted heredoc that runs nothing $t229" "$(bash_in "cat > $t229_dir/summary.md <<EOF
$(printf '%s' "$t229_text" | tr -d '$')
EOF" "$REPO" "$a229")"
  hook_says "the same text written to a workflow $t229" "$t229_wf" "$(bash_in "mkdir -p .github/workflows && cat > .github/workflows/x.yml <<'EOF'
$t229_text
EOF" "$REPO" "$a229")"
done
hook 0 "the run parent posts a comment from a file with that text" "$(bash_in "cat > /tmp/c.md <<'EOF'
$t229_text
EOF
gh issue comment 3 --body-file /tmp/c.md")"
hook_says "an author posts a file with the marker" "Only the cold reviewer posts a loop-review verdict" "$(bash_in "cat > /tmp/c.md <<'EOF'
$t229_text
EOF
\"gh\" pr comment 3 --body-file /tmp/c.md" "$REPO" author)"
for c229 in "W=.github/workflows; cat > \"\$W/x.yml\"" "cd .github/workflows && cat > x.yml" "cat > /tmp/s.md <<'X'
text
X
tee .github/workflows/x.yml"; do
  hook_says "the marker written to a workflow: $c229" "$t229_wf" "$(bash_in "$c229 <<'EOF'
<!-- loop-review: {} -->
EOF")"
done
for c229 in "cp /tmp/f .github/workflows/x.yml" "python3 /tmp/f" "git apply /tmp/f"; do
  hook_says "a file that names a workflow and the marker, then $c229" "$t229_wf" "$(bash_in "cat > /tmp/f <<'EOF'
$t229_text
EOF
$c229")"
done
for c229 in "bash <<'EOF'" "cat <<'EOF' | bash" "cat > /tmp/f <<EOF"; do
  hook_says "reviewer runs git checkout from a heredoc: $c229" "$t229_git" "$(bash_in "$c229
\$(git checkout main)
EOF" "$REPO" cold-reviewer)"
done
for c229 in "bash /tmp/f" "chmod +x /tmp/f && /tmp/f" ". /tmp/f" "python3 /tmp/f" "git checkout main"; do
  hook_says "reviewer writes a file that names git checkout, then $c229" "$t229_git" "$(bash_in "cat > /tmp/f <<'EOF'
git checkout main
EOF
$c229" "$REPO" cold-reviewer)"
done
hook_says "reviewer writes a file with a cat from another PATH" "$t229_git" "$(bash_in "PATH=/tmp/bin
cat > /tmp/f <<'EOF'
git checkout main
EOF" "$REPO" cold-reviewer)"
# A git hook, git's config or a command a variable names is run by a git or gh
# command beside it (PR 254 review).
for t229 in "cat > .git/hooks/pre-commit" "H=.git/hooks; tee \"\$H/pre-commit\"" "cd .git/hooks && cat > pre-commit" "cat > .husky/pre-commit" "cat >> .git/config" \
  "cat > ~/.config/git/config" "tee \"\$HOME/.config/git/config\"" "cat > \"\$XDG_CONFIG_HOME/git/config\"" "cat > .git/modules/x/config" "cd .git/modules/x && cat > config"; do
  hook_says "a file git runs, then a commit: $t229" "Push to main" "$(bash_in "$t229 <<'EOF'
git push origin main
EOF
git commit -m x" "$REPO" author)"
done
for t229 in "GIT_EXTERNAL_DIFF=/tmp/f.sh git diff" "EDITOR=/tmp/f.sh git commit" "VISUAL=/tmp/f.sh git commit" "GH_EDITOR=/tmp/f.sh gh pr create --editor"; do
  hook_says "a file that a variable then has git or gh run: $t229" "Push to main" "$(bash_in "cat > /tmp/f.sh <<'EOF'
git push origin main
EOF
$t229" "$REPO" author)"
done
hook_says "a push that gh codespace runs" "Push to main" "$(bash_in "gh codespace ssh -c x 'git push origin main'" "$REPO" author)"
hook 0 "a file about a push in a folder named like git's config, then a commit" "$(bash_in "mkdir -p docs/git && cat > docs/git/config.md <<'EOF'
git push origin main
EOF
git add docs && git commit -m x" "$REPO" author)"
hook 0 "a file about a push, then a commit" "$(bash_in "mkdir -p docs && cat > docs/hooks.md <<'EOF'
git push origin main
EOF
git add docs && git commit -m x" "$REPO" author)"
# A backslash at the end of an unquoted heredoc's line joins the delimiter to
# it, so the second heredoc is only text and what follows runs.
for t229 in "foo" "ls "; do
  hook_says "reviewer hides git checkout after a joined delimiter: $t229" "$t229_git" "$(bash_in "cat > /tmp/f <<EOF
$t229\\
EOF
cat > /tmp/g <<EOF2
EOF
git checkout main
EOF2" "$REPO" cold-reviewer)"
done
# Quoted words of a command that doesn't run them aren't git commands, unless
# something in the command may run them.
t229_reply="gh api -X POST repos/o/r/pulls/3/comments/1/replies"
for c229 in "$t229_reply -f body=\"\$(cat <<'EOF'
git checkout -- a.txt was refused; so was
git clone https://github.com/o/r
EOF
)\" --jq .id" "$t229_reply -f body='Refused: \`git checkout main\`; git clone x'" \
  "echo 'The hook refused git checkout -- a.txt' > /tmp/s.md" "printf '%s\\n' 'a; git push' >> /tmp/s.md" \
  "cd /tmp && grep -n 'git checkout main' README.md | head -5" "git status; echo \"then; git checkout main\"" \
  "$t229_reply -H \"X-At: \$(date)\" --input - <<'EOF'
{\"body\": \"refused:
git checkout main\"}
EOF"; do
  hook 0 "reviewer quotes git commands: $c229" "$(bash_in "$c229" "$REPO" cold-reviewer)"
done
for c229 in "bash -c 'git checkout main'" "sh -c 'cd x; git checkout main'" "eval 'git checkout main'" "echo main | xargs git checkout" \
  "env A=1 git checkout main" "sudo git checkout main" "echo \"\$(git checkout main)\"" "$t229_reply -f body=\"\$(git checkout main)\"" \
  "$t229_reply -f body=\"\`git checkout main\`\"" "echo 'git checkout main' | bash" "echo 'git checkout main' > /tmp/f; bash /tmp/f" \
  "echo 'git checkout main' > .git/hooks/post-commit; git status" "echo 'x' && git checkout 'main'" "GH_EDITOR='nice git checkout main' gh pr comment 3 --editor" \
  "printf 'git checkout main' | tee >(sh)" "gh config set pager 'nice git checkout main'" "$t229_reply -f body=\"\$(cat <<EOF
\$(git checkout main)
EOF
)\""; do
  hook_says "reviewer runs git checkout: $c229" "$t229_git" "$(bash_in "$c229" "$REPO" cold-reviewer)"
done
hook 2 "reviewer clones with gh into the loop's repo, in quotes" "$(bash_in "gh repo clone \"o/r\" \"$REPO/x\"" "$REPO" cold-reviewer)"
hook 0 "reviewer clones with gh into a scratch folder, in quotes" "$(bash_in "gh repo clone \"o/r\" \"/tmp/scratch/r\"" "$REPO" cold-reviewer)"
hook 2 "reviewer approves with -f event" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews -f event=APPROVE -f body=ok' "$REPO" cold-reviewer)"
printf '{"event": "APPROVE", "body": "ok"}' > "$WORK/approve.json"
hook 2 "reviewer approves from a file" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews --input $WORK/approve.json" "$REPO" cold-reviewer)"
hook 2 "reviewer approves from a pipe" "$(bash_in 'cat approve.json | gh api -X POST repos/o/r/pulls/3/reviews --input -' "$REPO" cold-reviewer)"
hook 2 "reviewer approves with gh pr review" "$(bash_in 'gh pr review 3 --approve' "$REPO" cold-reviewer)"
hook 2 "reviewer resolves a thread through the API" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/ccr/comments/9/resolve' "$REPO" cold-reviewer)"
hook 2 "reviewer approves through GraphQL" "$(bash_in 'gh api graphql -f query="mutation { addPullRequestReview(input: {pullRequestId: \"x\", event: APPROVE}) { clientMutationId } }"' "$REPO" cold-reviewer)"
hook 2 "reviewer merges" "$(bash_in 'gh pr merge 7 --squash' "$REPO" cold-reviewer)"
hook 2 "reviewer commits" "$(bash_in 'git commit -am fix' "$REPO" cold-reviewer)"
hook 2 "reviewer named the Codex way commits" "$(bash_in 'git commit -am fix' "$REPO" cold_reviewer)"
hook 2 "reviewer named the Codex way edits a file" "$(file_in Edit "$REPO/src/a.ts" cold_reviewer)"
hook 2 "reviewer edits a file" "$(file_in Edit "$REPO/src/a.ts" cold-reviewer)"
hook 0 "reviewer reads a file" "$(file_in Read "$REPO/src/a.ts" cold-reviewer)"
hook 2 "reviewer edits a PR" "$(bash_in 'gh pr edit 3 --title x' "$REPO" cold-reviewer)"

# --- other tools' input shapes -------------------------------------------------------------------

hook 0 "codex apply_patch to a workflow" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/ci.yml\n@@\n-a\n+b\n*** End Patch"}}')"
hook 2 "codex apply_patch adds a write permission to a workflow" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/ci.yml\n@@\n-  contents: read\n+  contents: write\n*** End Patch"}}')"
hook 2 "codex apply_patch adds a workflow with no permissions" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Add File: .github/workflows/n.yml\n+on: [pull_request]\n+jobs: {}\n*** End Patch"}}')"
hook 0 "codex apply_patch adds a workflow with permissions" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Add File: .github/workflows/n.yml\n+on: [pull_request]\n+permissions: read-all\n+jobs: {}\n*** End Patch"}}')"
hook 2 "codex apply_patch moves a file into the workflows folder and adds a risky trigger" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: docs/x.yml\n*** Move to: .github/workflows/x.yml\n@@\n-on: [push]\n+on: [pull_request_target]\n*** End Patch"}}')"
hook 2 "codex apply_patch to loop-review.yml" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/loop-review.yml\n@@\n-a\n+b\n*** End Patch"}}')"
hook 2 "codex apply_patch deletes loop-review.yml" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Delete File: .github/workflows/loop-review.yml\n*** End Patch"}}')"
mkdir -p "$REPO/docs"; printf 'on: [pull_request_target]\npermissions: write-all\nx: a\n' > "$REPO/docs/x.yml"
hook 2 "codex apply_patch moves a risky file into the workflows folder without touching the risky lines" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: docs/x.yml\n*** Move to: .github/workflows/x.yml\n@@\n-x: a\n+x: b\n*** End Patch"}}')"
hook 2 "codex apply_patch moves a file with no permissions into the workflows folder" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: docs/y.yml\n*** Move to: .github/workflows/y.yml\n@@\n-a\n+on: [push]\n*** End Patch"}}')"
rm -f "$REPO/docs/x.yml"
hook 0 "codex apply_patch renames a workflow within the folder" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/a.yml\n*** Move to: .github/workflows/b.yml\n@@\n-      - run: make\n+      - run: make test\n*** End Patch"}}')"
hook 2 "codex apply_patch moves a workflow onto a gate file" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/x.yml\n*** Move to: .github/workflows/auto-approve.yml\n@@\n-a\n+b\n*** End Patch"}}')"
hook 0 "codex apply_patch to source" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: src/a.ts\n@@\n-a\n+b\n*** End Patch"}}')"
hook 2 "cursor shell push to main" "$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeShellExecution", command:"git push origin main", cwd:$d}')" --cursor
hook 2 "cursor read .env" "$(jq -cn --arg d "$REPO" --arg p "$REPO/.env" '{hook_event_name:"beforeReadFile", file_path:$p, cwd:$d}')" --cursor
hook 0 "cursor MCP call with string input" "$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeMCPExecution", tool_name:"search", tool_input:"{\"q\":\"x\"}", cwd:$d}')" --cursor

# Issue 227: only the decider answers a decision, whatever the MCP server is
# called. The rest of the decision tools are the loop's.
mcp_in() { # <event> <tool> [agent type]
  jq -cn --arg d "$REPO" --arg e "$1" --arg t "$2" --arg a "${3:-}" \
    '{hook_event_name:$e, tool_name:$t, cwd:$d, tool_input:{id:"X-D1", chosenOption:"A"}} + (if $a != "" then {agent_type:$a} else {} end)'
}
decider="Only the decider answers a decision. Ask them to answer it in the tracker"
hook_says "MCP answer to a decision" "$decider" "$(mcp_in PreToolUse mcp__Orca__answer_decision)"
hook_says "MCP answer to a decision, server named by the client" "$decider" "$(mcp_in PreToolUse mcp__claude_ai_Orca__answer_decision)"
hook_says "author's MCP answer to a decision" "$decider" "$(mcp_in PreToolUse mcp__Orca__answer_decision author)"
hook 2 "cursor preToolUse answer to a decision" "$(mcp_in preToolUse MCP:answer_decision)" --cursor
hook 2 "cursor beforeMCPExecution answer to a decision" "$(mcp_in beforeMCPExecution answer_decision)" --cursor
hook 0 "no loop run: MCP answer to a decision" "$(mcp_in PreToolUse mcp__Orca__answer_decision | jq -c --arg d "$WORK/plain" '.cwd=$d')"
for t in create_decision get_decision get_decisions list_decisions update_decision cancel_decision reopen_decision acknowledge_decision; do
  hook 0 "MCP $t" "$(mcp_in PreToolUse "mcp__Orca__$t")"
done

out=$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeShellExecution", command:"git push origin main", cwd:$d}' | "$HARNESS/hard-stops.sh" --cursor 2>/dev/null)
if [ "$(printf '%s' "$out" | jq -r .permission)" = deny ]; then ok; else bad "cursor deny JSON" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeShellExecution", command:"ls", cwd:$d}' | "$HARNESS/hard-stops.sh" --cursor 2>/dev/null)
if [ "$(printf '%s' "$out" | jq -r .permission)" = allow ]; then ok; else bad "cursor allow JSON" "$out"; fi

# --- the merge gate, with gh faked ---------------------------------------------------------------

FAKE=$WORK/fake
mkdir -p "$FAKE/bin"
cat > "$FAKE/bin/gh" <<'GH'
#!/usr/bin/env bash
# Answers from files in $FAKE_GH: pr.json, reviews.json (REST reviews), behind, main-runs.json,
# main-workflow-runs.json (main's Actions runs; missing means the read fails),
# main-status (failing status contexts on main, one per line), threads, and the
# others named beside their cases below. JSON responses go through the caller's
# --jq, as gh's do (jq_out). With --paginate,
# main-runs-2.json, main-workflow-runs-2.json and main-status-2 are the second pages.
[ -z "${FAKE_GH_LOG:-}" ] || printf '%s\n' "$*" >> "$FAKE_GH_LOG"
args=("$@")
# jq_out <file>...: prints each recorded response through the caller's --jq,
# as gh does: a string prints raw, null as an empty line, anything else as
# compact JSON. With no --jq, the body prints as it is.
jq_out() {
  local expr="" prev="" a f
  for a in "${args[@]}"; do
    case "$prev" in --jq|-q) expr=$a ;; esac
    case "$a" in --jq=*) expr=${a#--jq=} ;; esac
    prev=$a
  done
  for f in "$@"; do
    if [ -z "$expr" ]; then cat "$f"; continue; fi
    jq -r "($expr) | if type == \"string\" then . elif type == \"null\" then \"\" else tojson end" "$f" || return 1
  done
}
# changes-<sha> files hold a commit's changes against the base (head: changes-abc).
case "$*" in
  # A re-read of mergeability answers from mergeable-again when it exists.
  # Its contents are "MERGEABLE" or "MERGEABLE BEHIND": the answer and an
  # optional merge state status.
  *"pr view"*"--json mergeable,mergeStateStatus") if [ -f "$FAKE_GH/mergeable-again" ]; then
      read -r m s < "$FAKE_GH/mergeable-again"
      printf '{"mergeable":"%s","mergeStateStatus":"%s"}\n' "$m" "${s:-CLEAN}"
    else cat "$FAKE_GH/pr.json"; fi ;;
  # pr-next.json, when it exists, replaces pr.json after this read, so a test can step a PR's checks on.
  *"pr view"*) cat "$FAKE_GH/pr.json"; [ ! -f "$FAKE_GH/pr-next.json" ] || mv "$FAKE_GH/pr-next.json" "$FAKE_GH/pr.json" ;;
  *"/reviews"*) cat "$FAKE_GH/reviews.json" ;;
  *compare*behind_by*) cat "$FAKE_GH/behind" ;;
  # main-since.json: the compare of the PR's head with main (main's commits
  # since the branch point; a read of one of them is the bare /commits/m<N>
  # case below). Missing means the read fails. The caller's --jq applies, as
  # gh does.
  *"compare/abc...main"*)
    expr=""; prev=""
    for a in "$@"; do [ "$prev" != --jq ] || expr=$a; prev=$a; done
    f=main-since.json
    [ -f "$FAKE_GH/$f" ] || exit 1
    jq -r "${expr:-.}" "$FAKE_GH/$f" ;;
  *compare*) all="$*"; sha=${all##*...}; sha=${sha%% *}; cat "$FAKE_GH/changes-$sha" 2>/dev/null || echo "[\"$sha\"]" ;;
  # Another commit's check runs, such as those of the head of the PR whose
  # merge made main's latest commit (pulls-<sha>.json, below): runs-<sha>.json,
  # missing means the read fails. Its statuses: statuses-<sha>.json, missing
  # means none; statuses-fail makes the read fail.
  *"/commits/main/check-runs"*|*actions/runs*)
    case "$*" in *check-runs*) base=main-runs ;; *) base=main-workflow-runs ;; esac
    [ -f "$FAKE_GH/$base.json" ] || { echo "fake gh: no $base.json" >&2; exit 1; }
    pages=("$FAKE_GH/$base.json")
    case "$*" in *--paginate*) [ ! -f "$FAKE_GH/$base-2.json" ] || pages+=("$FAKE_GH/$base-2.json") ;; esac
    jq_out "${pages[@]}" || exit 1 ;;
  *"/commits/"*"/check-runs"*) all="$*"; sha=${all#*/commits/}; sha=${sha%%/*}
    [ -f "$FAKE_GH/runs-$sha.json" ] || exit 1
    jq_out "$FAKE_GH/runs-$sha.json" || exit 1 ;;
  *"/commits/main/status"*)
    # A line with no state is a failing context.
    { cat "$FAKE_GH/main-status"
      case "$*" in *--paginate*) [ ! -f "$FAKE_GH/main-status-2" ] || cat "$FAKE_GH/main-status-2" ;; esac
    } | awk -F'\t' 'NF { print (NF > 1 ? $0 : $1 "\tfailure") }' ;;
  *"/commits/"*"/status"*) [ ! -f "$FAKE_GH/statuses-fail" ] || exit 1; all="$*"; sha=${all#*/commits/}; sha=${sha%%/*}
    f="$FAKE_GH/statuses-$sha.json"; [ -f "$f" ] || { f="$FAKE_GH/no-statuses.json"; echo '{"statuses":[]}' > "$f"; }
    jq_out "$f" || exit 1 ;;
  # main-rules.json and main-prot.json answer the rules and classic protection
  # reads; missing means the read fails, as a 404 or a refused token does.
  # main-rules-2.json is the second page.
  *"/rules/branches/"*) [ -f "$FAKE_GH/main-rules.json" ] || { echo '{"message":"Not Found"}'; exit 1; }; cat "$FAKE_GH/main-rules.json"
    case "$*" in *--paginate*) [ ! -f "$FAKE_GH/main-rules-2.json" ] || cat "$FAKE_GH/main-rules-2.json" ;; esac ;;
  # pulls-<sha>.json: the PRs a commit came from, as the REST API lists them;
  # missing means none. pulls-fail makes the read fail.
  *"/commits/"*"/pulls"*) [ ! -f "$FAKE_GH/pulls-fail" ] || exit 1; all="$*"; sha=${all#*/commits/}; sha=${sha%%/*}
    f="$FAKE_GH/pulls-$sha.json"; [ -f "$f" ] || { f="$FAKE_GH/no-pulls.json"; echo '[]' > "$f"; }
    jq_out "$f" || exit 1 ;;
  # main-commit.json: main's latest commit; missing means sha "mainsha".
  *"/commits/main "*|*"/commits/main") f="$FAKE_GH/main-commit.json"; [ -f "$f" ] || { f="$FAKE_GH/main-commit-default.json"; echo '{"sha":"mainsha"}' > "$f"; }
    jq_out "$f" || exit 1 ;;
  # A bare read of one of main's commits (the compare's newer commits);
  # after the /pulls, /check-runs and /status cases, which read deeper paths.
  *"/commits/m"[0-9]*)
    expr=""; prev=""
    for a in "$@"; do [ "$prev" != --jq ] || expr=$a; prev=$a; done
    all="$*"; sha=${all#*/commits/}; sha=${sha%% *}; f=main-commit-$sha.json
    [ -f "$FAKE_GH/$f" ] || exit 1
    jq -r "${expr:-.}" "$FAKE_GH/$f" ;;
  *"/branches/"*"/protection"*) [ -f "$FAKE_GH/main-prot.json" ] || { echo '{"message":"Branch not protected"}'; exit 1; }; cat "$FAKE_GH/main-prot.json" ;;
  *graphql*) [ -z "${FAKE_GH_REPO_LOG:-}" ] || printf '%s\n' "${GH_REPO:-}" >> "$FAKE_GH_REPO_LOG"
    cat "$FAKE_GH/threads" ;;
  *"/files"*) cat "$FAKE_GH/files.json" ;;
  # pr-list.json: the open PRs with their checks; missing means none.
  # pr-list-fail makes the read fail.
  *"pr list"*statusCheckRollup*) if [ -f "$FAKE_GH/pr-list-fail" ]; then echo 'gh: HTTP 502' >&2; exit 1; fi
    cat "$FAKE_GH/pr-list.json" 2>/dev/null || echo '[]' ;;
  *"pr list"*) : ;;
  *"repo view"*) echo main ;;
  # loop-settings.md: the repo's .loop/settings.md on main; missing means a 404.
  *"commits?path=.loop/settings.md"*) if [ -f "$FAKE_GH/settings-commits-fail" ]; then echo 'gh: API rate limit exceeded (HTTP 403)' >&2; exit 1; fi
    cat "$FAKE_GH/settings-commits" 2>/dev/null || echo 'abc1234 2026-12-13T10:00:00Z loop: drop require-ci' ;;
  *"/contents/.loop/settings.md"*) [ -f "$FAKE_GH/loop-settings.md" ] || { echo '{"message":"Not Found"}'; exit 1; }; cat "$FAKE_GH/loop-settings.md" ;;
  *"/contents/"*) cat "$FAKE_GH/content" ;;
  *) echo "fake gh: unhandled: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$FAKE/bin/gh"
export FAKE_GH=$FAKE
export AGENT_LOOP_MERGEABLE_WAIT=0

good_state() {
  cat > "$FAKE/pr.json" <<'J'
{"number":7,"url":"https://github.com/o/r/pull/7","isDraft":false,"state":"OPEN","baseRefName":"main","headRefOid":"abc",
 "statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"},
                      {"__typename":"StatusContext","context":"loop-review","state":"SUCCESS"}]}
J
  cat > "$FAKE/reviews.json" <<'J'
[{"id":101,"submitted_at":"2026-12-01T10:00:00Z","commit_id":"old","user":{"login":"bot"},"body":"x\n<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->"},
 {"id":102,"submitted_at":"2026-12-01T12:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Summary\n<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 1} -->"},
 {"id":103,"submitted_at":"2026-12-01T13:00:00Z","commit_id":"abc","user":{"login":"author"},"body":"LGTM"}]
J
  rm -f "$FAKE"/changes-* "$FAKE/content" "$FAKE/mergeable-again" "$FAKE/pr-next.json"
  sed -i.bak '/require-up-to-date/d' "$RUN/GOAL.md"
  echo 0 > "$FAKE/behind"
  echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"success"}]}' > "$FAKE/main-runs.json"
  : > "$FAKE/main-status"
  echo '{"workflow_runs":[]}' > "$FAKE/main-workflow-runs.json"
  rm -f "$FAKE/main-runs-2.json" "$FAKE/main-workflow-runs-2.json" "$FAKE/main-status-2"
  rm -f "$FAKE/main-rules.json" "$FAKE/main-rules-2.json" "$FAKE/main-prot.json" "$FAKE"/pulls-*.json "$FAKE"/runs-*.json "$FAKE/main-commit.json" "$FAKE/pr-list.json" "$FAKE/pr-list-fail" "$FAKE"/statuses-*.json "$FAKE/statuses-fail" "$FAKE/pulls-fail"
  sed -i.bak '/gate-main-check/d' "$RUN/GOAL.md"
  echo 0 > "$FAKE/threads"
  printf '%s' '[{"filename":"src/a.ts","status":"modified","changes":2,"patch":"@@ -1 +1 @@\n-a\n+b"}]' > "$FAKE/files.json"
}

gate() {
  local want=$1 desc=$2 out code
  out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "merge gate: $desc (exit $code, want $want)" "$out"; fi
}

good_state; gate 0 "all green"
# Issue 164: the threads query names the PR's repo in GH_REPO, over one the
# caller set, for a gh wrapper that picks a token per repo: <owner>/<repo> on
# github.com, the form such a wrapper reads, and <host>/<owner>/<repo> on
# another host.
good_state; : > "$WORK/gql-repo.log"
GH_REPO=elsewhere/other FAKE_GH_REPO_LOG="$WORK/gql-repo.log" PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" >/dev/null 2>&1
if [ "$(sort -u "$WORK/gql-repo.log")" = o/r ]; then ok; else bad "merge gate: the threads query names the PR's repo in GH_REPO" "$(cat "$WORK/gql-repo.log")"; fi
good_state; : > "$WORK/gql-repo.log"
sed -i.bak 's#https://github.com/o/r/pull/7#https://ghe.example.com/o/r/pull/7#' "$FAKE/pr.json"
GH_REPO=elsewhere/other FAKE_GH_REPO_LOG="$WORK/gql-repo.log" PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" >/dev/null 2>&1
if [ "$(sort -u "$WORK/gql-repo.log")" = ghe.example.com/o/r ]; then ok; else bad "merge gate: on another host the threads query names the host in GH_REPO" "$(cat "$WORK/gql-repo.log")"; fi
good_state; out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 102 ]; then ok; else bad "review-verdict: prints the counted review's id" "$out"; fi
# Issue 73 and docs/decisions/0007: a branch behind main merges when the host
# says it merges without conflicts; "- require-up-to-date: yes" turns the
# rebase rule back on. CI and the review still have to pass.
pr_set() { jq "$@" "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; }
behind_ok() { good_state; echo 3 > "$FAKE/behind"; pr_set --arg m "$1" '. + {mergeable: $m, mergeStateStatus: "CLEAN"}'; }
up_to_date() { printf -- '- require-up-to-date: %s\n' "$1" >> "$RUN/GOAL.md"; }
behind_ok MERGEABLE; gate 0 "behind main, clean, setting unset"
behind_ok MERGEABLE; up_to_date "no [default]"; gate 0 "behind main, clean, require-up-to-date: no"
behind_ok MERGEABLE; up_to_date "nope"; gate 0 "behind main, clean, a setting that isn't a plain yes"
behind_ok MERGEABLE; up_to_date "yes [given]"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'commits behind main. Rebase it'; then ok; else bad "merge gate: behind main, clean, require-up-to-date: yes (exit $code)" "$out"; fi
behind_ok MERGEABLE; up_to_date "Yes [given]"; gate 1 "behind main, clean, require-up-to-date: Yes"
behind_ok CONFLICTING
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'behind main and conflicts with it. Rebase it'; then ok; else bad "merge gate: behind main and conflicting, setting unset (exit $code)" "$out"; fi
behind_ok CONFLICTING; up_to_date "yes [given]"; gate 1 "behind main and conflicting, require-up-to-date: yes"
behind_ok UNKNOWN
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "hasn't said yet whether it merges"; then ok; else bad "merge gate: behind main, mergeability unknown (exit $code)" "$out"; fi
behind_ok UNKNOWN; echo MERGEABLE > "$FAKE/mergeable-again"; gate 0 "behind main, mergeable once the host has worked it out"
behind_ok UNKNOWN; echo CONFLICTING > "$FAKE/mergeable-again"; gate 1 "behind main, conflicting once the host has worked it out"
# Issue 81: main's own rules still require an up-to-date branch, so the host
# reports BEHIND and would refuse the merge the gate allows.
behind_state() { behind_ok MERGEABLE; pr_set --arg s "$1" '. + {mergeStateStatus: $s}'; }
behind_state BEHIND
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'rules still require an up-to-date branch' \
  && printf '%s' "$out" | grep -q 'require-up-to-date: yes'; then ok; else bad "merge gate: behind main whose rules require an up-to-date branch (exit $code)" "$out"; fi
behind_state CLEAN; gate 0 "behind main, clean merge state"
behind_state UNSTABLE; gate 0 "behind main, merge state unstable"
behind_state BLOCKED; gate 0 "behind main, merge state blocked (the host's other rules aren't the gate's)"
behind_ok UNKNOWN; echo "MERGEABLE BEHIND" > "$FAKE/mergeable-again"; gate 1 "behind main, re-read says the rules require up to date"
behind_ok UNKNOWN; echo "MERGEABLE CLEAN" > "$FAKE/mergeable-again"; gate 0 "behind main, re-read says clean"
# The merge state can lag the mergeable answer: read it again, and refuse
# while it stays unknown rather than pass a PR the host may refuse.
behind_state UNKNOWN
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "hasn't said yet whether main's rules let it merge"; then ok; else bad "merge gate: behind main, mergeable, merge state unknown (exit $code)" "$out"; fi
behind_state UNKNOWN; echo "MERGEABLE BEHIND" > "$FAKE/mergeable-again"; gate 1 "behind main, merge state unknown, re-read says behind"
behind_state UNKNOWN; echo "MERGEABLE CLEAN" > "$FAKE/mergeable-again"; gate 0 "behind main, merge state unknown, re-read says clean"
good_state; echo 3 > "$FAKE/behind"; gate 1 "behind main, no mergeable field"
behind_ok MERGEABLE; pr_set '.statusCheckRollup[0].conclusion="FAILURE"'; gate 1 "behind main, clean, failed check"
behind_ok MERGEABLE; pr_set '.statusCheckRollup[0].status="IN_PROGRESS"'; gate 1 "behind main, clean, running check"
behind_ok MERGEABLE; pr_set '.headRefOid="def"'; echo '["changed"]' > "$FAKE/changes-def"; gate 1 "behind main, clean, review on older changes"
behind_ok MERGEABLE; echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; gate 1 "behind main, clean, main red"
good_state; echo null > "$FAKE/behind"; gate 1 "a compare that isn't a number"
# Issue 119: a branch behind main whose CI started before main changed a file
# the PR touches gets a warning, not a refusal.
moved_state() {
  behind_ok MERGEABLE
  pr_set '.statusCheckRollup[0].startedAt="2026-12-01T10:00:00Z" | .statusCheckRollup[1].startedAt="2026-12-01T09:00:00Z"'
  cat > "$FAKE/main-since.json" <<'J'
{"files":[{"filename":"src/a.ts"},{"filename":"docs/b.md"},{"filename":"src/new.ts","previous_filename":"src/old.ts"}],
 "commits":[{"sha":"m1","commit":{"committer":{"date":"2026-12-01T09:30:00Z"}}},
            {"sha":"m2","commit":{"committer":{"date":"2026-12-01T11:00:00Z"}}}]}
J
  echo '{"files":[{"filename":"src/a.ts"}]}' > "$FAKE/main-commit-m1.json"
  echo '{"files":[{"filename":"src/a.ts"},{"filename":"docs/b.md"}]}' > "$FAKE/main-commit-m2.json"
}
moved() {
  local want=$1 pattern=$2 desc=$3
  out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
  if [ "$code" = "$want" ] && { if [ -n "$pattern" ]; then printf '%s\n' "$out" | grep -qE "$pattern"; else ! printf '%s\n' "$out" | grep -q 'main moved'; fi; }; then ok
  else bad "merge gate: $desc (exit $code, want $want)" "$out"; fi
}
moved_state; moved 0 '^main moved: src/a\.ts changed on main after the PR.s CI started \(2026-12-01T10:00:00Z\).*This doesn.t refuse the merge\.$' "main changed a file the PR touches after its CI started: warns and passes"
moved_state; echo '{"files":[{"filename":"docs/b.md"}]}' > "$FAKE/main-commit-m2.json"
moved 0 '' "main changed the PR's file only before its CI started: no warning"
moved_state; jq '.commits[1].commit.committer.date="2026-12-01T09:45:00Z"' "$FAKE/main-since.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/main-since.json"
moved 0 '' "every main commit came before the PR's CI started: no warning"
moved_state; echo '{"files":[{"filename":"docs/b.md"}],"commits":[{"sha":"m2","commit":{"committer":{"date":"2026-12-01T11:00:00Z"}}}]}' > "$FAKE/main-since.json"
moved 0 '' "main changed only files the PR doesn't touch: no warning"
moved_state; rm -f "$FAKE/main-since.json"; moved 0 '' "the compare read fails: no warning, no refusal"
moved_state; rm -f "$FAKE/main-commit-m2.json"; moved 0 '' "a commit read fails: no warning, no refusal"
moved_state; pr_set '.statusCheckRollup |= map(del(.startedAt))'; moved 0 '' "no start time on the PR's CI: no warning"
moved_state; echo 0 > "$FAKE/behind"; moved 0 '' "a branch up to date with main: no warning"
moved_state; printf '%s' '[{"filename":"src/new.ts","previous_filename":"src/old.ts","status":"renamed","changes":0}]' > "$FAKE/files.json"
echo '{"files":[{"filename":"src/new.ts","previous_filename":"src/old.ts"}]}' > "$FAKE/main-commit-m2.json"
moved 0 '^main moved: src/new\.ts' "a renamed file main also changed: warns"
moved_state; pr_set '.statusCheckRollup[0].conclusion="FAILURE"'; moved 1 '^main moved: src/a\.ts' "the warning prints beside a refusal"
moved_state; up_to_date "yes [given]"; moved 1 '' "require-up-to-date: yes already asks for the rebase: no warning"
# Past 20 newer commits the gate reads none of them, and every file main
# changed since the branch point counts. With no main-commit file a read would
# fail and silence the warning, so a warning here shows that none ran.
moved_state; rm -f "$FAKE"/main-commit-*.json
jq -n '{files: [{filename: "src/a.ts"}, {filename: "docs/b.md"}],
  commits: [range(1; 22) | {sha: "m\(.)", commit: {committer: {date: "2026-12-01T11:00:00Z"}}}]}' > "$FAKE/main-since.json"
moved 0 '^main moved: src/a\.ts changed on main' "21 newer commits on main: warns from the compare alone"
jq '.commits |= .[0:20]' "$FAKE/main-since.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/main-since.json"
moved 0 '' "20 newer commits on main: each is read, and a failed read silences the warning"
# More than five shared files: five are named, then "and N more".
moved_state
jq -n '[range(1; 8) | {filename: "src/f\(.).ts", status: "modified", changes: 1}]' > "$FAKE/files.json"
jq -n '{files: [range(1; 8) | {filename: "src/f\(.).ts"}], commits: [{sha: "m2", commit: {committer: {date: "2026-12-01T11:00:00Z"}}}]}' > "$FAKE/main-since.json"
jq -n '{files: [range(1; 8) | {filename: "src/f\(.).ts"}]}' > "$FAKE/main-commit-m2.json"
moved 0 '^main moved: src/f1\.ts, src/f2\.ts, src/f3\.ts, src/f4\.ts, src/f5\.ts and 2 more changed on main' "seven shared files: five named and 2 more"
jq -n '[range(1; 6) | {filename: "src/f\(.).ts", status: "modified", changes: 1}]' > "$FAKE/files.json"
moved 0 '^main moved: src/f1\.ts, src/f2\.ts, src/f3\.ts, src/f4\.ts, src/f5\.ts changed on main' "exactly five shared files: no and-more suffix"
rm -f "$FAKE/main-since.json" "$FAKE"/main-commit-*.json
good_state
good_state; jq '.isDraft=true' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "draft"
good_state; jq '.statusCheckRollup[0].conclusion="FAILURE"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "failed check"
good_state; jq '.statusCheckRollup[0].status="IN_PROGRESS"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "running check"
good_state; jq '.statusCheckRollup=[]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "no checks"
good_state; echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; gate 1 "main red"
# The fix for a red main may merge: labelled main-fix, and main's failing check passed on the PR.
good_state; echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main red, main-fix PR passes main's failing check"
good_state; echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "main red, main-fix PR didn't run main's failing check"
good_state; echo ci/external > "$FAKE/main-status"; gate 1 "main commit status red"
good_state; jq '.statusCheckRollup=[{"__typename":"CheckRun","name":"loop-review-verdict","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","context":"loop-review","state":"SUCCESS"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "only the loop-review checks ran"
good_state; jq '.statusCheckRollup += [{"__typename":"CheckRun","name":"loop-review-verdict","status":"COMPLETED","conclusion":"CANCELLED"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "a cancelled loop-review-verdict run doesn't block"
# PR 180 review: the hand-back job writes only to a commit the PR left, and is
# skipped on most events, so it neither counts as CI nor holds the PR.
good_state; jq '.statusCheckRollup=[{"__typename":"CheckRun","name":"loop-review-handback","status":"COMPLETED","conclusion":"SKIPPED"},{"__typename":"CheckRun","name":"loop-review-verdict","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","context":"loop-review","state":"SUCCESS"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "only the loop-review checks and the hand-back job ran"
good_state; jq '.statusCheckRollup += [{"__typename":"CheckRun","name":"loop-review-handback","status":"COMPLETED","conclusion":"FAILURE"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "a failed loop-review-handback run doesn't block"
good_state; jq '.statusCheckRollup += [{"__typename":"CheckRun","name":"loop-review-handback","status":"IN_PROGRESS"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "a running loop-review-handback run doesn't hold the PR"
# Issue 206: a failing loop-review status set after a clearing review. The
# template's own failures after a pass on a shared commit say to re-run a
# loop-review job, and the gate names the re-run of loop-review-verdict on this
# PR; any other description gets the copy-the-template message; an unreadable
# one gets both. The status read is statuses-abc.json (the head is abc).
lr_after_review() { # <description, or - for no loop-review status in the read>
  good_state
  pr_set '.statusCheckRollup |= map(if .context == "loop-review" then . + {state: "FAILURE", startedAt: "2026-12-01T14:00:00Z"} else . end)'
  if [ "$1" = - ]; then echo '{"statuses":[]}' > "$FAKE/statuses-abc.json"
  else jq -n --arg d "$1" '{statuses: [{context: "ci/other", state: "success", description: "loop-review-verdict passed"}, {context: "loop-review", state: "failure", description: $d}]}' > "$FAKE/statuses-abc.json"; fi
}
# gate_says <text> <description>: the gate refuses and its reasons hold <text>.
gate_says() {
  local out code
  out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1)
  code=$?
  if [ "$code" = 1 ] && printf '%s' "$out" | grep -qF -- "$1"; then ok; else bad "merge gate: $2 (exit $code)" "$out"; fi
}
LR_RERUN="The human re-runs the loop-review-verdict job on this PR (or pushes to it), which sets its verdict again; copying the workflow template in again won't clear it."
LR_COPY="set after the latest review, which clears its current changes. The repo's loop-review workflow is likely older than agent-loop's templates/ci/loop-review.yml"
LR_UNREAD="the gate couldn't read the status's description. If it says to re-run a loop-review job"
# Each failure description the template writes after a pass, with its PR
# numbers filled in, gets the re-run message: the gate and the template agree.
lr_whys=$(grep -E '^ *why="' "$HARNESS/../templates/ci/loop-review.yml" | grep -v 'Not a loop branch' | sed -E 's/^ *why="//; s/"$//; s/\$[a-z_]+/ #9/g')
if [ "$(printf '%s\n' "$lr_whys" | awk 'NF' | wc -l | tr -d ' ')" = 4 ]; then ok; else bad "merge gate: the test finds the template's four failure descriptions after a pass" "$lr_whys"; fi
while IFS= read -r lr_why; do
  [ -n "$lr_why" ] || continue
  case "$lr_why" in *"re-run loop-review-"*) ok ;; *) bad "loop-review.yml: a failure after a pass says to re-run a loop-review job, as the merge gate reads" "$lr_why" ;; esac
  lr_after_review "$lr_why"; gate_says "$LR_RERUN" "a failure the template sets after a pass names the re-run: $lr_why"
done <<LR_WHYS_EOF
$lr_whys
LR_WHYS_EOF
# A description cut at 140 characters still reads as one of them.
lr_after_review "Loop PR #9 #10 #11 #12 #13 #14 #15 #16 #17 #18 #19 #20 #21 #22 #23 #24 #25 #26 #27 #28 #29 #30 may be on this commit: re-run loop-rev"
gate_says "$LR_RERUN" "a cut description of a failure after a pass names the re-run"
lr_after_review "The review was on 1234567; the PR's changes are different now"; gate_says "$LR_COPY" "another failure set after a clearing review names the template copy"
lr_after_review "changes needed: 1 blocking, 0 non-blocking"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1)
if printf '%s' "$out" | grep -qF -- "$LR_COPY" && ! printf '%s' "$out" | grep -qF "loop-review-verdict job on this PR"; then ok; else bad "merge gate: an old-workflow failure doesn't name the re-run" "$out"; fi
lr_after_review -; gate_says "$LR_COPY" "a failure set after a clearing review with no status in the read names the template copy"
lr_after_review "Loop PR #9 may be on this commit: re-run loop-review-verdict on it"; touch "$FAKE/statuses-fail"
gate_says "$LR_UNREAD" "an unreadable description names both fixes"
rm -f "$FAKE/statuses-fail"
good_state; echo '{"check_runs":[{"name":"lint","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs-2.json"; gate 1 "main red on a check run past the first page"
good_state; echo ci/external > "$FAKE/main-status-2"; gate 1 "main red on a commit status past the first page"
good_state; echo ci/external > "$FAKE/main-status"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "main commit status red, main-fix PR never ran that status"
good_state; echo loop-review > "$FAKE/main-status"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main commit status red, main-fix PR passed that status"
# A matrix job's name holds a comma; it must still match the PR's check.
good_state; echo '{"check_runs":[{"name":"test (ubuntu-latest, 20)","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; jq '. + {labels:[{name:"main-fix"}]} | .statusCheckRollup[0].name="test (ubuntu-latest, 20)"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main red on a matrix job, main-fix PR passed it"
# Main's checks: only runs that speak for main's own code count (issue 49).
# Actions runs carry their suite; main-workflow-runs.json maps suites to events.
mainruns() { printf '%s' "$1" > "$FAKE/main-runs.json"; }
wfruns() { printf '%s' "$1" > "$FAKE/main-workflow-runs.json"; }
GA='"app":{"slug":"github-actions"},"head_sha":"m1"'
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"success\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"gate\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"check_suite\":{\"id\":2},$GA},{\"name\":\"label\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":3},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":2,"event":"workflow_run"},{"check_suite_id":3,"event":"pull_request_target"}]}'
gate 0 "main green, with cancelled and failed runs that workflow_run and pull_request_target started"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; gate 1 "main red on a push-started run"
good_state; mainruns "{\"check_runs\":[{\"name\":\"nightly\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"schedule"}]}'; gate 1 "main red on a scheduled run"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; gate 1 "main has a cancelled push-started run and no newer pass"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"completed_at\":\"2026-12-13T08:00:00Z\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"success\",\"completed_at\":\"2026-12-13T08:05:00Z\",\"check_suite\":{\"id\":4},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":4,"event":"workflow_dispatch"}]}'; gate 0 "main's cancelled run passed on a later run of the same check"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"success\",\"completed_at\":\"2026-12-13T08:00:00Z\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"completed_at\":\"2026-12-13T08:05:00Z\",\"check_suite\":{\"id\":4},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":4,"event":"push"}]}'; gate 1 "main's run was cancelled after an earlier run passed"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"completed_at\":\"2026-12-13T08:00:00Z\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"success\",\"completed_at\":\"2026-12-13T08:05:00Z\",\"check_suite\":{\"id\":2},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":2,"event":"workflow_run"}]}'; gate 1 "a later pass from a workflow_run run doesn't clear main's cancelled push run"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":9},$GA}]}"
wfruns '{"workflow_runs":[]}'; gate 1 "main red on an Actions run whose event isn't listed"
good_state; mainruns "{\"check_runs\":[{\"name\":\"gate\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"check_suite\":{\"id\":2},$GA}]}"
rm -f "$FAKE/main-workflow-runs.json"; out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "Couldn't read main's workflow runs"; then ok; else bad "merge gate: unreadable workflow runs count every run and say so (exit $code)" "$out"; fi
good_state; mainruns "{\"check_runs\":[{\"name\":\"gate\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"check_suite\":{\"id\":2},$GA}]}"
printf 'not json' > "$FAKE/main-workflow-runs.json"; gate 1 "workflow runs that won't parse count every run"
good_state; mainruns '{"check_runs":[{"name":"external","status":"completed","conclusion":"cancelled","app":{"slug":"circleci-checks"},"head_sha":"m1","check_suite":{"id":5}}]}'; gate 1 "a cancelled run from another app still counts"
good_state; mainruns '{"check_runs":[{"name":"flaky-e2e","status":"completed","conclusion":"failure","app":{"slug":"circleci-checks"},"head_sha":"m1"}]}'
printf -- '- ignore-main-check: flaky-e2e [given]\n' >> "$RUN/GOAL.md"; gate 0 "a check GOAL.md says to ignore on main"
sed -i.bak '/ignore-main-check/d' "$RUN/GOAL.md"; gate 1 "the same check counts without the GOAL.md line"
good_state; printf 'not json' > "$FAKE/main-runs.json"; gate 1 "main's check runs won't parse"
# A main-fix PR still has to pass what fails on main among the counted runs.
good_state; mainruns "{\"check_runs\":[{\"name\":\"test\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"gate\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"check_suite\":{\"id\":2},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":2,"event":"workflow_run"}]}'
jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main-fix PR passes main's failing check; a cancelled workflow_run gate on main doesn't hold it"

# loop-status.sh counts main's checks the same way.
status_run() {
  local want=$1 desc=$2 out code
  out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/loop-status.sh" "$REPO" 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "loop-status: $desc (exit $code, want $want)" "$out"; fi
}
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"success\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"gate\",\"status\":\"completed\",\"conclusion\":\"cancelled\",\"check_suite\":{\"id\":2},$GA},{\"name\":\"label\",\"status\":\"in_progress\",\"conclusion\":null,\"check_suite\":{\"id\":3},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":2,"event":"workflow_run"},{"check_suite_id":3,"event":"workflow_run"}]}'
status_run 0 "main green, with workflow_run runs cancelled and running"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"in_progress\",\"conclusion\":null,\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; status_run 1 "main's push run still running"
good_state; mainruns "{\"check_runs\":[{\"name\":\"build\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; status_run 1 "main red on a push run"

good_state; echo ci/external > "$FAKE/main-status"; status_run 1 "a failed commit status on main"
good_state; printf 'ci/external\tpending\n' > "$FAKE/main-status"; status_run 1 "a pending commit status on main"
good_state; printf 'ci/external\tsuccess\n' > "$FAKE/main-status"; status_run 0 "a passing commit status on main"
good_state; echo ci/external > "$FAKE/main-status"; printf -- '- ignore-main-check: ci/external [given]\n' >> "$RUN/GOAL.md"
gate 0 "a commit status GOAL.md says to ignore on main"; status_run 0 "loop-status: a commit status GOAL.md says to ignore"
sed -i.bak '/ignore-main-check/d' "$RUN/GOAL.md"

# loop-status.sh compares the run's locked GOAL.md with .loop/settings.md on
# main and flags lines that pin a harness default. None of it counts against done.
settings_out() { out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/loop-status.sh" "$REPO" 2>&1); code=$?; }
good_state; grep -E '^- [a-z-]+:' "$RUN/GOAL.md" > "$FAKE/loop-settings.md"; settings_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'GOAL.md is current' && printf '%s' "$out" | grep -q "marker: .*loop/active"; then ok; else bad "loop-status: GOAL.md matching .loop/settings.md is current (exit $code)" "$out"; fi
printf -- '- require-ci: no [given]\n- deny: `kubectl apply` [given]\n' >> "$FAKE/loop-settings.md"; settings_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'differs: require-ci: GOAL.md has "yes", .loop/settings.md on main has "no" (looser on main: keep GOAL.md' \
  && printf '%s' "$out" | grep -q 'differs: deny: only .loop/settings.md on main has "kubectl apply" (stricter on main)' \
  && printf '%s' "$out" | grep -q 'only when the human edits it'; then ok; else bad "loop-status: a setting changed on main since intake is reported (exit $code)" "$out"; fi
sed -i.bak '/prisma migrate deploy/d' "$FAKE/loop-settings.md"; settings_out
if printf '%s' "$out" | grep -q 'differs: deny: only GOAL.md has "prisma migrate deploy" (looser on main'; then ok; else bad "loop-status: a deny line dropped on main is reported as looser" "$out"; fi
grep -E '^- [a-z-]+:' "$RUN/GOAL.md" > "$FAKE/loop-settings.md"
printf -- '- branch-prefix: loop/ [default]\n' >> "$RUN/GOAL.md"; printf -- '- branch-prefix: loop/ [default]\n' >> "$FAKE/loop-settings.md"; settings_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'pins a default: GOAL.md: branch-prefix: loop/' \
  && printf '%s' "$out" | grep -q 'pins a default: .loop/settings.md on main: branch-prefix: loop/'; then ok; else bad "loop-status: a line that pins a default is reported in both files (exit $code)" "$out"; fi
sed -i.bak '/branch-prefix/d' "$RUN/GOAL.md" "$FAKE/loop-settings.md"
printf -- '- require-up-to-date: yes [default]\n' >> "$RUN/GOAL.md"; printf -- '- require-up-to-date: yes [default]\n' >> "$FAKE/loop-settings.md"; settings_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'stale default: GOAL.md: require-up-to-date: "yes" is marked \[default\], but the harness default is now "no"'; then ok; else bad "loop-status: a default that has since changed is reported (exit $code)" "$out"; fi
sed -i.bak '/require-up-to-date/d' "$RUN/GOAL.md"
printf -- '- require-ci: no [given]\n' >> "$FAKE/loop-settings.md"
printf '%s\n' 'def5678 2026-12-13T11:00:00Z settings: fix a typo' 'abc1234 2026-12-13T10:00:00Z loop: drop require-ci' > "$FAKE/settings-commits"
echo '[{"number":41,"merged_at":"2026-12-13T11:00:00Z","head":{"sha":"h41","ref":"fix-typo"}}]' > "$FAKE/pulls-def5678.json"
echo '[{"number":40,"merged_at":"2026-12-13T10:00:00Z","head":{"sha":"h40","ref":"loop/abc-12"}}]' > "$FAKE/pulls-abc1234.json"; settings_out
if printf '%s' "$out" | grep -q '.loop/settings.md commits on main since the run started' \
  && printf '%s' "$out" | grep -q 'def5678 2026-12-13T11:00:00Z settings: fix a typo (PR #41 from fix-typo)' \
  && printf '%s' "$out" | grep -q 'abc1234 2026-12-13T10:00:00Z loop: drop require-ci (PR #40 from loop/abc-12, a loop branch)'; then ok; else bad "loop-status: every commit to .loop/settings.md since the run started is named, with loop branches marked" "$out"; fi
rm -f "$FAKE/pulls-def5678.json" "$FAKE/pulls-abc1234.json"; settings_out
if printf '%s' "$out" | grep -q 'abc1234 2026-12-13T10:00:00Z loop: drop require-ci (no PR found)'; then ok; else bad "loop-status: a settings commit with no PR says so" "$out"; fi
touch "$FAKE/pulls-fail"; settings_out; rm -f "$FAKE/pulls-fail"
if printf '%s' "$out" | grep -q "abc1234 2026-12-13T10:00:00Z loop: drop require-ci (couldn't read its PR)"; then ok; else bad "loop-status: a settings commit whose PR can't be read says so, not 'no PR found'" "$out"; fi
touch "$FAKE/settings-commits-fail"; settings_out; rm -f "$FAKE/settings-commits-fail"
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q "couldn't read .loop/settings.md's commits on main since the run started .*unknown: gh: API rate limit exceeded" \
  && ! printf '%s' "$out" | grep -q "hasn't changed on main"; then ok; else bad "loop-status: a failed read of the settings commits is said, never as 'hasn't changed' (exit $code)" "$out"; fi
: > "$FAKE/settings-commits"; settings_out
if printf '%s' "$out" | grep -q ".loop/settings.md hasn't changed on main since the run started"; then ok; else bad "loop-status: no settings commits since the run started is said" "$out"; fi
sed -i.bak 's/merging-deploys: no/merging-deploys: yes/' "$RUN/GOAL.md"; printf -- '- reviewer-login: other-bot [given]\n- ignore-main-check: upload [given]\n' >> "$FAKE/loop-settings.md"; settings_out
if printf '%s' "$out" | grep -q 'differs: merging-deploys: GOAL.md has "yes", .loop/settings.md on main has "no" (looser on main' \
  && printf '%s' "$out" | grep -q 'differs: reviewer-login: GOAL.md has "(none)", .loop/settings.md on main has "other-bot" (changes a name the hard stops guard' \
  && printf '%s' "$out" | grep -q 'differs: ignore-main-check: only .loop/settings.md on main has "upload" (looser on main'; then ok; else bad "loop-status: each differing line says whether main's is looser or stricter" "$out"; fi
sed -i.bak 's/merging-deploys: yes/merging-deploys: no/' "$RUN/GOAL.md"; rm -f "$FAKE/settings-commits"
grep -E '^- [a-z-]+:' "$RUN/GOAL.md" > "$FAKE/loop-settings.md"
mv "$RUN/GOAL.md" "$RUN/GOAL.md.away"; settings_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'has no GOAL.md, but the hooks stay on' && printf '%s' "$out" | grep -q 'marker: '; then ok; else bad "loop-status: a marker naming a folder with no GOAL.md is said (exit $code)" "$out"; fi
mv "$RUN/GOAL.md.away" "$RUN/GOAL.md"
rm -f "$FAKE/loop-settings.md"; settings_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q "couldn't read .loop/settings.md on main"; then ok; else bad "loop-status: an unreadable .loop/settings.md is said and doesn't fail (exit $code)" "$out"; fi

# Issue 95: a failed check on main holds merges only if a pull request could
# have caught it: one main's rules require on pull requests, one that also
# shows on the PR, or one a "- gate-main-check:" line names. Any other, such
# as a TestFlight upload that runs only after a merge, is printed as
# report-only. With the rules unreadable or requiring nothing, every failed
# check holds merges, as before.
rules() { printf '%s' "$1" > "$FAKE/main-rules.json"; }
# merged_pr [sha]: main's latest commit (sha "mainsha" unless given) came from
# a merged PR whose head is "prhead"; runs-prhead.json holds that head's runs.
merged_pr() { printf '%s' '[{"number":5,"merged_at":"2026-12-01T10:00:00Z","head":{"sha":"prhead","ref":"loop/t-5"}}]' > "$FAKE/pulls-${1:-mainsha}.json"; }
REQ_TEST='[{"type":"pull_request","parameters":{}},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"test-ios"}]}}]'
upload_red() {
  good_state
  mainruns "{\"check_runs\":[{\"name\":\"test-ios\",\"status\":\"completed\",\"conclusion\":\"success\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"upload\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":2},$GA}]}"
  wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"},{"check_suite_id":2,"event":"push"}]}'
}
gate_out() { out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1); code=$?; }
upload_red; rules "$REQ_TEST"; gate_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -qx 'main: report-only check failing: upload (not required on PRs; LOOP.md: Watching main)'; then ok; else bad "merge gate: a failed check on main that isn't required and isn't on the PR passes and is reported (exit $code)" "$out"; fi
upload_red; gate_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: upload' && printf '%s' "$out" | grep -q "Couldn't read the checks main's rules require"; then ok; else bad "merge gate: with the rules unreadable, every failed check on main refuses and says so (exit $code)" "$out"; fi
upload_red; rules '[{"type":"pull_request","parameters":{}}]'; gate 1 "rules that require no check: every failed check on main refuses"
upload_red; rules '{"message":"Resource not accessible"}'; gate 1 "rules that won't read as a list: every failed check on main refuses"
upload_red; rules "$REQ_TEST"; printf -- '- gate-main-check: upload [given]\n' >> "$RUN/GOAL.md"; gate 1 "a failed check on main that gate-main-check names refuses"
upload_red; rules "$REQ_TEST"; printf -- '- ignore-main-check: upload [given]\n' >> "$RUN/GOAL.md"; gate_out
if [ "$code" = 0 ] && ! printf '%s' "$out" | grep -q 'report-only'; then ok; else bad "merge gate: an ignored check on main is neither gated nor reported (exit $code)" "$out"; fi
sed -i.bak '/ignore-main-check/d' "$RUN/GOAL.md"
good_state; rules "$REQ_TEST"
mainruns "{\"check_runs\":[{\"name\":\"test-ios\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; gate 1 "a failed required check on main refuses"
good_state; rules "$REQ_TEST"; gate 0 "rules read, main green"
# The PR's own check names gate too: "test" runs on the PR, so main's "test" gates.
good_state; rules "$REQ_TEST"
mainruns "{\"check_runs\":[{\"name\":\"test\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; gate 1 "a failed check on main that also runs on the PR refuses"
# Classic protection's required checks count, for a token that can read it.
upload_red; rules '[]'; printf '%s' '{"url":"x","required_status_checks":{"contexts":["test-ios"],"checks":[{"context":"lint"}]}}' > "$FAKE/main-prot.json"; gate 0 "classic protection's required checks: a failed check outside them is report-only"
upload_red; rules '[]'; printf '%s' '{"url":"x","required_status_checks":{"contexts":[],"checks":[{"context":"upload"}]}}' > "$FAKE/main-prot.json"; gate 1 "classic protection requires the failed check on main"
# Commit statuses are sorted the same way.
good_state; rules "$REQ_TEST"; echo deploy/production > "$FAKE/main-status"; gate 0 "a failed commit status on main that isn't required is report-only"
good_state; rules '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ci/external"}]}}]'; echo ci/external > "$FAKE/main-status"; gate 1 "a failed required commit status on main refuses"
# A main-fix PR only has to pass the gating checks, not a report-only one.
upload_red; rules "$REQ_TEST"
mainruns "{\"check_runs\":[{\"name\":\"test\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"upload\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":2},$GA}]}"
jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main-fix PR passes main's gating check; a report-only upload doesn't hold it"
# The refusal for a gating check still prints the report-only line.
upload_red; rules "$REQ_TEST"
mainruns "{\"check_runs\":[{\"name\":\"test-ios\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA},{\"name\":\"upload\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":2},$GA}]}"
gate_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: test-ios\.' && printf '%s' "$out" | grep -q 'report-only check failing: upload'; then ok; else bad "merge gate: a red required check refuses and the report-only check is still reported (exit $code)" "$out"; fi
# loop-status.sh prints the two groups apart, and only a gating failure makes main red.
status_out() { out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/loop-status.sh" "$REPO" 2>&1); code=$?; }
upload_red; rules "$REQ_TEST"; status_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q "report-only, failing (not required on PRs, doesn't hold merges): upload" && ! printf '%s' "$out" | grep -q 'is red'; then ok; else bad "loop-status: a failed report-only check is printed apart and isn't a red main (exit $code)" "$out"; fi
upload_red; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: upload' && printf '%s' "$out" | grep -q "couldn't read the checks main's rules require"; then ok; else bad "loop-status: with the rules unreadable, a failed check makes main red and says so (exit $code)" "$out"; fi
upload_red; rules "$REQ_TEST"; printf -- '- gate-main-check: upload [given]\n' >> "$RUN/GOAL.md"; status_run 1 "a failed check that gate-main-check names makes main red"
good_state; rules "$REQ_TEST"
mainruns "{\"check_runs\":[{\"name\":\"test-ios\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'; status_run 1 "a failed required check makes main red"
upload_red; rules "$REQ_TEST"
mainruns "{\"check_runs\":[{\"name\":\"upload\",\"status\":\"in_progress\",\"conclusion\":null,\"check_suite\":{\"id\":2},$GA}]}"
status_run 1 "a report-only check still running means main isn't done"
good_state; rules "$REQ_TEST"; printf 'deploy/production\tpending\n' > "$FAKE/main-status"; status_run 1 "a pending report-only status means main isn't done"
good_state
# A check skipped on the PR didn't run there, so it doesn't gate.
upload_red; rules "$REQ_TEST"
jq '.statusCheckRollup += [{"__typename":"CheckRun","name":"upload","status":"COMPLETED","conclusion":"SKIPPED"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"
gate 0 "a failed check on main that the PR skipped is report-only"
# A check that ran on the PR whose merge made main's latest commit gates.
upload_red; rules "$REQ_TEST"; merged_pr
printf '%s' '{"check_runs":[{"name":"upload","conclusion":"success"}]}' > "$FAKE/runs-prhead.json"
gate 1 "a failed check on main that ran on the PR merged into it refuses"
upload_red; rules "$REQ_TEST"; merged_pr
printf '%s' '{"check_runs":[{"name":"upload","conclusion":"skipped"},{"name":"test-ios","conclusion":"success"}]}' > "$FAKE/runs-prhead.json"
gate 0 "a failed check on main that the merged PR skipped is report-only"
# Issue 97: the fake serves the REST answers and applies the gate's own jq
# filters, so a typo in either shows. The merged PR is the one with a merged_at,
# wherever it is in the list, and main's latest commit is read from .sha.
pr_upload_ran() { printf '%s' '{"check_runs":[{"name":"upload","conclusion":"success"}]}' > "$FAKE/runs-$1.json"; }
upload_red; rules "$REQ_TEST"; pr_upload_ran prhead; pr_upload_ran openhead
printf '%s' '[{"number":4,"merged_at":null,"head":{"sha":"openhead","ref":"other"}},{"number":5,"merged_at":"2026-12-01T10:00:00Z","head":{"sha":"prhead","ref":"loop/t-5"}}]' > "$FAKE/pulls-mainsha.json"
gate 1 "a failed check that ran on the merged PR listed after an unmerged one refuses"
upload_red; rules "$REQ_TEST"; pr_upload_ran openhead
printf '%s' '[{"number":4,"merged_at":null,"head":{"sha":"openhead","ref":"other"}}]' > "$FAKE/pulls-mainsha.json"
gate 0 "the checks of a PR that holds main's commit but never merged don't gate"
upload_red; rules "$REQ_TEST"; pr_upload_ran prhead; printf '%s' '{"sha":"m2","commit":{"message":"x"}}' > "$FAKE/main-commit.json"; merged_pr m2
gate 1 "the merged PR is found from main's latest commit sha"
upload_red; rules "$REQ_TEST"; pr_upload_ran prhead; printf '%s' '{"sha":"m2","commit":{"message":"x"}}' > "$FAKE/main-commit.json"; merged_pr mainsha
gate 0 "another commit's merged PR doesn't gate main's checks"
# A commit status that ran on the merged PR gates, read through the gate's
# own filter; one that didn't run there stays report-only.
status_red() { good_state; rules "$REQ_TEST"; echo ci/deploy > "$FAKE/main-status"; merged_pr; echo '{"check_runs":[]}' > "$FAKE/runs-prhead.json"; }
status_red; printf '%s' '{"statuses":[{"context":"ci/deploy","state":"success"}]}' > "$FAKE/statuses-prhead.json"; gate_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: ci/deploy'; then ok; else bad "merge gate: a failed status on main that ran on the merged PR refuses (exit $code)" "$out"; fi
status_red; printf '%s' '{"statuses":[{"context":"ci/other","state":"success"}]}' > "$FAKE/statuses-prhead.json"; gate_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'main: report-only check failing: ci/deploy'; then ok; else bad "merge gate: a failed status on main that didn't run on the merged PR is report-only (exit $code)" "$out"; fi
# A failed read of the merged PR's checks can't show that a check is
# report-only, so every failed check holds merges, and the refusal says so.
merged_unread() {
  gate_out
  if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: upload' \
    && printf '%s' "$out" | grep -q "Couldn't read the checks that ran on the PR merged into main, so every failed check on main holds merges"; then ok; else bad "merge gate: $1 makes every failed check on main refuse and says so (exit $code)" "$out"; fi
}
upload_red; rules "$REQ_TEST"; touch "$FAKE/pulls-fail"; merged_unread "a failed read of main's commit's PRs"
upload_red; rules "$REQ_TEST"; merged_pr; merged_unread "a failed read of the merged PR's check runs"
upload_red; rules "$REQ_TEST"; merged_pr; echo '{"check_runs":[]}' > "$FAKE/runs-prhead.json"; touch "$FAKE/statuses-fail"; merged_unread "a failed read of the merged PR's statuses"
upload_red; rules "$REQ_TEST"; echo '{}' > "$FAKE/main-commit.json"; merged_unread "a read of main's commit with no sha"
# The rules are read across pages.
upload_red; rules "$REQ_TEST"
printf '%s' '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"upload"}]}}]' > "$FAKE/main-rules-2.json"
gate 1 "a check required on the rules' second page refuses"
# loop-status.sh sorts with the same PR checks as the gate: those of the PR
# merged into main and those of open loop PRs.
not_required_red() {
  good_state; rules "$REQ_TEST"
  mainruns "{\"check_runs\":[{\"name\":\"test\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite\":{\"id\":1},$GA}]}"
  wfruns '{"workflow_runs":[{"check_suite_id":1,"event":"push"}]}'
}
not_required_red; merged_pr; printf '%s' '{"check_runs":[{"name":"test","conclusion":"success"}]}' > "$FAKE/runs-prhead.json"; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: test'; then ok; else bad "loop-status: a failed check that ran on the PR merged into main makes main red (exit $code)" "$out"; fi
not_required_red; printf '%s' '[{"headRefName":"loop/t-1","statusCheckRollup":[{"__typename":"CheckRun","name":"test","conclusion":"SUCCESS"}]}]' > "$FAKE/pr-list.json"; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: test'; then ok; else bad "loop-status: a failed check that runs on an open loop PR makes main red (exit $code)" "$out"; fi
not_required_red; printf '%s' '[{"headRefName":"loop/t-1","statusCheckRollup":[{"__typename":"CheckRun","name":"test","conclusion":"SKIPPED"}]},{"headRefName":"other/x","statusCheckRollup":[{"__typename":"CheckRun","name":"test","conclusion":"SUCCESS"}]}]' > "$FAKE/pr-list.json"; status_out
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'report-only, failing.*: test'; then ok; else bad "loop-status: a check skipped on loop PRs, or run only on another branch's PR, stays report-only (exit $code)" "$out"; fi
# Issue 97: a failed read of the open PRs can't show a check is report-only,
# so every failed check makes main red, and the status says why.
not_required_red; touch "$FAKE/pr-list-fail"; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: test' && ! printf '%s' "$out" | grep -q 'report-only, failing' \
  && printf '%s' "$out" | grep -q "couldn't read the open PRs' checks, so every failed check makes main red"; then ok; else bad "loop-status: a failed read of the open PRs' checks makes every failed check red and says so (exit $code)" "$out"; fi
not_required_red; printf '%s' 'not json' > "$FAKE/pr-list.json"; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: test' && printf '%s' "$out" | grep -q "couldn't read the open PRs' checks"; then ok; else bad "loop-status: an open-PR list that isn't JSON counts as a failed read (exit $code)" "$out"; fi
# So does a failed read of the PR merged into main.
not_required_red; touch "$FAKE/pulls-fail"; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'main is red: test' && ! printf '%s' "$out" | grep -q 'report-only, failing' \
  && printf '%s' "$out" | grep -q "couldn't read the checks of the PR merged into main, so every failed check makes main red"; then ok; else bad "loop-status: a failed read of the merged PR's checks makes every failed check red and says so (exit $code)" "$out"; fi
not_required_red; merged_pr; status_out
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "couldn't read the checks of the PR merged into main"; then ok; else bad "loop-status: a failed read of the merged PR's check runs counts as a failed read (exit $code)" "$out"; fi
not_required_red; status_out
if ! printf '%s' "$out" | grep -q "couldn't read the checks of the PR merged into main"; then ok; else bad "loop-status: main's commit from no merged PR isn't a failed read" "$out"; fi
good_state

# CI files in the PR: the second look after the hook.
files() { printf '%s' "$1" > "$FAKE/files.json"; }
good_state; files '[{"filename":".github/workflows/lint.yml","status":"added","changes":5,"patch":"@@ -0,0 +1,5 @@\n+on: [pull_request]\n+permissions:\n+  contents: read\n+jobs:\n+  l: {runs-on: ubuntu-latest, steps: [{run: make lint}]}"}]'; gate 0 "a PR that adds a safe workflow"
good_state; files '[{"filename":".github/workflows/lint.yml","status":"added","changes":2,"patch":"@@ -0,0 +1,2 @@\n+on: [pull_request]\n+jobs: {}"}]'; gate 1 "a PR that adds a workflow with no permissions"
good_state; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":2,"patch":"@@ -3 +3 @@\n-  contents: read\n+  statuses: write"}]'; gate 1 "a PR that gives a workflow statuses: write"
good_state; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":2,"patch":"@@ -1,2 +1 @@\n-permissions:\n-  contents: read"}]'; gate 1 "a PR that drops a workflow's permissions"
good_state; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":1,"patch":"@@ -9 +9 @@\n-      - run: make\n+      - run: make test"}]'; gate 0 "a PR that changes a workflow's steps"
good_state; files '[{"filename":".github/workflows/loop-review.yml","status":"modified","changes":1,"patch":"@@ -1 +1 @@\n-a\n+b"}]'; gate 1 "a PR that changes loop-review.yml"
good_state; files '[{"filename":".github/workflows/x.yml","previous_filename":".github/workflows/auto-approve.yml","status":"renamed","changes":0}]'; gate 1 "a PR that renames a gate workflow"
good_state; files '[{"filename":".github/workflows/review-gate.yml","status":"modified","changes":1,"patch":"@@ -1 +1 @@\n-a\n+b"}]'; gate 1 "a PR that changes the engineering review gate workflow"
good_state; files '[{"filename":".github/scripts/review-gate.cjs","status":"modified","changes":1,"patch":"@@ -1 +1 @@\n-a\n+b"}]'; gate 1 "a PR that changes the review gate's script"
good_state; files '[{"filename":".github/scripts/review-gate.test.cjs","status":"modified","changes":1,"patch":"@@ -1 +1 @@\n-a\n+b"}]'; gate 0 "a PR that changes only the review gate script's tests"
good_state; files '[{"filename":".github/workflows/old.yml","status":"removed","changes":9}]'; gate 0 "a PR that deletes a workflow"
good_state; files '[{"filename":".circleci/config.yml","status":"added","changes":1,"patch":"+x"}]'; gate 1 "a PR that changes another CI system"
good_state; files '[{"filename":".github/workflows/big.yml","status":"modified","changes":4000}]'; gate 1 "a PR whose workflow diff the API won't show"
good_state; files '{"message":"Not Found","status":"404"}'; gate 1 "the PR's files won't read"
good_state; printf 'on: [pull_request_target]\npermissions: write-all\n' > "$FAKE/content"; files '[{"filename":".github/workflows/x.yml","previous_filename":"docs/x.yml","status":"renamed","changes":0}]'; gate 1 "a PR that moves a risky file into the workflows folder"
good_state; printf 'on: [pull_request]\npermissions: read-all\n' > "$FAKE/content"; files '[{"filename":".github/workflows/x.yml","previous_filename":".github/workflows/w.yml","status":"renamed","changes":0}]'; gate 0 "a PR that renames a workflow within the folder"
good_state; printf 'on: [pull_request_target]\npermissions: write-all\n' > "$FAKE/content"; files '[{"filename":".github/workflows/x.yml","previous_filename":"docs/x.yml","status":"copied","changes":1,"patch":"@@ -1 +1 @@\n-a\n+permissions: read-all"}]'; gate 1 "a PR that copies a risky file into the workflows folder"
good_state; printf 'on: [pull_request]\npermissions:\n  contents: read\n' > "$FAKE/content"; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":3,"patch":"@@ -1 +1,2 @@\n-permissions: read-all\n+permissions:\n+  contents: read"}]'; gate 0 "a PR that turns read-all into a permissions block"
good_state; echo 2 > "$FAKE/threads"; gate 1 "unresolved threads"
good_state; printf '0\n0\n1\n' > "$FAKE/threads"; gate 1 "an unresolved thread on a later page"
good_state; printf '0\nnull\n' > "$FAKE/threads"; gate 1 "a page of threads that won't read"
good_state; echo '[]' > "$FAKE/reviews.json"; gate 1 "no verdict"
good_state; echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 1, \"nonblocking\": 0} -->"}]' > "$FAKE/reviews.json"; gate 1 "blocking findings"
good_state; echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok\", \"blocking\": 0} -->"}]' > "$FAKE/reviews.json"; gate 1 "malformed verdict"
good_state; echo '[{"id":104,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok\", \"blocking\": 0} -->"}]' > "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'review_id 104'; then ok; else bad "review-verdict: a malformed line names its review_id (exit $code)" "$out"; fi
# A newer review whose marker is badly wrapped is still the latest: no fallback to an older verdict.
good_state; jq '. + [{"id":105,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0}"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'review_id 105'; then ok; else bad "review-verdict: a badly wrapped marker is the latest review (exit $code)" "$out"; fi
# A later review that only mentions loop-review, with no marker, doesn't replace the verdict.
good_state; jq '. + [{"id":106,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"The loop-review verdict above is right."}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 102 ]; then ok; else bad "review-verdict: a plain mention of loop-review isn't a review verdict" "$out"; fi

good_state; jq '. + [{"id":107,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Agree with the loop-review: verdict above."}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 102 ]; then ok; else bad "review-verdict: loop-review: mid-sentence isn't a review verdict" "$out"; fi

good_state; jq '. + [{"id":108,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Two blocking. <!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 108 ]; then ok; else bad "review-verdict: a marker after text on its line still counts" "$out"; fi

# A delta check's line carries its scope; a line without one is a full review.
good_state; jq '. + [{"id":109,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Fixes confirmed. <!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": \"delta\"} -->"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.scope' 2>/dev/null)" = delta ]; then ok; else bad "review-verdict: a delta check's scope is printed" "$out"; fi
good_state; out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.scope' 2>/dev/null)" = full ]; then ok; else bad "review-verdict: a line with no scope is a full review" "$out"; fi
good_state; jq '. + [{"id":110,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": \"quick\"} -->"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
gate 1 "a verdict with an unknown scope won't parse"

for badscope in false null '"Delta"'; do
  good_state; jq --arg sc "$badscope" '. + [{"id":111,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":("<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": " + $sc + "} -->")}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
  gate 1 "a verdict with scope $badscope won't parse"
done

# The CI template copies review-verdict.sh's selection and scope check; keep the two the same.
sel() { grep -E 'select\(\(\.body|match\("<!--|has\("scope"\) then \.scope else "full" end\) \|' "$1" | sed -E 's/^[[:space:]|]+//'; }
if [ -n "$(sel "$HARNESS/review-verdict.sh")" ] && [ "$(sel "$HARNESS/review-verdict.sh")" = "$(sel "$HARNESS/../templates/ci/loop-review.yml")" ]; then ok; else bad "the CI template's review selection matches review-verdict.sh" "$(sel "$HARNESS/review-verdict.sh"; sel "$HARNESS/../templates/ci/loop-review.yml")"; fi

# --- loop-now.sh: the time in the loop's own form ---------------------------------------------

before=$(date -u +"%Y-%m-%d %H:%M UTC")
now=$("$HARNESS/loop-now.sh"); code=$?
after=$(date -u +"%Y-%m-%d %H:%M UTC")
if [ "$code" = 0 ] && printf '%s\n' "$now" | grep -Eqx '[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} UTC' \
  && { [ "$now" = "$before" ] || [ "$now" = "$after" ]; }; then ok; else bad "loop-now: prints the clock's UTC time as YYYY-MM-DD HH:MM UTC (exit $code)" "$now"; fi
if [ "$(printf '%s\n' "$now" | wc -l | tr -d ' ')" = 1 ]; then ok; else bad "loop-now: prints one line" "$now"; fi
"$HARNESS/loop-now.sh" extra >/dev/null 2>&1; code=$?
if [ "$code" = 64 ]; then ok; else bad "loop-now: refuses an argument (exit $code, want 64)"; fi

# --- templates/ci/loop-review.yml's step, run with gh faked ---------------------------------------
# Issue 129: with LOOP_BRANCH_PREFIX set, a PR whose head branch lacks the
# prefix passes at once; unset or empty, every PR is gated as before.

LR=$WORK/lr
mkdir -p "$LR/bin"
# lstep <n>: the workflow's nth run step, the verdict job's first, then the
# hand-back job's.
lstep() {
  awk -v n="$1" '/^        run: \|$/ {c++; if (c == n) on = 1; next} on && /^          / {sub(/^          /, ""); print; next} on && NF {exit}' \
    "$HARNESS/../templates/ci/loop-review.yml"
}
lstep 1 > "$LR/step.sh"
lstep 2 > "$LR/handback.sh"
cat > "$LR/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  # The PR read live: its state from the file "state" and its head commit
  # from "head", or "state-<n>" and "head-<n>" on the nth read since
  # "pr-reads" was cleared; "pr-fails-<n>" makes the nth read fail.
  "api repos/o/r/pulls/7")
    n=$(( $(cat "$LR_DIR/pr-reads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$LR_DIR/pr-reads"
    [ -f "$LR_DIR/pr-fails-$n" ] && exit 1
    st=$(cat "$LR_DIR/state-$n" 2>/dev/null || cat "$LR_DIR/state" 2>/dev/null || echo open)
    hd=$(cat "$LR_DIR/head-$n" 2>/dev/null || cat "$LR_DIR/head" 2>/dev/null || echo abc)
    jq -n --arg ref "$(cat "$LR_DIR/ref")" --arg state "$st" --arg sha "$hd" \
      '{state: $state, head: {sha: $sha, ref: $ref}, base: {ref: "main"}}' ;;
  "api --paginate repos/o/r/pulls/7/reviews?per_page=100") cat "$LR_DIR/reviews.json" ;;
  # The other open PRs on a commit: gh applies --jq, which leaves out PR 7
  # itself, so the fake prints the number and head branch of each from the
  # file "shared" for the head commit abc, or "shared-<commit>" for another,
  # or from "<that file>-<n>" on its nth read since "<that file>-reads" was
  # cleared; "<that file>-fails", or "-fails-<n>" for the nth read, makes the
  # read fail.
  "api --paginate repos/o/r/commits/"*"/pulls?per_page=100 --jq "*)
    c=${3#repos/o/r/commits/}; c=${c%%/*}; [ "$c" = abc ] && f=shared || f=shared-$c
    case "$5" in *'.number != 7'*) ;; *) echo "the PR list doesn't leave out PR 7: $5" >&2; exit 1 ;; esac
    n=$(( $(cat "$LR_DIR/$f-reads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$LR_DIR/$f-reads"
    [ -f "$LR_DIR/$f-fails" ] && exit 1
    [ -f "$LR_DIR/$f-fails-$n" ] && exit 1
    if [ -f "$LR_DIR/$f-$n" ]; then cat "$LR_DIR/$f-$n"; else cat "$LR_DIR/$f" 2>/dev/null; fi; true ;;
  # A status: "status" for the head commit abc, "status-<commit>" for another;
  # the file "fail-status" or "fail-status-<commit>" makes the write fail, and
  # "fail-<that file>-<n>" the nth write since "<that file>-writes" was cleared.
  "api repos/o/r/statuses/"*)
    c=${2#repos/o/r/statuses/}; [ "$c" = abc ] && f=status || f=status-$c
    n=$(( $(cat "$LR_DIR/$f-writes" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$LR_DIR/$f-writes"
    [ -f "$LR_DIR/fail-$f" ] && exit 1
    [ -f "$LR_DIR/fail-$f-$n" ] && exit 1
    printf '%s\n' "$@" > "$LR_DIR/$f" ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
GH
chmod +x "$LR/bin/gh"
# lrun <expected state, or "none" for no status> <description> <head branch> [prefix, or "-" for unset] [media branch variable]
# Runs the verdict job's step. Leaves its output in LR_OUT and its exit code
# in LR_CODE.
lrun() {
  local want=$1 desc=$2 got
  printf '%s' "$3" > "$LR/ref"
  rm -f "$LR/status" "$LR"/status-* "$LR"/shared*-reads
  if [ "${4:--}" = - ]; then
    LR_OUT=$(env -u PREFIX LR_DIR="$LR" PATH="$LR/bin:$PATH" GH_TOKEN=x REPO=o/r PR=7 REVIEWER='' MEDIA="${5:-}" bash "$LR/step.sh" 2>&1)
  else
    LR_OUT=$(LR_DIR="$LR" PATH="$LR/bin:$PATH" GH_TOKEN=x REPO=o/r PR=7 REVIEWER='' PREFIX="$4" MEDIA="${5:-}" bash "$LR/step.sh" 2>&1)
  fi
  LR_CODE=$?
  if [ "$want" = none ]; then
    if [ ! -e "$LR/status" ]; then ok; else bad "loop-review.yml: $desc (a status was set, want none)" "$(cat "$LR/status"; echo "$LR_OUT")"; fi
    return
  fi
  got=$(grep '^state=' "$LR/status" 2>/dev/null | sed 's/^state=//')
  if [ "$got" = "$want" ] && grep -qx 'context=loop-review' "$LR/status"; then ok; else bad "loop-review.yml: $desc (state ${got:-none}, want $want)" "$LR_OUT"; fi
}
if [ -s "$LR/step.sh" ] && grep -q 'statuses/\$sha' "$LR/step.sh"; then ok; else bad "loop-review.yml: the test finds the workflow's run step" "$(cat "$LR/step.sh")"; fi
echo '[]' > "$LR/reviews.json"
lrun failure "no prefix variable: every PR is gated" feature/x
lrun failure "an empty prefix variable gates every PR" feature/x ""
lrun success "a branch without the prefix passes at once" feature/x loop/
lrun failure "a loop branch with no review is gated" loop/goal/task-1 loop/
lrun success "the prefix is plain text, so lo* doesn't match loop/" loop/goal/task-1 'lo*'
lrun failure "a branch that starts with a prefix holding a pattern character is gated" 'lo*/goal/task-1' 'lo*'
lrun success "a branch that holds the prefix later on isn't a loop branch" feature/loop/x loop/
lrun success "a branch without the prefix passes" dependabot/npm_and_yarn/x loop/
if grep -q 'description=Not a loop branch (no loop/ prefix)' "$LR/status"; then ok; else bad "loop-review.yml: a passed non-loop PR says why" "$(cat "$LR/status")"; fi
# PR 162 review: the media branch is the one branch without the prefix the
# hook lets the loop push to, so a PR from it is gated.
lrun failure "a PR from the default media branch is gated" loop-media loop/
lrun failure "a PR from the media branch the variable names is gated" pr-media loop/ pr-media
lrun success "with another media branch named, loop-media isn't the loop's" loop-media loop/ pr-media
lrun success "a branch that only starts with the media branch's name passes" loop-media-x loop/
# PR 162 review: the status sits on the commit, so a PR sharing its head
# commit with a loop PR doesn't pass at once. Round 2: it sets no status at
# all and leaves the loop PR's own, since a failure from this PR's reviews
# would fail a loop PR the review cleared.
printf '9 loop/goal/task-1\n' > "$LR/shared"
lrun none "a PR whose head commit a loop PR shares leaves the loop PR's status" feature/x loop/
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'Loop PR #9 shares head commit abc'; then ok; else bad "loop-review.yml: a PR sharing a loop PR's head commit names it and exits 0 (exit $LR_CODE)" "$LR_OUT"; fi
printf '9 loop-media\n' > "$LR/shared"
lrun none "a PR whose head commit a media branch PR shares leaves its status" feature/x loop/
printf '9 feature/y\n' > "$LR/shared"
lrun success "a PR whose head commit only another non-loop PR shares passes" feature/x loop/
rm -f "$LR/shared"
touch "$LR/shared-fails"
lrun none "when the PRs on the head commit can't be read, no status is set" feature/x loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "Can't read the open PRs"; then ok; else bad "loop-review.yml: an unreadable PR list fails the job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-fails"
# Issue 191: a loop PR that opens on the head commit after the list read, or
# that GitHub's list hadn't caught up with, shows on the read after the pass,
# which fails the commit again so the loop PR's own run sets it.
printf '9 loop/goal/task-1\n' > "$LR/shared-2"
lrun failure "a loop PR that shows on the commit after the pass fails it again" feature/x loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q '::error::Loop PR #9 may be on head commit abc now' \
  && [ "$(cat "$LR/shared-reads")" = 2 ]; then ok; else bad "loop-review.yml: a loop PR that shows on the commit after the pass fails the job and names it (exit $LR_CODE)" "$LR_OUT"; fi
printf '8 feature/z\n' > "$LR/shared-2"
lrun success "a non-loop PR that shows on the commit after the pass leaves it" feature/x loop/
if [ "$LR_CODE" = 0 ]; then ok; else bad "loop-review.yml: a non-loop PR that shows after the pass exits 0 (exit $LR_CODE)" "$LR_OUT"; fi
# PR 196 review: when the failure write after the second read fails too, the
# pass stands, and the error says so rather than that it was failed.
printf '9 loop/goal/task-1\n' > "$LR/shared-2"; touch "$LR/fail-status-2"
lrun success "a failure write that fails after the second read leaves the pass" feature/x loop/
if [ "$LR_CODE" != 0 ] && [ "$(cat "$LR/status-writes")" = 2 ] \
  && printf '%s' "$LR_OUT" | grep -q "::error::Loop PR #9 may be on head commit abc now, and the failure couldn't be set over the pass just set there, so the pass may still stand. Re-run loop-review-verdict on each of those PRs" \
  && ! printf '%s' "$LR_OUT" | grep -q 'failed again'; then ok; else bad "loop-review.yml: a failed failure write after the second read fails the job and says the pass may stand (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-2"; touch "$LR/shared-fails-2"
lrun success "a failure write that fails after an unreadable second read leaves the pass" feature/x loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't read the open PRs on head commit abc again after the pass, and the failure couldn't be set over it, so the pass may still stand. Re-run this job; if it names a loop PR" \
  && ! printf '%s' "$LR_OUT" | grep -q 'failed again'; then ok; else bad "loop-review.yml: a failed failure write after an unreadable second read fails the job and says the pass may stand (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/fail-status-2"
lrun failure "a PR list that won't read after the pass fails the commit again" feature/x loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't read the open PRs on head commit abc again after the pass"; then ok; else bad "loop-review.yml: a PR list that won't read after the pass fails the job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-fails-2"
# Even with a review of its own that blocks, a PR sharing a cleared loop PR's
# head commit can't put the shared status back to failing.
echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 1, \"nonblocking\": 0} -->"}]' > "$LR/reviews.json"
printf '9 loop/goal/task-1\n' > "$LR/shared"
lrun none "a shared PR's own blocking review doesn't touch the loop PR's status" feature/x loop/
rm -f "$LR/shared"
echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0} -->"}]' > "$LR/reviews.json"
lrun success "a loop branch with a clearing review on its head passes" loop/goal/task-1 loop/
lrun success "with no prefix variable, a clearing review still passes" feature/x
echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 1, \"nonblocking\": 0} -->"}]' > "$LR/reviews.json"
lrun failure "a loop branch with blocking findings is gated" loop/goal/task-1 loop/
# Issue 166: a closed PR's verdict step sets no status of its own, whatever
# event started it, and touches no other commit.
echo closed > "$LR/state"
printf '5 feature/y\n' > "$LR/shared"
lrun none "a closed loop PR's verdict step sets no status" loop/goal/task-1 loop/
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'PR #7 is closed'; then ok; else bad "loop-review.yml: a closed PR exits 0 and says why (exit $LR_CODE)" "$LR_OUT"; fi
lrun none "a closed non-loop PR sets no status of its own" feature/x loop/
printf '9 loop/goal/task-1\n' > "$LR/shared"
lrun none "a closed non-loop PR leaves the loop PR's status on a shared commit" feature/x loop/
lrun none "with no prefix variable, a closed PR sets no status" loop/goal/task-1
rm -f "$LR/shared" "$LR/state"
# Issue 166, PR 180 review: the hand-back job hands the commit a loop PR left,
# by closing or by a push, back to the PRs it held there. It is its own job,
# so the review events that follow a push can't cancel it.
# lhand <commit whose status to check, or "none"> <description> <action> <head branch> [prefix, or "-" for unset] [before]
# Runs the hand-back job's step on head commit abc. Leaves its output in
# LR_OUT and its exit code in LR_CODE; "none" wants no status on any commit.
# Read live, the PR is closed on a closed event and open otherwise, on head
# abc, unless the test wrote the files "state" or "head" (and "-<n>" for the
# nth read) itself.
lhand() {
  local want=$1 desc=$2 f wrote=""
  rm -f "$LR/status" "$LR"/status-* "$LR/pr-reads" "$LR"/shared*-reads
  if [ ! -e "$LR/state" ]; then
    wrote=1
    if [ "$3" = closed ]; then echo closed; else echo open; fi > "$LR/state"
  fi
  printf '%s' "$4" > "$LR/ref"
  if [ "${5:--}" = - ]; then
    LR_OUT=$(env -u PREFIX LR_DIR="$LR" PATH="$LR/bin:$PATH" GH_TOKEN=x REPO=o/r PR=7 ACTION="$3" BEFORE="${6:-}" SHA=abc REF="$4" MEDIA='' bash "$LR/handback.sh" 2>&1)
  else
    LR_OUT=$(LR_DIR="$LR" PATH="$LR/bin:$PATH" GH_TOKEN=x REPO=o/r PR=7 ACTION="$3" BEFORE="${6:-}" SHA=abc REF="$4" PREFIX="$5" MEDIA='' bash "$LR/handback.sh" 2>&1)
  fi
  LR_CODE=$?
  [ -z "$wrote" ] || rm -f "$LR/state"
  # "none-check": the caller checks the statuses itself.
  [ "$want" = none-check ] && return
  if [ "$want" = none ]; then
    if [ ! -e "$LR/status" ] && [ ! -e "$LR/status-old" ]; then ok; else bad "loop-review.yml hand-back: $desc (a status was set, want none)" "$(cat "$LR"/status* 2>/dev/null; echo "$LR_OUT")"; fi
    return
  fi
  [ "$want" = abc ] && f=status || f=status-$want
  if grep -qx 'state=success' "$LR/$f" 2>/dev/null && grep -qx 'context=loop-review' "$LR/$f" \
    && grep -q 'description=Not a loop branch (no loop/ prefix)' "$LR/$f"; then ok; else bad "loop-review.yml hand-back: $desc (want success on commit $want)" "$(cat "$LR/$f" 2>/dev/null; echo "$LR_OUT")"; fi
  if [ "$want" = abc ] && [ -e "$LR/status-old" ]; then bad "loop-review.yml hand-back: $desc (a status was set on the event's old commit too)" "$LR_OUT"; fi
  if [ "$want" != abc ] && [ -e "$LR/status" ]; then bad "loop-review.yml hand-back: $desc (a status was set on the new head too)" "$LR_OUT"; fi
}
if [ -s "$LR/handback.sh" ] && grep -q 'statuses/\$old' "$LR/handback.sh"; then ok; else bad "loop-review.yml: the test finds the hand-back job's run step" "$(cat "$LR/handback.sh")"; fi
# The two steps define the same loop branch and PR list, or one could count a
# PR as the loop's that the other doesn't.
lhelpers() { awk '/^(loop_branch|open_prs_on)\(\) \{$/ {on = 1} on {print} on && /^\}$/ {on = 0}' "$1"; }
if [ -n "$(lhelpers "$LR/step.sh")" ] && [ "$(lhelpers "$LR/step.sh")" = "$(lhelpers "$LR/handback.sh")" ]; then ok; else bad "loop-review.yml: the verdict and hand-back steps define loop_branch and open_prs_on the same way" "$(lhelpers "$LR/step.sh"; echo ---; lhelpers "$LR/handback.sh")"; fi
# Closing.
printf '5 feature/y\n' > "$LR/shared"
lhand abc "a closed loop PR passes the non-loop PR it held on its head commit" closed loop/goal/task-1 loop/
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'success on commit abc, which this PR left when it closed, for PR #5'; then ok; else bad "loop-review.yml hand-back: a closed loop PR names the PR it passed (exit $LR_CODE)" "$LR_OUT"; fi
lhand abc "a closed media branch PR passes the PR it held" closed loop-media loop/
printf '5 feature/y\n6 loop-media\n' > "$LR/shared"
lhand none "a closed loop PR leaves the status while another loop PR is on the commit" closed loop/goal/task-1 loop/
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'Loop PR #6 is still on commit abc'; then ok; else bad "loop-review.yml hand-back: a closed loop PR names the loop PR still on the commit (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared"
lhand none "a closed loop PR alone on its commit sets no status" closed loop/goal/task-1 loop/
if [ "$LR_CODE" = 0 ]; then ok; else bad "loop-review.yml hand-back: a closed loop PR alone on its commit exits 0 (exit $LR_CODE)" "$LR_OUT"; fi
printf '9 loop/goal/task-1\n5 feature/y\n' > "$LR/shared"
lhand none "a closed non-loop PR hands nothing back" closed feature/x loop/
lhand none "with no prefix variable, a closed PR hands nothing back" closed loop/goal/task-1
lhand none "with an empty prefix variable, a closed PR hands nothing back" closed loop/goal/task-1 ""
rm -f "$LR/shared"
touch "$LR/shared-fails"
lhand none "a closed loop PR that can't read the PRs on its commit sets no status" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't read the open PRs on commit abc"; then ok; else bad "loop-review.yml hand-back: an unreadable PR list on closing fails the job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-fails"
printf '5 feature/y\n' > "$LR/shared"; touch "$LR/fail-status"
lhand none "a closed loop PR whose status write fails sets none" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't set the loop-review status on commit abc"; then ok; else bad "loop-review.yml hand-back: a failed status write on closing fails the job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/fail-status" "$LR/shared"
# A push: the loop PR's old head is the event's "before" commit.
printf '5 feature/y\n' > "$LR/shared-old"
lhand old "a pushed loop PR passes the non-loop PR it held on its old head" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'success on commit old, which this PR left for a new commit, for PR #5'; then ok; else bad "loop-review.yml hand-back: a pushed loop PR names the PR it passed on its old head (exit $LR_CODE)" "$LR_OUT"; fi
printf '5 feature/y\n9 loop/goal/task-2\n' > "$LR/shared-old"
lhand none "a pushed loop PR leaves its old head's status while another loop PR is on it" synchronize loop/goal/task-1 loop/ old
printf '5 feature/y\n' > "$LR/shared-old"
lhand none "a pushed non-loop PR doesn't touch its old head" synchronize feature/x loop/ old
lhand none "with no prefix variable, a push hands no commit back" synchronize loop/goal/task-1 - old
touch "$LR/shared-old-fails"
lhand none "a pushed loop PR that can't read its old head's PRs sets nothing there" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't read the open PRs on commit old"; then ok; else bad "loop-review.yml hand-back: an unreadable old head fails the hand-back job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-old-fails"
touch "$LR/fail-status-old"
lhand none "a pushed loop PR whose status write on its old head fails sets none" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't set the loop-review status on commit old"; then ok; else bad "loop-review.yml hand-back: a failed status write on a push fails the hand-back job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/fail-status-old"
printf '5 feature/y\n' > "$LR/shared"
lhand none "a push event whose old head is the current head hands nothing back" synchronize loop/goal/task-1 loop/ abc
lhand none "a push event with no old head hands nothing back" synchronize loop/goal/task-1 loop/
rm -f "$LR/shared"
lhand none "a review event hands no old head back" submitted loop/goal/task-1 loop/ old
lhand none "an opened event hands nothing back" opened loop/goal/task-1 loop/ old
rm -f "$LR/shared-old"
# PR 180 round 2: the list leaves the PR out by number, so the hand-back reads
# the PR live first, and hands nothing back while it is open on the commit it
# left again: reopened before the closed event's run, pushed back to its old
# commit, or a re-run of the job after either.
printf '5 feature/y\n' > "$LR/shared"
echo open > "$LR/state"
lhand none "a closed loop PR reopened on its commit hands nothing back" closed loop/goal/task-1 loop/
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'Loop PR #7 is open on commit abc again'; then ok; else bad "loop-review.yml hand-back: a reopened loop PR says it is on the commit again and exits 0 (exit $LR_CODE)" "$LR_OUT"; fi
echo def > "$LR/head"
lhand abc "a closed loop PR reopened and pushed on hands its old head back" closed loop/goal/task-1 loop/
rm -f "$LR/state" "$LR/head" "$LR/shared"
printf '5 feature/y\n' > "$LR/shared-old"
echo old > "$LR/head"
lhand none "a loop PR pushed back to the commit it left hands nothing back" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" = 0 ] && printf '%s' "$LR_OUT" | grep -q 'Loop PR #7 is open on commit old again'; then ok; else bad "loop-review.yml hand-back: a loop PR pushed back says it is on the commit again and exits 0 (exit $LR_CODE)" "$LR_OUT"; fi
echo closed > "$LR/state"
lhand old "a loop PR closed on the commit it was pushed back to still hands the push's old head back" synchronize loop/goal/task-1 loop/ old
rm -f "$LR/state" "$LR/head"
touch "$LR/pr-fails-1"
lhand none "a hand-back that can't read its PR live sets no status" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't read loop PR #7, so commit old"; then ok; else bad "loop-review.yml hand-back: an unreadable PR fails the hand-back job (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/pr-fails-1"
# Back on the commit while the job ran: the pass it set there is failed again.
echo old > "$LR/head-2"
lhand none-check "a loop PR pushed back while its hand-back ran" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" != 0 ] && grep -qx 'state=failure' "$LR/status-old" 2>/dev/null && grep -qx 'context=loop-review' "$LR/status-old" \
  && [ ! -e "$LR/status" ] && printf '%s' "$LR_OUT" | grep -q '::error::Loop PR #7 may be on commit old now'; then ok; else bad "loop-review.yml hand-back: a loop PR back on the commit after the pass fails that commit again and the job (exit $LR_CODE)" "$(cat "$LR/status-old" 2>/dev/null; echo "$LR_OUT")"; fi
rm -f "$LR/head-2"
touch "$LR/pr-fails-2"
lhand none-check "a hand-back that can't read its PR after the pass" synchronize loop/goal/task-1 loop/ old
if [ "$LR_CODE" != 0 ] && grep -qx 'state=failure' "$LR/status-old" 2>/dev/null; then ok; else bad "loop-review.yml hand-back: a PR that won't read after the pass fails that commit again and the job (exit $LR_CODE)" "$(cat "$LR/status-old" 2>/dev/null; echo "$LR_OUT")"; fi
rm -f "$LR/pr-fails-2" "$LR/shared-old"
# Issue 191: a second loop PR that opens on the commit between the list read
# and the write, or that GitHub's list hadn't caught up with, shows on the read
# after the pass, which fails the commit again so its own run sets it.
printf '5 feature/y\n' > "$LR/shared"
printf '5 feature/y\n8 loop/goal/task-2\n' > "$LR/shared-2"
lhand none-check "a second loop PR that opens on the commit while the hand-back ran" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && grep -qx 'state=failure' "$LR/status" 2>/dev/null && grep -qx 'context=loop-review' "$LR/status" \
  && [ "$(cat "$LR/shared-reads")" = 2 ] && printf '%s' "$LR_OUT" | grep -q '::error::Loop PR #8 may be on commit abc now, so the pass just set there for PR #5 was failed again'; then ok; else bad "loop-review.yml hand-back: a second loop PR on the commit after the pass fails that commit again and the job (exit $LR_CODE)" "$(cat "$LR/status" 2>/dev/null; echo "$LR_OUT")"; fi
printf '5 feature/y\n6 loop-media\n' > "$LR/shared-2"
lhand none-check "a media branch PR that opens on the commit while the hand-back ran" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && grep -qx 'state=failure' "$LR/status" 2>/dev/null; then ok; else bad "loop-review.yml hand-back: a media branch PR on the commit after the pass fails that commit again (exit $LR_CODE)" "$(cat "$LR/status" 2>/dev/null; echo "$LR_OUT")"; fi
printf '5 feature/y\n8 feature/z\n' > "$LR/shared-2"
lhand abc "a non-loop PR that opens on the commit while the hand-back ran leaves the pass" closed loop/goal/task-1 loop/
if [ "$LR_CODE" = 0 ]; then ok; else bad "loop-review.yml hand-back: a non-loop PR on the commit after the pass exits 0 (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-2"
touch "$LR/shared-fails-2"
lhand none-check "a hand-back whose PR list won't read after the pass" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && grep -qx 'state=failure' "$LR/status" 2>/dev/null \
  && printf '%s' "$LR_OUT" | grep -q "::error::Can't read the open PRs on commit abc again after the pass set there for PR #5"; then ok; else bad "loop-review.yml hand-back: a PR list that won't read after the pass fails that commit again and the job (exit $LR_CODE)" "$(cat "$LR/status" 2>/dev/null; echo "$LR_OUT")"; fi
# PR 196 review: when the failure write after the second read fails too, the
# pass for PR 5 stands, and the error says so rather than that it was failed.
rm -f "$LR/shared-fails-2"
printf '5 feature/y\n8 loop/goal/task-2\n' > "$LR/shared-2"; touch "$LR/fail-status-2"
lhand abc "a failure write that fails after the hand-back's second read leaves the pass" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && [ "$(cat "$LR/status-writes")" = 2 ] \
  && printf '%s' "$LR_OUT" | grep -q "::error::Loop PR #8 may be on commit abc now, and the failure couldn't be set over the pass just set there for PR #5, so the pass may still stand. Re-run loop-review-verdict on each of those PRs" \
  && ! printf '%s' "$LR_OUT" | grep -q 'failed again'; then ok; else bad "loop-review.yml hand-back: a failed failure write after the second read fails the job and says the pass may stand (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-2"; touch "$LR/shared-fails-2"
lhand abc "a failure write that fails after the hand-back's unreadable second read leaves the pass" closed loop/goal/task-1 loop/
if [ "$LR_CODE" != 0 ] && printf '%s' "$LR_OUT" | grep -q "::error::Can't read the open PRs on commit abc again after the pass set there for PR #5, and the failure couldn't be set over it, so the pass may still stand. Re-run this job; if it names a loop PR still on that commit" \
  && ! printf '%s' "$LR_OUT" | grep -q 'failed again'; then ok; else bad "loop-review.yml hand-back: a failed failure write after an unreadable second read fails the job and says the pass may stand (exit $LR_CODE)" "$LR_OUT"; fi
rm -f "$LR/shared-fails-2" "$LR/fail-status-2" "$LR/shared"
# The wiring the steps can't test: the events that start the workflow, the
# hand-back job's event fields and condition, and the concurrency group that
# only the verdict job is in (PR 180 review).
LRY=$HARNESS/../templates/ci/loop-review.yml
lyaml() { if grep -qxF -- "$2" "$LRY"; then ok; else bad "loop-review.yml: $1" "want the line: $2"; fi; }
lyaml "pull_request runs on closed and synchronize" '    types: [opened, synchronize, reopened, closed]'
lyaml "the hand-back step reads the event's action" '          ACTION: ${{ github.event.action }}'
lyaml "the hand-back step reads the commit a push left" '          BEFORE: ${{ github.event.before }}'
lyaml "the hand-back step reads the PR's head commit from the event" '          SHA: ${{ github.event.pull_request.head.sha }}'
lyaml "the hand-back step reads the PR's head branch from the event" '          REF: ${{ github.event.pull_request.head.ref }}'
lyaml "the hand-back job runs on a PR's closed and synchronize events" "    if: github.event_name == 'pull_request' && (github.event.action == 'closed' || github.event.action == 'synchronize')"
lyaml "the hand-back job is named as the merge gate leaves it out" '    name: loop-review-handback'
lyaml "the verdict job is in the per-PR group" '      group: loop-review-${{ github.event.pull_request.number }}'
if [ "$(grep -c '^ *concurrency:' "$LRY")" = 1 ] && grep -qx '    concurrency:' "$LRY" \
  && [ "$(awk '/^  handback:$/ {on = 1} on && /concurrency:/ {print}' "$LRY")" = "" ]; then ok; else bad "loop-review.yml: only the verdict job is in a concurrency group, so nothing cancels a hand-back" "$(grep -n 'concurrency\|^  [a-z]*:$' "$LRY")"; fi
if [ "$(awk '/^  handback:$/ {on = 1} on && /^      - name: / {n++} END {print n + 0}' "$LRY")" = 1 ] \
  && awk '/^  handback:$/ {on = 1} on' "$LRY" | grep -qx '        run: |'; then ok; else bad "loop-review.yml: the hand-back job is the one step the test runs as handback.sh" "$(awk '/^  handback:$/ {on = 1} on' "$LRY")"; fi

# --- wait-checks.sh: waits for one PR's CI, then exits -----------------------------------------

# waitc <expected-exit> <expected line, as a grep -E pattern> <description> [timeout]
# The timeout defaults to 60 seconds, so a pass, which takes two reads, never runs out of time.
waitc() {
  local out code
  out=$(PATH="$FAKE/bin:$PATH" AGENT_LOOP_CHECKS_INTERVAL=0 AGENT_LOOP_CHECKS_TIMEOUT="${4:-60}" "$HARNESS/wait-checks.sh" 7 "$REPO" 2>&1)
  code=$?
  if [ "$code" = "$1" ] && printf '%s\n' "$out" | grep -qE "$2"; then ok; else bad "wait-checks: $3 (exit $code, want $1)" "$out"; fi
}
rollup() { jq --argjson r "$1" '.statusCheckRollup=$r' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; }
good_state; waitc 0 '^checks 7 abc passed 1$' "every check passed; the loop-review status doesn't count"
good_state; rollup '[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","context":"loop-review","state":"FAILURE"},{"__typename":"CheckRun","name":"loop-review-verdict","status":"COMPLETED","conclusion":"CANCELLED"}]'
waitc 0 '^checks 7 abc passed 1$' "a red loop-review and a cancelled verdict job aren't failing CI"
good_state; rollup '[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"CheckRun","name":"loop-review-handback","status":"COMPLETED","conclusion":"FAILURE"}]'
waitc 0 '^checks 7 abc passed 1$' "a failed hand-back job isn't failing CI"
good_state; rollup '[{"__typename":"CheckRun","name":"loop-review-handback","status":"COMPLETED","conclusion":"SKIPPED"}]'
waitc 3 '^checks 7 abc waiting 0/0 running after 0m$' "a skipped hand-back job alone isn't CI" 0
good_state; rollup '[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"FAILURE"},{"__typename":"CheckRun","name":"lint","status":"IN_PROGRESS"}]'
waitc 1 '^checks 7 abc failed 1/2: test$' "a failed check ends the wait while another still runs"
good_state; rollup '[{"__typename":"StatusContext","context":"deploy-preview","state":"ERROR"},{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"TIMED_OUT"}]'
waitc 1 '^checks 7 abc failed 2/2: deploy-preview, build$' "an errored status and a timed-out run both count as failed"
good_state; rollup '[{"__typename":"CheckRun","name":"test","status":"IN_PROGRESS"},{"__typename":"StatusContext","context":"ci/other","state":"PENDING"}]'
waitc 3 '^checks 7 abc waiting 2/2 running after 0m$' "the time runs out while checks still run" 0
good_state; rollup '[{"__typename":"StatusContext","context":"loop-review","state":"PENDING"}]'
waitc 3 '^checks 7 abc waiting 0/0 running after 0m$' "no CI check on the head yet" 0
good_state; rollup '[{"__typename":"CheckRun","name":"test","status":"QUEUED"}]'
jq '.headRefOid="def" | .statusCheckRollup=[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}]' "$FAKE/pr.json" > "$FAKE/pr-next.json"
waitc 0 '^checks 7 def passed 1$' "waits through a queued check and follows a new head" 60
# A check that appears only once another has finished, as a job that waits on
# another can: the first read shows every check finished, the next one more.
good_state; rollup '[{"__typename":"CheckRun","name":"changes","status":"COMPLETED","conclusion":"SUCCESS"}]'
jq '.statusCheckRollup += [{"__typename":"CheckRun","name":"test","status":"QUEUED"}]' "$FAKE/pr.json" > "$FAKE/pr-next.json"
# A timeout of 1 second: the first read always gets its second read.
out=$(PATH="$FAKE/bin:$PATH" AGENT_LOOP_CHECKS_INTERVAL=0 AGENT_LOOP_CHECKS_TIMEOUT=1 "$HARNESS/wait-checks.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 3 ] && [ "$out" = "checks 7 abc waiting 1/2 running after 0m" ]; then ok; else bad "wait-checks: one read with every check finished isn't a pass when a check appears on the next (exit $code)" "$out"; fi
good_state; rollup '[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SKIPPED"},{"__typename":"CheckRun","name":"docs","status":"COMPLETED","conclusion":"NEUTRAL"}]'
waitc 0 '^checks 7 abc passed 2$' "skipped and neutral checks pass, as the merge gate counts them"
mkdir -p "$WORK/failgh/bin"; printf '#!/usr/bin/env bash\necho "HTTP 404: Not Found" >&2\nexit 1\n' > "$WORK/failgh/bin/gh"; chmod +x "$WORK/failgh/bin/gh"
out=$(PATH="$WORK/failgh/bin:$PATH" AGENT_LOOP_CHECKS_INTERVAL=0 "$HARNESS/wait-checks.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q "couldn't read PR 7"; then ok; else bad "wait-checks: a PR unreadable three times exits 2 (exit $code)" "$out"; fi
# One failed read is tried again: a gh that fails once, then answers.
printf '#!/usr/bin/env bash\nif [ ! -f "$FAKE_GH/failed-once" ]; then touch "$FAKE_GH/failed-once"; echo "HTTP 502" >&2; exit 1; fi\nexec "%s/bin/gh" "$@"\n' "$FAKE" > "$WORK/failgh/bin/gh"
good_state; rm -f "$FAKE/failed-once"; out=$(PATH="$WORK/failgh/bin:$PATH" AGENT_LOOP_CHECKS_INTERVAL=0 AGENT_LOOP_CHECKS_TIMEOUT=60 "$HARNESS/wait-checks.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 0 ] && [ "$out" = "checks 7 abc passed 1" ]; then ok; else bad "wait-checks: one failed read is tried again (exit $code)" "$out"; fi
rm -f "$FAKE/failed-once"
out=$(AGENT_LOOP_CHECKS_INTERVAL=1m "$HARNESS/wait-checks.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 64 ]; then ok; else bad "wait-checks: a non-numeric interval is refused (exit $code)" "$out"; fi
good_state

# --- wait-answers.sh: polls the check for answers, exits on a change --------------------------

# A read command that prints the next line of $WORK/answers/reads each time it
# runs, and fails on a line that says fail.
mkdir -p "$WORK/answers"
cat > "$WORK/answers/read" <<'READ_EOF'
#!/usr/bin/env bash
n=$(cat "$ANSWERS_DIR/n" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$ANSWERS_DIR/n"
line=$(sed -n "${n}p" "$ANSWERS_DIR/reads")
[ -n "$line" ] || line=$(tail -n 1 "$ANSWERS_DIR/reads")
if [ "$line" = fail ]; then echo "HTTP 502" >&2; exit 1; fi
printf '%s\n' "$line"
READ_EOF
chmod +x "$WORK/answers/read"
# waita <reads, one per line> <timeout> <args before -->...: runs wait-answers.sh
# from the repo, so its events go to the run's log; sets out, code and reads.
waita() {
  local lines=$1 timeout=$2
  shift 2
  printf '%s\n' "$lines" > "$WORK/answers/reads"
  rm -f "$WORK/answers/n"
  out=$(cd "$REPO" && ANSWERS_DIR="$WORK/answers" AGENT_LOOP_ANSWERS_INTERVAL=0 AGENT_LOOP_ANSWERS_TIMEOUT="$timeout" "$HARNESS/wait-answers.sh" "$@" -- "$WORK/answers/read" 2>&1)
  code=$?
  reads=$(cat "$WORK/answers/n" 2>/dev/null || echo 0)
}
waita '[]
[]
[{"number":12,"stateReason":"COMPLETED"}]' 60 --seen '[]'
if [ "$code" = 0 ] && [ "$out" = 'answers changed after 0m
[{"number":12,"stateReason":"COMPLETED"}]' ] && [ "$reads" = 3 ]; then ok; else bad "wait-answers: keeps reading while nothing changes, then prints the new result (exit $code, $reads reads)" "$out"; fi
waita '[]' 0 --seen '[]'
if [ "$code" = 3 ] && [ "$out" = "answers unchanged after 0m" ] && [ "$reads" = 1 ]; then ok; else bad "wait-answers: the time runs out with nothing new (exit $code, $reads reads)" "$out"; fi
# A decision the parent is still applying stays listed: only a new entry wakes it.
waita '12
12
12 14' 60 --seen '12
'
if [ "$code" = 0 ] && [ "$out" = 'answers changed after 0m
12 14' ] && [ "$reads" = 3 ]; then ok; else bad "wait-answers: an answer already seen isn't new, and trailing newlines don't count (exit $code)" "$out"; fi
waita '[{"number":12}]' 60 --seen '[]'
if [ "$code" = 0 ] && [ "$reads" = 1 ]; then ok; else bad "wait-answers: an answer already there at the first read wakes the parent at once (exit $code, $reads reads)" "$out"; fi
waita 'fail
[]
fail
[1]' 60 --seen '[]'
if [ "$code" = 0 ] && [ "$reads" = 4 ]; then ok; else bad "wait-answers: a failed read is tried again (exit $code, $reads reads)" "$out"; fi
waita 'fail' 60 --seen '[]'
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q 'failed three times in a row: HTTP 502' && [ "$reads" = 3 ]; then ok; else bad "wait-answers: a read that fails three times in a row exits 2 (exit $code, $reads reads)" "$out"; fi
# Only an entry --seen lacks wakes the parent: a JSON read is compared by
# value, so a retyped --seen or a decision a round marked read dropping out
# doesn't wake it, but a new decision or a new state does.
waita '[{"stateReason":"COMPLETED","number":12}]
[]
[{"number":14,"stateReason":"COMPLETED"}]' 60 --seen '[{"number": 12, "stateReason": "COMPLETED"}]'
if [ "$code" = 0 ] && [ "$out" = 'answers changed after 0m
[{"number":14,"stateReason":"COMPLETED"}]' ] && [ "$reads" = 3 ]; then ok; else bad "wait-answers: a retyped --seen or an entry dropping out isn't new; a new entry is (exit $code, $reads reads)" "$out"; fi
waita '[{"number":12,"stateReason":"NOT_PLANNED"}]' 60 --seen '[{"number":12,"stateReason":"COMPLETED"}]'
if [ "$code" = 0 ] && [ "$reads" = 1 ]; then ok; else bad "wait-answers: an entry whose state changed is new (exit $code, $reads reads)" "$out"; fi
# A decision the loop reopened (the read drops it) and the human closed again
# the same way is new, since the read prints when it closed.
waita '[]
[{"number":12,"stateReason":"COMPLETED","closedAt":"2026-12-19T08:00:00Z"}]' 60 --seen '[{"number":12,"stateReason":"COMPLETED","closedAt":"2026-12-19T07:00:00Z"}]'
if [ "$code" = 0 ] && [ "$reads" = 2 ]; then ok; else bad "wait-answers: a decision reopened and closed again the same way is new (exit $code, $reads reads)" "$out"; fi
# The GitHub Issues guide's read keeps closedAt, so its re-close is new too.
GH_ANSWERS_JQ=$(sed -n "s/^gh issue list .*--label needs-human .*--jq '\(.*\)'\$/\1/p" "$HARNESS/../skills/agent-loop/trackers/github-issues.md")
gh_closes='[{"number":12,"stateReason":"COMPLETED","closedAt":"2026-12-19T07:00:00Z","labels":[{"name":"needs-human"}]},{"number":13,"stateReason":"COMPLETED","closedAt":"2026-12-19T07:00:00Z","labels":[{"name":"loop-read"}]}]'
gh_first=$(printf '%s' "$gh_closes" | jq -c "$GH_ANSWERS_JQ" 2>&1)
gh_again=$(printf '%s' "$gh_closes" | sed 's/07:00/08:00/g' | jq -c "$GH_ANSWERS_JQ" 2>&1)
if [ -n "$GH_ANSWERS_JQ" ] && [ "$gh_first" = '[{"number":12,"stateReason":"COMPLETED","closedAt":"2026-12-19T07:00:00Z"}]' ]; then ok; else bad "the GitHub Issues guide's check prints each unread decision's number, close reason and close time" "$GH_ANSWERS_JQ -> $gh_first"; fi
waita "[]
$gh_again" 60 --seen "$gh_first"
if [ "$code" = 0 ] && [ "$reads" = 2 ]; then ok; else bad "wait-answers: a re-close in the GitHub Issues guide's read is new (exit $code, $reads reads)" "$out"; fi
waita '[]' 0 --seen ''
if [ "$code" = 3 ]; then ok; else bad "wait-answers: an empty --seen counts as [] against a JSON read (exit $code)" "$out"; fi
# A read that isn't JSON is compared line by line, backslashes and all.
waita '12' 0 --seen '12
14'
if [ "$code" = 3 ]; then ok; else bad "wait-answers: a line dropping out isn't new (exit $code)" "$out"; fi
waita 'a\tb' 0 --seen 'a\tb'
if [ "$code" = 3 ]; then ok; else bad "wait-answers: a line with a backslash matches itself (exit $code)" "$out"; fi
for args in "" "--seen" "--seen x"; do
  # shellcheck disable=SC2086 # each case is a word list on purpose
  out=$("$HARNESS/wait-answers.sh" $args 2>&1); code=$?
  if [ "$code" = 64 ]; then ok; else bad "wait-answers: '$args' with no read command is a usage error (exit $code)" "$out"; fi
done
out=$("$HARNESS/wait-answers.sh" -- true 2>&1); code=$?
if [ "$code" = 64 ]; then ok; else bad "wait-answers: --seen is required (exit $code)" "$out"; fi
out=$(AGENT_LOOP_ANSWERS_INTERVAL=1m "$HARNESS/wait-answers.sh" --seen '' -- true 2>&1); code=$?
if [ "$code" = 64 ]; then ok; else bad "wait-answers: a non-numeric interval is refused (exit $code)" "$out"; fi

# A verdict in a plain comment doesn't count: the gate reads reviews only.
good_state; echo '[]' > "$FAKE/reviews.json"; jq '. + {comments:[{body:"<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0} -->"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "verdict only in a comment"
# A review on an older commit counts only if the PR's changes are the same.
good_state; jq '.headRefOid="def"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "review on a stale commit"
good_state; jq '.headRefOid="def"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; echo '["same"]' > "$FAKE/changes-abc"; echo '["same"]' > "$FAKE/changes-def"; gate 0 "review on a rebase with the same changes"
# With reviewer-login set, only that account's reviews count.
good_state; printf -- '- reviewer-login: someone-else\n' >> "$RUN/GOAL.md"; gate 1 "review by another login"
sed -i.bak '/reviewer-login/d' "$RUN/GOAL.md"
good_state; printf -- '- reviewer-login: bot\n' >> "$RUN/GOAL.md"; gate 0 "review by the reviewer login"
sed -i.bak '/reviewer-login/d' "$RUN/GOAL.md"
good_state; sed -i.bak 's/merging-deploys: no/merging-deploys: yes/' "$RUN/GOAL.md"; gate 1 "merge deploys"
sed -i.bak 's/merging-deploys: yes/merging-deploys: Yes, via the deploy job/' "$RUN/GOAL.md"; gate 1 "merge deploys, loose wording"
printf -- '- may-merge-deploys: yes [answered]\n' >> "$RUN/GOAL.md"; gate 0 "merge deploys, allowed"

# The hook runs the gate on a merge command.
good_state
out=$(bash_in 'gh pr merge 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 0 ]; then ok; else bad "hook: merge allowed when gate passes (exit $code)" "$out"; fi
out=$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge' "$REPO" cold-reviewer | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: reviewer's REST merge refused though the gate passes (exit $code)" "$out"; fi
for m in '-X=PUT' '-iX PUT' '-iXPUT'; do
  out=$(bash_in "gh api $m repos/o/r/pulls/7/merge" "$REPO" cold-reviewer | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
  if [ "$code" = 2 ]; then ok; else bad "hook: reviewer's REST merge with $m refused (exit $code)" "$out"; fi
done
echo 1 > "$FAKE/threads"
out=$(bash_in 'gh pr merge 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: merge refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"mcp__github__merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: MCP merge refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"preToolUse", tool_name:"MCP:merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" --cursor 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: Cursor MCP:merge_pull_request refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeMCPExecution", tool_name:"merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" --cursor 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: Cursor bare merge_pull_request refused when gate fails (exit $code)" "$out"; fi
hook 2 "GraphQL merge mutation" "$(bash_in "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'")"
hook 2 "REST merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge')"
fakehook() { local want=$1 desc=$2 out code; out=$(printf '%s' "$3" | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?; if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi; }
fakehook 2 "REST merge with {owner}/{repo} when the gate fails" "$(bash_in 'gh api -X PUT repos/{owner}/{repo}/pulls/7/merge')"
fakehook 2 "REST merge as a full URL" "$(bash_in 'gh api -X PUT https://api.github.com/repos/o/r/pulls/7/merge')"
fakehook 2 "REST merge with a query" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge?merge_method=squash')"
hook 2 "API ref delete as an Enterprise URL" "$(bash_in 'gh api -X DELETE https://ghe.example.com/api/v3/repos/o/r/git/refs/heads/main' "$REPO" author)"
fakehook 0 "REST read of whether a PR merged" "$(bash_in 'gh api repos/o/r/pulls/7/merge')"
fakehook 0 "reply that quotes a merge path" "$(bash_in 'gh api repos/o/r/pulls/7/comments/9/replies -f body="see repos/o/r/pulls/7/merge"')"
good_state
fakehook 2 "gh pr merge --auto, even when the gate passes" "$(bash_in 'gh pr merge 7 --squash --auto')"
fakehook 2 "REST auto-merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/ccr/auto_merge -f merge_method=squash')"
fakehook 2 "reviewer runs gh pr merge" "$(bash_in 'gh pr merge 7 --squash' "$REPO" cold-reviewer)"
hook 2 "API file write to main with {owner}/{repo}" "$(bash_in 'gh api -X PUT repos/{owner}/{repo}/contents/a.png -F content=@a.b64 -f branch=main' "$REPO" author)"
hook 2 "API file write with no branch" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.png -F content=@a.b64 -f message=m' "$REPO" author)"
hook 0 "API file write to loop-media" "$(bash_in 'gh api -X PUT repos/o/r/contents/t/a.png -F content=@a.b64 -f message=m -f branch=loop-media' "$REPO" author)"
# PR 162 review: loop-review.yml passes a PR from a branch without the
# prefix, so the API writes files only to the loop's branches, as a push does.
hook 0 "API file write to a loop branch" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=refs/heads/loop/goal/task-1' "$REPO" author)"
hook_says "API file write to a branch without the prefix" "outside the loop's loop/ branches" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=feature/x' "$REPO" author)"
hook_says "API file write that names a loop branch and another" "to feature/x, outside" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f branch=loop/goal/task-1 -f message=m -f branch=feature/x' "$REPO" author)"
hook 2 "API file write to a branch named like the media branch" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop-media-x' "$REPO" author)"
# PR 162 round 2: with --input, gh sends the file as the body and moves -f
# fields to the query string, so the branch is the file's.
hook_says "API file write from --input after a loop branch field" "names its branch in the body" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/goal/task-1 --input body.json' "$REPO" author)"
hook_says "API file write from --input before a loop branch field" "names its branch in the body" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt --input body.json -f branch=loop/goal/task-1' "$REPO" author)"
hook_says "API file write from --input=<file>" "names its branch in the body" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt --input=body.json -f branch=loop/goal/task-1' "$REPO" author)"
hook_says "API file write from --input on stdin" "names its branch in the body" "$(bash_in "gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/goal/task-1 --input - <<'JSON'
{\"message\": \"m\", \"content\": \"eA==\", \"branch\": \"feature/x\"}
JSON" "$REPO" author)"
hook 2 "API file write to a pattern that starts like the prefix" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loo*' "$REPO" author)"
# Issue 175: an unquoted expansion in a value splits into more words, so
# bash can pass gh --input <file> while the hook reads one loop branch.
hook_says "API file write with a variable that splits into --input" "with a \$ or backtick in its words" "$(bash_in "X='x --input body.json'; gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/\$X" "$REPO" author)"
hook_says "API file write with a substitution that prints --input" "with a \$ or backtick in its words" "$(bash_in "gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/\$(printf 'x --input body.json')" "$REPO" author)"
hook_says "API file write with a substitution after a loop branch" "with a \$ or backtick in its words" "$(bash_in "gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/x\$(printf ' --input body.json')" "$REPO" author)"
hook_says "API file write with a backtick that prints --input" "with a \$ or backtick in its words" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/x`printf " --input body.json"`' "$REPO" author)"
hook_says "API file write with a variable in double quotes" "with a \$ or backtick in its words" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.txt -F content=@"$TMP/a.b64" -f message=m -f branch=loop/goal/task-1' "$REPO" author)"
hook 2 "API file write under eval with a variable" "$(bash_in 'eval "gh api -X PUT repos/o/r/contents/a.txt -f branch=loop/\$X"' "$REPO" author)"
# PR 176 review: the call is decided on its own, so a plain write to the same
# path doesn't hide one under eval, bash -c or sh -c, and a write gh doesn't
# run straight from its command's first word (xargs adds its input) counts.
pw='gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/goal/task-1'
inword="also has gh api inside a word or a heredoc"
own_why="isn't its own command starting with gh"
hook_says "API file write under eval after a plain write to the same path" "isn't its own command starting with gh" "$(bash_in "X='x --input b.json'; $pw; eval \"gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\\\$X\"" "$REPO" author)"
hook_says "API file write under bash -c after a plain write to the same path" "isn't its own command starting with gh" "$(bash_in "X='x --input b.json'; $pw; bash -c 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$X\"" "$REPO" author)"
hook_says "API file write after a cd in bash -c, beside a plain write" "$inword" "$(bash_in "X='x --input b.json'; $pw; bash -c 'cd .; gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$X\"" "$REPO" author)"
hook 2 "API file write under sh -c after a plain write to the same path" "$(bash_in "X='x --input b.json'; $pw && sh -c \"gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$X\"" "$REPO" author)"
hook 2 "API file write under an unquoted eval" "$(bash_in "eval gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\\\$X" "$REPO" author)"
hook 2 "API file write in a heredoc fed to bash, beside a plain write" "$(bash_in "$pw; bash <<'EOF'
gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$X
EOF" "$REPO" author)"
# Issue 188: the segment pass drops quotes, so a plain write with a quoted
# -H or -q value holding a space reads there as a call to another endpoint.
# A hidden write is found as text, not matched to a plain call, so such a
# decoy doesn't cover it, and a gh function or alias can't add words to a
# plain one.
for dec in "-H 'Accept: x'" "-q '.a .b'"; do
  dw="gh api -X PUT $dec repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/goal/task-1"
  hook_says "API file write in bash -c after a plain write with a $dec decoy" "$inword" "$(bash_in "X='x --input b.json'; $dw; bash -c 'cd .; gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$X\"" "$REPO" author)"
  hook_says "API file write in a heredoc fed to bash after a plain write with a $dec decoy" "$inword" "$(bash_in "$dw; X='x --input b.json' bash <<'EOF'
gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$X
EOF" "$REPO" author)"
  hook 0 "plain API file write with a $dec value" "$(bash_in "$dw" "$REPO" author)"
  hook 0 "plain API file write with a $dec value beside a plain write" "$(bash_in "$dw && $pw" "$REPO" author)"
done
hook_says "API file write in bash -c after a gh pr command with api in its words" "$inword" "$(bash_in "X='x --input b.json'; gh pr view 3 api repos/o/r/contents/a.txt; bash -c 'cd .; gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$X\"" "$REPO" author)"
# PR 195 review: a hidden call is found as text, not by counting calls, so a
# decoy the two passes once read differently (an X=/gh assignment) doesn't
# cover one; gh run after command, env or time beside a write is no longer
# taken for a hidden call; and gh after an assignment ending in /gh is read.
hook_says "API file write in bash -c after an X=/gh decoy" "$inword" "$(bash_in "X=/gh gh api user; Y='x --input b.json'; $pw; bash -c 'cd .; gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$Y\"" "$REPO" author)"
hook_says "API file write in a heredoc fed to bash after an X=/gh decoy" "$inword" "$(bash_in "X=/gh gh api user; $pw; X='x --input b.json' bash <<'EOF'
gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$X
EOF" "$REPO" author)"
hook_says "API file write in bash -c with a redirect between gh and api" "$inword" "$(bash_in "$pw; bash -c 'cd .; gh >/dev/null api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$Y\"" "$REPO" author)"
hook_says "API file write in bash -c spelled with an ANSI-C escape" "$inword" "$(bash_in "$pw; bash -c \$'\\x67h api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$Y\"" "$REPO" author)"
hook_says "API file write with a gh api call in its own field's substitution" "$inword" "$(bash_in "gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=\"\$(gh api user --jq .login)\" -f branch=loop/goal/task-1" "$REPO" author)"
hook_says "API file write beside gh api in a substitution" "$inword" "$(bash_in "$pw && echo \$(gh api user -q .login)" "$REPO" author)"
hook_says "API file write beside a --format string that names gh api" "$inword" "$(bash_in "$pw && git log -1 --format='%s (gh api)'" "$REPO" author)"
hook_says "API file write run by command" "$own_why" "$(bash_in "command $pw" "$REPO" author)"
hook 0 "API file write beside command gh api" "$(bash_in "$pw && command gh api user" "$REPO" author)"
hook 0 "API file write beside env ... gh api" "$(bash_in "$pw && env GH_DEBUG=1 gh api user" "$REPO" author)"
hook 0 "API file write beside time gh api" "$(bash_in "$pw && time gh api user" "$REPO" author)"
hook 0 "API file write whose message names gh api" "$(bash_in "gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message='Add gh api docs' -f branch=loop/goal/task-1" "$REPO" author)"
hook 0 "API file write beside a gh call with gh api in its jq" "$(bash_in "$pw; gh api user -q '\"gh api\"'" "$REPO" author)"
hook 0 "API file write after an X=/gh assignment" "$(bash_in "X=/gh $pw" "$REPO" author)"
hook 2 "API file write to main after an X=/gh assignment" "$(bash_in "X=/gh gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main" "$REPO" author)"
hook 2 "auto-merge after an X=/gh assignment" "$(bash_in "X=/gh gh pr merge 3 --auto" "$REPO" author)"
hook_says "reviewer clones into the loop's checkout after an X=/gh assignment" "a clone into the repo's working tree" "$(bash_in "X=/gh gh repo clone o/r $REPO/sub" "$REPO" cold-reviewer)"
hook_says "API file write after a gh function that adds --input" "defines a gh function or alias" "$(bash_in "gh() { command gh \"\$@\" --input b.json; }; $pw" "$REPO" author)"
hook_says "API file write after a gh function with the function keyword" "defines a gh function or alias" "$(bash_in "function gh { command gh \"\$@\" --input b.json; }
$pw" "$REPO" author)"
hook_says "API file write after a gh function defined under eval" "defines a gh function or alias" "$(bash_in "eval 'gh () { command gh \"\$@\" --input b.json; }'; $pw" "$REPO" author)"
hook_says "API file write after a gh alias that adds --input" "defines a gh function or alias" "$(bash_in "shopt -s expand_aliases; alias gh='gh --input b.json'
$pw" "$REPO" author)"
hook_says "API file write after a quoted gh alias" "defines a gh function or alias" "$(bash_in "shopt -s expand_aliases; alias 'gh=gh --input b.json'
$pw" "$REPO" author)"
hook 0 "API file write after a function that runs gh, not named gh" "$(bash_in "my-gh() { :; }; $pw" "$REPO" author)"
# PR 195 review, round 2: what a gh command only sends defines nothing, so a
# message or body that names gh() or alias gh= passes; another command's
# quoted word that names one is refused, with a reason that says so. A word
# ending in a backslash doesn't join the next word, so it doesn't hide a
# heredoc or here-string write from the in-word test.
hook 0 "API file write whose message names gh()" "$(bash_in "$pw -f message='fix gh() parsing'" "$REPO" author)"
hook 0 "API file write whose message names alias gh=" "$(bash_in "$pw -f message='drop alias gh=x'" "$REPO" author)"
hook 0 "API file write after a gh comment whose heredoc body names gh()" "$(bash_in "gh pr comment 3 --body-file - <<'EOF'
gh() { :; }
EOF
$pw" "$REPO" author)"
hook_says "API file write beside a commit message that names gh()" "or whose other quoted words name one" "$(bash_in "git commit -m 'fix gh() parsing' && $pw" "$REPO" author)"
hook_says "API file write in a heredoc fed to bash after a word ending in a backslash" "$inword" "$(bash_in "$pw; X='x --input b.json' bash -s 'x\\' <<'EOF'
gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$X
EOF" "$REPO" author)"
hook_says "API file write in a here-string fed to bash after a word ending in a backslash" "$inword" "$(bash_in "$pw; X='x --input b.json' bash -s 'x\\' <<<'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$X'" "$REPO" author)"
hook_says "API file write in bash -c with a backslash-newline between gh and api" "$inword" "$(bash_in "$pw; bash -c 'gh \\
api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/\$1' _ \"\$Y\"" "$REPO" author)"
hook_says "API file write run by xargs" "isn't its own command starting with gh" "$(bash_in "echo --input body.json | xargs $pw" "$REPO" author)"
# Issue 202: a gh the command picks (hash -p, enable -f, a PATH or BASH_CMDS
# change, or a path to another gh) can add --input with no $ in the call,
# and a quoted assignment before gh no longer hides the call from gh's checks.
picks="may run a gh other than the one on PATH"
hook_says "API file write after hash -p names another gh" "$picks" "$(bash_in "hash -p /tmp/x/gh gh; $pw" "$REPO" author)"
hook_says "API file write after hash -p under eval" "$picks" "$(bash_in "eval 'hash -p /tmp/x/gh gh'; $pw" "$REPO" author)"
hook_says "API file write after hash spelled with an ANSI-C escape" "$picks" "$(bash_in "\$'\\x68ash' -p /tmp/x/gh gh; $pw" "$REPO" author)"
hook_says "API file write after enable -f" "$picks" "$(bash_in "enable -f ./gh.so gh; $pw" "$REPO" author)"
hook_says "API file write with PATH set before gh, no \$" "$picks" "$(bash_in "PATH=/tmp/x $pw" "$REPO" author)"
hook_says "API file write with a quoted PATH before gh" "$picks" "$(bash_in "PATH='/tmp/x' $pw" "$REPO" author)"
hook_says "API file write after export PATH" "$picks" "$(bash_in "export PATH=/tmp/x; $pw" "$REPO" author)"
hook_says "API file write after a BASH_CMDS entry for gh" "$picks" "$(bash_in "BASH_CMDS[gh]=/tmp/x/gh; $pw" "$REPO" author)"
hook_says "API file write by a path to another gh" "$picks" "$(bash_in "/tmp/x/$pw" "$REPO" author)"
hook_says "API file write by ./gh" "$picks" "$(bash_in "./$pw" "$REPO" author)"
hook_says "API file write to main after a quoted assignment that holds gh" "A write to main through the API" "$(bash_in "X='a gh pr' gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main" "$REPO" author)"
hook_says "auto-merge after a quoted assignment that holds gh" "Auto-merge skips the merge gate" "$(bash_in "X='a gh pr' gh pr merge 3 --auto" "$REPO" author)"
hook 0 "API file write after a quoted assignment that holds gh" "$(bash_in "X='a gh pr' $pw" "$REPO" author)"
# PR 211 review: the scanned call is checked even when a plain call beside it
# has the same subcommand, endpoint and method; command, env, exec and time
# before gh don't hide it; nor does a gh word the shell decodes ($'gh'); and
# hash or enable with a built word may hold the -p or -f.
hook_says "full rerun after a quoted assignment beside a --failed rerun" "without --failed" "$(bash_in "gh run rerun 5 --failed; X='a gh pr' gh run rerun 6" "$REPO" author)"
hook_says "reviewer approval after a quoted assignment beside a comment review" "no approvals or requested changes" "$(bash_in "gh pr review 3 --comment -b x; X='a gh pr' gh pr review 3 --approve" "$REPO" cold-reviewer)"
hook_says "auto-merge after a quoted assignment beside a plain merge" "Auto-merge skips the merge gate" "$(bash_in "gh pr merge 3; X='a gh pr' gh pr merge 5 --auto" "$REPO" author)"
hook_says "API file write from --input after a quoted assignment beside the same write" "from --input" "$(bash_in "$pw; X='a gh pr' gh api -X PUT repos/o/r/contents/a.txt --input b.json" "$REPO" author)"
hook_says "API write to main after a quoted assignment beside the same write to a loop branch" "A write to main through the API" "$(bash_in "$pw; X='a gh pr' gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main" "$REPO" author)"
hook_says "auto-merge after a quoted assignment and command" "Auto-merge skips the merge gate" "$(bash_in "X='a gh pr' command gh pr merge 3 --auto" "$REPO" author)"
hook_says "auto-merge after a quoted assignment and env" "Auto-merge skips the merge gate" "$(bash_in "X='a gh pr' env gh pr merge 3 --auto" "$REPO" author)"
hook_says "auto-merge after a quoted assignment and exec" "Auto-merge skips the merge gate" "$(bash_in "X='a gh pr' exec gh pr merge 3 --auto" "$REPO" author)"
hook_says "auto-merge after a quoted assignment and time" "Auto-merge skips the merge gate" "$(bash_in "X='a gh pr' time gh pr merge 3 --auto" "$REPO" author)"
hook_says "secret set after a quoted assignment and command" "Repo settings, rules and secrets" "$(bash_in "X='a gh pr' command gh secret set FOO -b x" "$REPO" author)"
hook 2 "branch protection write after a quoted assignment and command" "$(bash_in "X='a gh pr' command gh api -X PUT repos/o/r/branches/main/protection --input p.json" "$REPO" author)"
hook 2 "ref write to main after a quoted assignment and env" "$(bash_in "X='a gh pr' env gh api -X PUT repos/o/r/git/refs/heads/main -f sha=abc" "$REPO" author)"
hook_says "full rerun after a quoted word that holds gh before gh" "without --failed" "$(bash_in "nohup 'x gh pr' gh run rerun 6" "$REPO" author)"
hook_says "auto-merge by an ANSI-C quoted gh" "Auto-merge skips the merge gate" "$(bash_in "\$'gh' pr merge 3 --auto" "$REPO" author)"
hook_says "auto-merge by gh spelled with an ANSI-C escape" "Auto-merge skips the merge gate" "$(bash_in "\$'\\x67h' pr merge 3 --auto" "$REPO" author)"
hook_says "secret set by an ANSI-C quoted gh" "Repo settings, rules and secrets" "$(bash_in "\$'gh' secret set FOO -b x" "$REPO" author)"
hook_says "API write to main by an ANSI-C quoted gh" "A write to main through the API" "$(bash_in "\$'gh' api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main" "$REPO" author)"
hook_says "API file write after hash with its -p in \"\$@\"" "$picks" "$(bash_in "set -- -p /tmp/x/gh gh; hash \"\$@\"; $pw" "$REPO" author)"
hook_says "API file write after hash with its -p in backticks" "$picks" "$(bash_in "hash \`echo -p /tmp/x/gh gh\`; $pw" "$REPO" author)"
hook 0 "API file write after hash -r" "$(bash_in "hash -r; $pw" "$REPO" author)"
hook 0 "reply whose body names --input, -X PUT and branch=main beside a ;" "$(bash_in "gh api repos/o/r/pulls/3/comments/9/replies -f body='Fixed; the hook now refuses --input and -X PUT beside branch=main writes'" "$REPO" author)"
hook 0 "API file write whose message has a space and a colon" "$(bash_in "gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message='add a: the file' -f branch=loop/goal/task-1" "$REPO" author)"
hook 0 "API file write beside a read of \$PATH" "$(bash_in "echo \"\$PATH\" && $pw" "$REPO" author)"
hook 0 "API file write after hash gh" "$(bash_in "hash gh; $pw" "$REPO" author)"
# Issue 205: a subcommand the inner shell builds can be gh api, a gh alias
# runs a command the hook never reads as that command, and a sourced file can
# define a gh function.
built="whose subcommand the shell builds"
hook_says "API file write to main in bash -c through gh {api,}" "$built" "$(bash_in "bash -c 'gh {api,} -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main'" "$REPO" author)"
hook_says "API file write to main in bash -c through gh \$(echo api)" "$built" "$(bash_in "bash -c 'gh \$(echo api) -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main'" "$REPO" author)"
hook_says "API file write to main in bash -c through backticks" "$built" "$(bash_in "bash -c 'gh \`echo api\` -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main'" "$REPO" author)"
hook_says "API file write through a quoted backtick subcommand" "$built" "$(bash_in "gh \"\`echo api\`\" -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main" "$REPO" author)"
hook_says "API file write through a pattern for api" "$built" "$(bash_in "gh ap? -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main" "$REPO" author)"
hook_says "auto-merge through gh {pr,}" "$built" "$(bash_in "gh {pr,} merge 3 --auto" "$REPO" author)"
hook_says "gh alias set --shell, then the alias" "gh aliases are the human's" "$(bash_in "gh alias set --shell w 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main'; gh w" "$REPO" author)"
hook_says "gh alias import" "gh aliases are the human's" "$(bash_in "gh alias import aliases.yml" "$REPO" author)"
hook 0 "gh alias list" "$(bash_in "gh alias list" "$REPO" author)"
# PR 212 review: a built second word (the subcommand) counts too.
hook_says "gh alias {set,} --shell, then the alias" "$built" "$(bash_in "gh alias {set,} --shell w 'gh api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main'; gh w" "$REPO" author)"
hook_says "gh alias set\$X" "$built" "$(bash_in "gh alias set\$X w api" "$REPO" author)"
hook_says "gh alias {import,}" "$built" "$(bash_in "gh alias {import,} a.yml" "$REPO" author)"
hook_says "auto-merge through gh pr {merge,}" "$built" "$(bash_in "gh pr {merge,} 3 --auto" "$REPO" author)"
hook_says "default branch change through gh repo {edit,}" "$built" "$(bash_in "gh repo {edit,} --default-branch x" "$REPO" author)"
hook 0 "gh pr view with a variable PR number" "$(bash_in "gh pr view \"\$PR\" --json title" "$REPO" author)"
hook 0 "gh api read of a {owner}/{repo} endpoint" "$(bash_in "gh api repos/{owner}/{repo}/pulls" "$REPO" author)"
hook 0 "gh pr list with a search that holds braces" "$(bash_in "gh pr list --search 'is:open {x}'" "$REPO" author)"
sources="runs . or source"
hook_says "API file write after . of a file" "$sources" "$(bash_in ". ./x.sh; $pw" "$REPO" author)"
hook_says "API file write after source of a file" "$sources" "$(bash_in "source ./x.sh && $pw" "$REPO" author)"
hook_says "API file write after builtin ." "$sources" "$(bash_in "builtin . ./x.sh && $pw" "$REPO" author)"
hook_says "API file write after . spelled with an ANSI-C escape" "$sources" "$(bash_in "\$'\\x2e' ./x.sh; $pw" "$REPO" author)"
hook 0 "API file write beside git add ." "$(bash_in "git add . && $pw" "$REPO" author)"
# Issue 207: a gh function defined in an expansion inside what a gh command
# sends (bash 5.3's ${ ...; } runs in this shell), through $'...' or through
# eval or trap of text the shell builds.
hook_says "API file write after a gh function in a \${ ...; } inside a gh field" "defines a gh function or alias" "$(bash_in "gh api user -f x=\"\${ gh() { command gh \"\$@\" --input b.json; }; }\"; $pw" "$REPO" author)"
hook_says "API file write after a gh function in a \$( ) inside a gh field" "defines a gh function or alias" "$(bash_in "gh api user -f x=\"\$(gh() { :; })\"; $pw" "$REPO" author)"
hook_says "API file write after a gh function defined through an ANSI-C quoted eval" "defines a gh function or alias" "$(bash_in "eval \$'\\x67h() { command gh \"\$@\" --input b.json; }'; $pw" "$REPO" author)"
hook_says "API file write after a gh alias spelled with an ANSI-C escape" "defines a gh function or alias" "$(bash_in "alias \$'\\x67h=gh --input b.json'; $pw" "$REPO" author)"
evals="runs eval or trap on text the shell builds"
hook_says "API file write after eval of printf output" "$evals" "$(bash_in "eval \"\$(printf '\\x67h() { :; }')\"; $pw" "$REPO" author)"
hook_says "API file write after eval of a file" "$evals" "$(bash_in "eval \"\$(cat x.sh)\"; $pw" "$REPO" author)"
hook_says "API file write after eval of backticks" "$evals" "$(bash_in "eval \`cat x.sh\`; $pw" "$REPO" author)"
hook_says "API file write after a trap of a variable" "$evals" "$(bash_in "trap \"\$X\" DEBUG; $pw" "$REPO" author)"
hook_says "API file write after a trap that sources a file" "runs . or source" "$(bash_in "trap 'source x.sh' DEBUG; $pw" "$REPO" author)"
hook 0 "API file write after a plain eval" "$(bash_in "eval 'x=1'; $pw" "$REPO" author)"
# PR 213 review: eval, source or hash -p under a command word the shell builds.
built_word="whose command word the shell builds"
hook_says "API file write after eval run from a variable" "$built_word" "$(bash_in "E=eval; \$E \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after eval run from \$(echo eval)" "$built_word" "$(bash_in "\$(echo eval) \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after eval run from backticks" "$built_word" "$(bash_in "\`echo eval\` \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after a file sourced through a variable" "$built_word" "$(bash_in "\$S ./x.sh; $pw" "$REPO" author)"
hook_says "API file write after a file sourced through \${S:-source}" "$built_word" "$(bash_in "\${S:-source} ./x.sh; $pw" "$REPO" author)"
hook_says "API file write after hash -p run from a variable" "$built_word" "$(bash_in "h=hash; \$h -p /tmp/x/gh gh; $pw" "$REPO" author)"
hook_says "API file write after command and a built command word" "$built_word" "$(bash_in "command \$E \"\$X\"; $pw" "$REPO" author)"
# PR 213 review, round 2: a lone [ or [[ is a test, not a built command word;
# a brace expansion or a pattern as the command word is built; the options of
# command, time and builtin don't hide eval, trap or source (PR 212 review
# too); built command words count inside a bash 5.3 ${ ...; }; an EXIT trap
# runs after the write.
hook 0 "API file write after a [ test" "$(bash_in "[ -f a.b64 ] && $pw" "$REPO" author)"
hook 0 "API file write after a [[ test" "$(bash_in "[[ -f a.b64 ]] && $pw" "$REPO" author)"
hook 0 "API file write in an if on a [ test" "$(bash_in "if [ -s a.b64 ]; then $pw; fi" "$REPO" author)"
hook 0 "API file write after a while on a [ test" "$(bash_in "while [ -n \"\$X\" ]; do X=; done; $pw" "$REPO" author)"
hook 0 "API file write after a [ test of a \$( )" "$(bash_in "[ -n \"\$(git status --porcelain)\" ] || $pw" "$REPO" author)"
hook 0 "API file write after command -v" "$(bash_in "command -v jq >/dev/null && $pw" "$REPO" author)"
hook_says "API file write after eval run from a brace expansion" "$built_word" "$(bash_in "{eval,} \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after eval run from a pattern" "$built_word" "$(bash_in "ev?l \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after eval run from a [...] pattern" "$built_word" "$(bash_in "[e]val \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after command -p eval of a file" "$evals" "$(bash_in "command -p eval \"\$(cat x.sh)\"; $pw" "$REPO" author)"
hook_says "API file write after time -p eval of a file" "$evals" "$(bash_in "time -p eval \"\$(cat x.sh)\"; $pw" "$REPO" author)"
hook_says "API file write after command -p trap of a file" "$evals" "$(bash_in "command -p trap \"\$(cat x.sh)\" DEBUG; $pw" "$REPO" author)"
hook_says "API file write after builtin -- eval of a variable" "$evals" "$(bash_in "builtin -- eval \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after command -p and a built command word" "$built_word" "$(bash_in "command -p \$E \"\$X\"; $pw" "$REPO" author)"
hook_says "API file write after command -p ." "$sources" "$(bash_in "command -p . ./x.sh; $pw" "$REPO" author)"
hook_says "API file write after command -p source" "$sources" "$(bash_in "command -p source ./x.sh; $pw" "$REPO" author)"
hook_says "API file write after command -- ." "$sources" "$(bash_in "command -- . ./x.sh; $pw" "$REPO" author)"
hook_says "API file write after builtin -- ." "$sources" "$(bash_in "builtin -- . ./x.sh; $pw" "$REPO" author)"
funsub="with a \${ ...; } (bash 5.3)"
hook_says "API file write after a built command word in a \${ ...; }" "$funsub" "$(bash_in "X=\${ \$E \"\$Y\"; }; $pw" "$REPO" author)"
hook_says "API file write after a built command word in a quoted \${ ...; }" "$funsub" "$(bash_in "echo \"\${ E=eval; \$E \"\$Y\"; }\"; $pw" "$REPO" author)"
hook_says "API file write after a file sourced through a variable in a \${ ...; }" "$funsub" "$(bash_in ": \"\${ \$S ./x.sh; }\"; $pw" "$REPO" author)"
hook_says "API file write after hash -p from a variable in a \${ ...; }" "$funsub" "$(bash_in "X=\${ h=hash; \$h -p /tmp/x/gh gh; }; $pw" "$REPO" author)"
hook_says "API file write after a built command word in a \${| ...; }" "$funsub" "$(bash_in "X=\${| \$E \"\$Y\"; }; $pw" "$REPO" author)"
hook_says "API file write after a nested \${ ...; }" "$funsub" "$(bash_in "X=\${ echo \${ \$E \"\$Y\"; }; }; $pw" "$REPO" author)"
hook_says "API file write after a DEBUG trap in a \${ ...; }" "$funsub" "$(bash_in "X=\${ trap 'eval \"\$Y\"' DEBUG; }; $pw" "$REPO" author)"
hook_says "API file write after a built command word in a \${ ...; } in a gh field" "$funsub" "$(bash_in "gh api user -f x=\"\${ \$E \"\$Y\"; }\"; $pw" "$REPO" author)"
hook_says "API file write after a built command word in a \${ ...; } in a heredoc" "$funsub" "$(bash_in "cat <<EOF
\${ \$E \"\$Y\"; }
EOF
$pw" "$REPO" author)"
hook 0 "API file write after a plain \${ ...; }" "$(bash_in "X=\${ echo hi; }; $pw" "$REPO" author)"
hook 0 "API file write after a quoted heredoc that names a built command word in a \${ ...; }" "$(bash_in "cat <<'EOF'
\${ \$E \"\$Y\"; }
EOF
$pw" "$REPO" author)"
hook 0 "API file write after a single-quoted \${ ...; }" "$(bash_in "echo '\${ \$E; }'; $pw" "$REPO" author)"
hook 0 "API file write after an EXIT trap that removes a temp file" "$(bash_in "f=\$(mktemp); trap 'rm -f \"\$f\"' EXIT; $pw" "$REPO" author)"
hook 0 "API file write after a double-quoted EXIT trap" "$(bash_in "trap \"rm -f \$f\" EXIT; $pw" "$REPO" author)"
hook 0 "API file write after a trap -- of a variable on 0" "$(bash_in "trap -- \"\$X\" 0; $pw" "$REPO" author)"
hook_says "API file write after a trap on EXIT and RETURN" "$evals" "$(bash_in "trap 'eval \"\$X\"' EXIT RETURN; $pw" "$REPO" author)"
hook_says "API file write after an ERR trap of a variable" "$evals" "$(bash_in "trap \"rm \$f\" ERR; $pw" "$REPO" author)"
hook_says "API file write after an EXIT trap of an unquoted variable" "$evals" "$(bash_in "trap \$X EXIT; $pw" "$REPO" author)"
hook_says "API file write after a trap on a signal from a variable" "$evals" "$(bash_in "trap \"\$X\" \$S; $pw" "$REPO" author)"
hook_says "API file write after an EXIT trap whose string holds a \${ ...; }" "$evals" "$(bash_in "trap \"x\${ \$E; }\" EXIT; $pw" "$REPO" author)"
# Issue 216: a command word the shell builds may be gh, so the command is
# read as gh from that word on, with the word read as gh, and with the value
# of a variable the command sets to a gh command. Inside a $( ), an eval or
# a trap string too. A built command word that may be gh followed by a built
# word can be any gh command. A word that names a file by a path that can't
# be gh runs that file, never eval or source; a prompt string the shell
# expands (${X@P}, PS4) runs the ${ ...; } in it.
as_gh="is read as gh, since that word may be gh"
hook_says "API write to main through \$(echo gh)" "A write to main through the API" "$(bash_in '$(echo gh) api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main' "$REPO" author)"
hook_says "API write to main through \$(echo gh) names the built word" "$as_gh" "$(bash_in '$(echo gh) api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main' "$REPO" author)"
hook_says "API write to main through a variable that holds gh" "A write to main through the API" "$(bash_in 'G=gh; $G api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main' "$REPO" author)"
hook_says "auto-merge through a variable that holds gh" "Auto-merge skips the merge gate" "$(bash_in 'G=gh; $G pr merge 3 --auto' "$REPO" author)"
hook_says "secret set through \$(echo gh)" "Repo settings, rules and secrets" "$(bash_in '$(echo gh) secret set FOO -b x' "$REPO" author)"
hook_says "secret set through backticks" "Repo settings, rules and secrets" "$(bash_in '`echo gh` secret set FOO -b x' "$REPO" author)"
hook_says "secret set through \${G:-gh}" "Repo settings, rules and secrets" "$(bash_in '${G:-gh} secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a quoted path to gh in a variable" "Repo settings, rules and secrets" "$(bash_in '"$D/gh" secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a brace expansion for gh" "Repo settings, rules and secrets" "$(bash_in '{gh,} secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a pattern for gh" "Repo settings, rules and secrets" "$(bash_in 'g? secret set FOO -b x' "$REPO" author)"
hook_says "auto-merge through a variable that holds gh pr" "Auto-merge skips the merge gate" "$(bash_in "G='gh pr'; \$G merge 3 --auto" "$REPO" author)"
hook_says "auto-merge through a variable after command" "Auto-merge skips the merge gate" "$(bash_in 'command $G pr merge 3 --auto' "$REPO" author)"
hook_says "auto-merge through a variable that holds gh, after an API read" "Auto-merge skips the merge gate" "$(bash_in 'gh api user; G=gh; $G pr merge 3 --auto' "$REPO" author)"
hook_says "API write to main through \$(echo gh), after a plain API read" "A write to main through the API" "$(bash_in 'gh api user; $(echo gh) api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main' "$REPO" author)"
hook_says "secret set through a variable inside \$( )" "Repo settings, rules and secrets" "$(bash_in 'x=$(G=gh; $G secret set FOO -b x)' "$REPO" author)"
hook_says "secret set through a variable inside an eval string" "Repo settings, rules and secrets" "$(bash_in "eval '\$G secret set FOO -b x'" "$REPO" author)"
hook_says "secret set through a variable inside a trap string" "Repo settings, rules and secrets" "$(bash_in "trap '\$G secret set FOO -b x' EXIT" "$REPO" author)"
hook_says "auto-merge through a variable inside a function" "Auto-merge skips the merge gate" "$(bash_in 'f() { $G pr merge 3 --auto; }; f' "$REPO" author)"
hook_says "secret set through a variable in a heredoc fed to bash" "Repo settings, rules and secrets" "$(bash_in "bash <<'EOF'
\$G secret set FOO -b x
EOF" "$REPO" author)"
hook_says "secret set through a variable in a \$( ) in a heredoc the shell expands" "Repo settings, rules and secrets" "$(bash_in "cat <<EOF
\$(\$G secret set FOO -b x)
EOF" "$REPO" author)"
hook_says "secret set through a variable in a quoted heredoc piped to bash" "Repo settings, rules and secrets" "$(bash_in "cat <<'EOF' | bash
\$G secret set FOO -b x
EOF" "$REPO" author)"
hook_says "secret set through a variable in a quoted heredoc written to a script that runs" "Repo settings, rules and secrets" "$(bash_in "cat <<'EOF' > x.sh
\$G secret set FOO -b x
EOF
./x.sh" "$REPO" author)"
hook 0 "a quoted heredoc to cat with a line that reads as a built gh command" "$(bash_in "cat <<'EOF'
\$G secret set FOO -b x
EOF" "$REPO" author)"
hook_says "a built command word, then a built subcommand" "command word and next word the shell both build" "$(bash_in 'G=gh; A=api; $G $A -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=main' "$REPO" author)"
hook_says "a built command word, then a quoted variable" "command word and next word the shell both build" "$(bash_in '"$P" "$f"' "$REPO" author)"
hook_says "API file write through a pattern for a path to gh" "$built_word" "$(bash_in './x/* api -X PUT repos/o/r/contents/a.txt -F content=@a.b64 -f message=m -f branch=loop/goal/task-1' "$REPO" author)"
hook 0 "an editor from a quoted variable" "$(bash_in '"$EDITOR" notes.md' "$REPO" author)"
hook 0 "python from a quoted variable" "$(bash_in '"$PYTHON" script.py --verbose' "$REPO" author)"
hook 0 "a shell from a quoted variable with -c" "$(bash_in '"$SHELL" -c "echo hi"' "$REPO" author)"
hook 0 "a read through gh from a quoted \$(echo gh)" "$(bash_in '"$(echo gh)" pr view 3' "$REPO" author)"
hook 0 "a read through a variable set to gh" "$(bash_in 'G=gh; $G pr view 3' "$REPO" author)"
hook 0 "a copy between quoted variables" "$(bash_in 'cp "$a" "$b"' "$REPO" author)"
hook 0 "a script by a path from a \$( )" "$(bash_in '$(git rev-parse --show-toplevel)/scripts/test.sh' "$REPO" author)"
hook 0 "a quoted heredoc to cat in a commit message with a \$ prompt line" "$(bash_in "git commit -m \"\$(cat <<'EOF'
fix: x
\$ npm test
EOF
)\"" "$REPO" author)"
# PR 221 review: a built word that may be gh splits into more words and has
# a value the command doesn't set as plain text, so it may hold gh's command
# group and subcommand too: it is read as gh with each guarded group its own
# text or a value the command gives it names (round 3); such a word after
# env, nohup, timeout, xargs, exec -a or sudo, or first in a bash -c string,
# is read as gh; $@ may be gh; xargs before gh may add its subcommand; a
# built word elsewhere is read as gh for the group its next words name; and
# a heredoc is data only for cat.
splits="splits into more words"
cut="build inside a string the shell runs"
hook_says "secret set through \$(echo gh secret)" "$splits" "$(bash_in 'G=$(echo gh secret); $G set FOO -b x' "$REPO" author)"
hook_says "secret set through an array" "$splits" "$(bash_in 'a=(gh secret); ${a[@]} set FOO -b x' "$REPO" author)"
hook_says "secret set through a quoted array" "$splits" "$(bash_in 'a=(gh secret); "${a[@]}" set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable added to" "$splits" "$(bash_in 'G=gh; G+=" secret"; $G set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after env" "Repo settings, rules and secrets" "$(bash_in 'G=gh; env $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after nohup" "Repo settings, rules and secrets" "$(bash_in 'G=gh; nohup $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after timeout" "Repo settings, rules and secrets" "$(bash_in 'G=gh; timeout 5 $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after exec -a" "Repo settings, rules and secrets" "$(bash_in 'G=gh; exec -a x $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after sudo" "Repo settings, rules and secrets" "$(bash_in 'G=gh; sudo $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after find -exec" "Repo settings, rules and secrets" "$(bash_in 'G=gh; find . -exec $G secret set {} +' "$REPO" author)"
hook_says "gh secret after xargs" "xargs before gh adds the words it reads" "$(bash_in 'echo set FOO -b x | xargs gh secret' "$REPO" author)"
hook_says "a variable for gh secret after xargs" "xargs before gh adds the words it reads" "$(bash_in 'echo set FOO -b x | xargs $G secret' "$REPO" author)"
hook 0 "gh pr view after xargs" "$(bash_in 'ls | xargs gh pr view' "$REPO" author)"
hook_says "secret set through an exported variable in bash -c" "Repo settings, rules and secrets" "$(bash_in "export X=gh; bash -c '\$X secret set FOO -b x'" "$REPO" author)"
hook_says "secret set through \$0 in bash -c" "Repo settings, rules and secrets" "$(bash_in "bash -c '\$0 secret set FOO -b x' gh" "$REPO" author)"
hook_says "secret set through an exported variable that holds gh secret in bash -c" "$splits" "$(bash_in "export X='gh secret'; bash -c '\$X set FOO -b x'" "$REPO" author)"
hook_says "secret set through backticks in bash -c" "$cut" "$(bash_in "bash -c '\`echo gh\` secret set FOO -b x'" "$REPO" author)"
hook 0 "a read through gh from quoted backticks" "$(bash_in '"`echo gh`" pr view 3' "$REPO" author)"
hook 0 "a commit message from a quoted heredoc with a line that starts with \$HOME" "$(bash_in "git commit -m \"\$(cat <<'EOF'
fix: x

\$HOME is now read
EOF
)\"" "$REPO" author)"
hook 0 "eval of a \$( )" "$(bash_in 'eval "$(ssh-agent -s)"' "$REPO" author)"
hook 0 "bash -c with a quoted variable" "$(bash_in 'bash -c "$CMD"' "$REPO" author)"
hook_says "secret set through a variable that holds gh secret in an eval string" "$splits" "$(bash_in "X='gh secret'; eval '\$X set FOO -b x'" "$REPO" author)"
hook_says "secret set through \$(echo gh) in bash -c" "$cut" "$(bash_in "bash -c '\$(echo gh) secret set FOO -b x'" "$REPO" author)"
hook_says "secret set through \$@" "Repo settings, rules and secrets" "$(bash_in 'set -- gh; $@ secret set FOO -b x' "$REPO" author)"
hook_says "auto-merge through a quoted \$@" "Auto-merge skips the merge gate" "$(bash_in 'set -- gh; "$@" pr merge 3 --auto' "$REPO" author)"
hook_says "secret set through \$@ that holds gh secret" "$splits" "$(bash_in 'set -- gh secret; $@ set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable in a heredoc to a shell from a variable" "Repo settings, rules and secrets" "$(bash_in "S=bash; \$S <<'EOF'
\$G secret set FOO -b x
EOF" "$REPO" author)"
hook_says "secret set through a variable in a heredoc to tee, then run" "Repo settings, rules and secrets" "$(bash_in "tee x.sh <<'EOF'
\$G secret set FOO -b x
EOF
./x.sh" "$REPO" author)"
hook_says "secret set through a variable in a heredoc to awk system" "Repo settings, rules and secrets" "$(bash_in "awk '{system(\$0)}' <<'EOF'
\$G secret set FOO -b x
EOF" "$REPO" author)"
# Issue 216, after PR 221's review: a heredoc in a $(cat ...) that is the
# string after a shell's -c, or an argument of eval, is code. A built word
# that is only another command's argument isn't read as a command line
# (parallel $G set ::: FOO, ssh host $G ...: best-effort, decision 0054), so
# ordinary commands with an unquoted variable pass.
hook_says "secret set through a variable in a quoted heredoc from \$(cat) to bash -c" "$splits" "$(bash_in "X='gh secret'; bash -c \"\$(cat <<'X'
\$X set FOO -b x
X
)\"" "$REPO" author)"
hook_says "secret set through a variable in a quoted heredoc from \$(cat) to eval" "$splits" "$(bash_in "X='gh secret'; eval \"\$(cat <<'X'
\$X set FOO -b x
X
)\"" "$REPO" author)"
hook 0 "a quoted variable to echo" "$(bash_in 'echo "$X"' "$REPO" author)"
hook 0 "an unquoted variable to printf" "$(bash_in "printf '%s\n' \$X" "$REPO" author)"
hook 0 "an unquoted variable in a test" "$(bash_in '[ -n $X ] && echo y' "$REPO" author)"
hook 0 "an unquoted range to git log" "$(bash_in 'R=$(git merge-base main HEAD); git log $R' "$REPO" author)"
hook 0 "an unquoted pattern to grep" "$(bash_in 'grep $PAT file' "$REPO" author)"
hook 0 "an unquoted list to a for loop" "$(bash_in 'for f in $FILES; do echo $f; done' "$REPO" author)"
hook 0 "an unquoted variable to gh api" "$(bash_in 'gh api repos/o/r/issues/$N' "$REPO" author)"
hook 0 "a list passed through xargs" "$(bash_in 'FILES=$(git diff --name-only); printf "%s\n" $FILES | xargs shellcheck' "$REPO" author)"
hook 0 "a header string with a variable inside" "$(bash_in 'curl -H "Authorization: Bearer $T" https://example.com' "$REPO" author)"
hook 0 "a header string with a variable inside, in \$( )" "$(bash_in 'x=$(curl -H "Bearer $T" https://example.com)' "$REPO" author)"
hook 0 "an awk program that opens with a field" "$(bash_in "awk '\$1 == \"x\"' file" "$REPO" author)"
hook 0 "a commit message string that opens with a variable" "$(bash_in 'git commit -m "$MSG and more"' "$REPO" author)"
hook 0 "a PR body from a quoted heredoc after a backslash-newline" "$(bash_in "gh pr create --title t \\
  --body \"\$(cat <<'EOF'
\$HOME is now read
EOF
)\"" "$REPO" author)"
hook 0 "a variable set from a quoted heredoc with a line that starts with \$HOME" "$(bash_in "x=\$(cat <<'EOF'
\$HOME is now read
EOF
)" "$REPO" author)"
hook 0 "a variable set from an unquoted heredoc with a line that starts with \$HOME" "$(bash_in "x=\$(cat <<EOF
\$HOME is now read
EOF
)" "$REPO" author)"
hook_says "secret set through a variable in a \$( ) in an unquoted heredoc to cat in \$( )" "Repo settings, rules and secrets" "$(bash_in "x=\$(cat <<EOF
see \$(G=gh; \$G secret set FOO -b x)
EOF
)" "$REPO" author)"
hook 0 "each test script from a pattern" "$(bash_in 'for f in tests/*.sh; do "$f" --verbose; done' "$REPO" author)"
hook 0 "a harness script by a quoted path with a quoted PR" "$(bash_in '"$H/review-verdict.sh" "$PR"' "$REPO" author)"
hook 0 "API file write after a script by a quoted path in a variable" "$(bash_in "\"\$ROOT/scripts/x.sh\" a; $pw" "$REPO" author)"
hook 0 "API file write after scripts run from a pattern" "$(bash_in "./scripts/*.sh; $pw" "$REPO" author)"
hook_says "API file write after a script by an unquoted path in a variable" "$built_word" "$(bash_in "\$ROOT/scripts/x.sh a; $pw" "$REPO" author)"
hook_says "API file write after an editor from a variable" "$built_word" "$(bash_in "\$EDITOR notes.md; $pw" "$REPO" author)"
hook_says "API file write after a path whose last part the shell builds" "$built_word" "$(bash_in "\"\$D\"/\"\$E\" a; $pw" "$REPO" author)"
hook_says "API file write after a brace expansion that holds a path and eval" "$built_word" "$(bash_in "{/x,eval} a; $pw" "$REPO" author)"
prompt="expands a prompt string"
hook_says "API file write after PS4 with an ANSI-C escaped eval" "$prompt" "$(bash_in "PS4=\$'\${ \\x65val \"\$Y\"; }'; set -x; $pw" "$REPO" author)"
hook_says "API file write after a prompt expansion of an ANSI-C escaped eval" "$prompt" "$(bash_in "X=\$'\${ \\x65val \"\$Y\"; }'; : \"\${X@P}\"; $pw" "$REPO" author)"
hook 0 "API file write after a read of \$PS4" "$(bash_in "echo \"\$PS4\"; $pw" "$REPO" author)"
# Issue 238: PS4 set to plain text runs nothing; one with a $, a backtick or
# a backslash (a prompt decodes \044 to $) may.
for c in "PS4='+ '; set -x" 'PS4="+ "; set -x' "export PS4='+ '; set -x" 'PS4=+; set -x'; do
  hook 0 "API file write after a plain PS4: $c" "$(bash_in "$c; $pw" "$REPO" author)"
done
for c in "PS4='+ \$(date)'; set -x" 'PS4="+ $X"; set -x' "PS4='\\044{ x; }'; set -x" "PS4='+ '; PS4='\$(x)'; set -x" 'read PS4; set -x' "export \$'PS\\x34=\$(x)'; set -x"; do
  hook_says "API file write after a PS4 the shell may run: $c" "$prompt" "$(bash_in "$c; $pw" "$REPO" author)"
done
# Issue 238: command -v and -V look a command up and run none.
for c in 'command -v $TOOL' 'command -V "$TOOL" >/dev/null' 'command -p -v $TOOL'; do
  hook 0 "API file write after a command lookup: $c" "$(bash_in "$c; $pw" "$REPO" author)"
done
for c in 'command $V "$X"' 'command -v jq; command -p $E "$X"'; do
  hook_says "API file write after command runs a built word: $c" "$built_word" "$(bash_in "$c; $pw" "$REPO" author)"
done
# PR 221 review, round 2: after a wrapper, only the first word that isn't
# its own option, option value or NAME=value word is the command it runs; a
# redirect target is never a command word; and a built word that is only
# another command's argument isn't refused for it (decision 0054). Each
# passes on its own and beside a contents write. A built gh as a wrapped
# command's argument is still read for the group its next words name.
for c in 'timeout 600 npm test >"$LOG" 2>&1' 'timeout 600 npm test 2> "$ERR"' 'timeout 60 ./run.sh "$A" "$B"' 'sudo cp "$a" "$b"' \
  'shellcheck $FILES' 'make $T' 'npm test -- $ARGS' 'docker run $IMG' 'python3 x.py $A' "trap 'cleanup \$D' EXIT" 'sed -n "$N p" f' \
  '>"$LOG" npm test' 'exec >"$LOG" 2>&1' 'exec 3>"$F"' 'type $X' 'nice -n 5 make $T' 'sudo -u root env A=1 ./x.sh "$A" "$B"'; do
  hook 0 "an ordinary command: $c" "$(bash_in "$c" "$REPO" author)"
  hook 0 "API file write after an ordinary command: $c" "$(bash_in "$c; $pw" "$REPO" author)"
done
hook 0 "an ordinary command: nohup npm run dev > \"\$LOG\" 2>&1 &" "$(bash_in 'nohup npm run dev > "$LOG" 2>&1 &' "$REPO" author)"
hook 0 "API file write after an ordinary command: nohup npm run dev > \"\$LOG\" 2>&1 &" "$(bash_in "nohup npm run dev > \"\$LOG\" 2>&1 & $pw" "$REPO" author)"
hook 0 "a command looked up from an unquoted variable" "$(bash_in 'command -v $TOOL' "$REPO" author)"
# Issue 238: a built word among a command's arguments is read as gh for the
# group its next words name only when that command may run its arguments, or
# the command shows gh for the word.
for c in 'echo $X pr merge 3' 'make $T run delete' 'npm $A run delete' 'echo "$(date)" pr merge 3' 'X=main; echo $X run delete' \
  $'X=$(cd r && gh pr view 3)\ngh pr view 4\necho $X pr merge 3' $'X=$(\n  gh pr view 3\n); X+=" b"; echo $X pr merge 3'; do
  hook 0 "a built argument, then words that name a gh group: $c" "$(bash_in "$c" "$REPO" author)"
done
hook 0 "API file write after a built argument, then words that name a gh group" "$(bash_in "echo \$X pr merge 3; $pw" "$REPO" author)"
for c in 'find . -exec $G secret set {} +' 'parallel $G secret set ::: FOO' 'ssh host "$G secret set FOO"' 'su -c "$G secret set FOO"' \
  'git bisect run $G secret set FOO' 'function f { $G secret set FOO; }; f' 'coproc $G secret set FOO' 'a[0]=1 $G secret set FOO' '$R $G secret set FOO' \
  "sh -x -c '\$G secret set FOO'" 'env $G secret set FOO' 'sudo cp $G secret set FOO' \
  'G=gh; strace $G secret set FOO' 'G=$(echo gh); strace $G secret set FOO' 'a=(gh); strace ${a[@]} secret set FOO' 'set -- gh; strace $@ secret set FOO' \
  'set -- gh; strace $1 secret set FOO' 'read G <<< gh; strace $G secret set FOO' 'for G in gh; do strace $G secret set FOO; done' 'strace "$D/gh" secret set FOO' \
  'G=$(command -v hub || command -v gh); strace $G secret set FOO' 'G=$(true && command -v gh); caffeinate $G secret set FOO' 'G=`true; command -v gh`; strace $G secret set FOO' \
  $'G=$(\n  command -v gh\n)\ncaffeinate $G secret set FOO' 'G=g; G+=h; strace $G secret set FOO'; do
  hook_says "secret set through a built argument that may run as gh: $c" "Repo settings, rules and secrets" "$(bash_in "$c" "$REPO" author)"
done
hook 0 "a JSON body from a quoted heredoc in \$(cat) to curl" "$(bash_in "curl -d \"\$(cat <<'EOF'
{\"a\":1,\"b\":2}
EOF
)\" https://example.com" "$REPO" author)"
hook 0 "API file write after a JSON body from a quoted heredoc in \$(cat) to curl" "$(bash_in "curl -d \"\$(cat <<'EOF'
{\"a\":1,\"b\":2}
EOF
)\" https://example.com; $pw" "$REPO" author)"
hook 0 "an unquoted heredoc to cat written to a file, with a line that starts with \$HOME" "$(bash_in "cat <<EOF > notes.txt
\$HOME is here
EOF" "$REPO" author)"
hook 0 "API file write after a heredoc to cat written to a file, with a line that starts with \$HOME" "$(bash_in "cat > notes.txt <<EOF
\$HOME is here
EOF
$pw" "$REPO" author)"
hook_says "secret set through a variable after timeout -s KILL" "Repo settings, rules and secrets" "$(bash_in 'G=gh; timeout -s KILL 5 $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after sudo -u and env NAME=value" "Repo settings, rules and secrets" "$(bash_in 'G=gh; sudo -u root env A=1 $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable after nohup command" "Repo settings, rules and secrets" "$(bash_in 'G=gh; nohup command $G secret set FOO -b x' "$REPO" author)"
hook_says "a built command word after timeout, then a built subcommand" "command word and next word the shell both build" "$(bash_in 'G=gh; timeout -s KILL 5 $G $A' "$REPO" author)"
hook_says "secret set through a variable as an argument of a command after sudo" "Repo settings, rules and secrets" "$(bash_in 'G=gh; sudo cp $G secret set FOO -b x' "$REPO" author)"
hook_says "secret set through a variable in a heredoc to cat written to a file that runs" "Repo settings, rules and secrets" "$(bash_in "cat > x.sh <<'EOF'
\$G secret set FOO -b x
EOF
chmod +x x.sh; ./x.sh" "$REPO" author)"
# PR 221 review, round 3: a command word the shell builds that splits, with
# a value the command doesn't set, is read as gh with its next words and
# with each guarded gh command group its own text or a value the command
# gives it names, so one that names none passes; read as gh, only the word
# right after the command word is gh's command group, and only after a
# guarded group is the next word its subcommand (decision 0054). Beside a
# contents write, such a command word still meets the older rule that it
# may be eval, source or hash, and no other.
for c in '$EDITOR notes.md' '$(echo gh) pr view 3' '$PYTHON -m pytest' '${PYTHON:-python3} -m pytest' '$MAKE -j4' 'time $PYTHON x.py' \
  'for f in tests/*.sh; do $f; done' 'cmd=(npm test); "${cmd[@]}"' '"$PYTHON" x.py "$f"' '"$PYTHON" -m pytest "$T"' '"$CC" -o out "$SRC"' '"$EDITOR" notes.md "$f"'; do
  hook 0 "an ordinary command word the shell builds: $c" "$(bash_in "$c" "$REPO" author)"
  hook_says "API file write after an ordinary command word the shell builds: $c" "$built_word" "$(bash_in "$c; $pw" "$REPO" author)" "may be gh"
done
msg_body="git commit -F - <<'EOF'
fix: quote \$EDITOR
\$EDITOR notes.md was refused
EOF"
notes_body="tee notes.md <<'EOF'
\$PYTHON -m pytest
EOF"
hook 0 "a commit message from a heredoc with a line that starts with a variable" "$(bash_in "$msg_body" "$REPO" author)"
hook 0 "API file write after a commit message from a heredoc with a line that starts with a variable" "$(bash_in "$msg_body
$pw" "$REPO" author)"
hook 0 "a heredoc to tee with a line that starts with a variable" "$(bash_in "$notes_body" "$REPO" author)"
hook 0 "API file write after a heredoc to tee with a line that starts with a variable" "$(bash_in "$notes_body
$pw" "$REPO" author)"
hook_says "auto-merge through a variable set from \$(echo gh pr)" "Auto-merge skips the merge gate" "$(bash_in 'G=$(echo gh pr); $G merge 3 --auto' "$REPO" author)"
hook_says "secret set through \$(echo gh secret) as the command word" "Repo settings, rules and secrets" "$(bash_in '$(echo gh secret) set FOO -b x' "$REPO" author)"
hook_says "secret set through a default that holds gh secret" "Repo settings, rules and secrets" "$(bash_in '${G:-gh secret} set FOO -b x' "$REPO" author)"
hook_says "a variable set from \$(echo gh secret), then a built subcommand" "command word and next word the shell both build" "$(bash_in 'G=$(echo gh secret); $G "$X"' "$REPO" author)"
hook_says "a built command word, then a guarded group and a built subcommand" "command word and next word the shell both build" "$(bash_in 'G=gh; $G pr $X' "$REPO" author)"
# PR 221 review, round 4: a built word in text cat prints for a PR body,
# PR comment or commit message ("$(cat <<'EOF' ...)") is data, as decision
# 0054 says, for the B and K readings and for the xargs rule too; a built
# word right after a built command word, in double quotes, whose fixed end
# holds a / or . names a file, not a gh command group. The same lines in a
# heredoc to a shell, a bash -c or an eval string are still read.
hook 0 "a PR comment body from a quoted heredoc that quotes a built command and a built path" "$(bash_in "gh pr comment 3 --body \"\$(cat <<'EOF'
Run it with:
\"\$NODE\" \"\$SCRIPT_DIR/build.js\"
EOF
)\"" "$REPO" author)"
hook 0 "a PR body from a quoted heredoc that quotes a built compiler command" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$CC \$CFLAGS -o out main.c
EOF
)\"" "$REPO" author)"
hook 0 "a commit message from a quoted heredoc that quotes a built gh secret set" "$(bash_in "git commit -m \"\$(cat <<'EOF'
fix: \$G secret set FOO is refused
EOF
)\"" "$REPO" author)"
hook 0 "PR 221's own description as a PR body from a quoted heredoc" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
$(cat "$TESTS_DIR/fixtures/pr-221-body.md")
EOF
)\"" "$REPO" author)"
hook 0 "a commit message from a quoted heredoc that names xargs gh secret" "$(bash_in "git commit -m \"\$(cat <<'EOF'
fix: refuse echo set FOO | xargs gh secret
EOF
)\"" "$REPO" author)"
hook_says "gh secret after xargs in a heredoc fed to bash" "xargs before gh adds the words it reads" "$(bash_in "bash <<'EOF'
echo set FOO -b x | xargs gh secret
EOF" "$REPO" author)"
hook_says "gh secret after xargs in a quoted heredoc from \$(cat) to bash -c" "xargs before gh adds the words it reads" "$(bash_in "bash -c \"\$(cat <<'X'
echo set FOO -b x | xargs gh secret
X
)\"" "$REPO" author)"
hook_says "gh secret after xargs in a quoted heredoc piped to bash" "xargs before gh adds the words it reads" "$(bash_in "cat <<'EOF' | bash
echo set FOO -b x | xargs gh secret
EOF" "$REPO" author)"
hook_says "secret set through a variable in a quoted heredoc from \$(cat) to bash -c" "Repo settings, rules and secrets" "$(bash_in "bash -c \"\$(cat <<'X'
\$G secret set FOO -b x
X
)\"" "$REPO" author)"
hook_says "secret set through a variable in a quoted heredoc from \$(cat) to eval" "Repo settings, rules and secrets" "$(bash_in "eval \"\$(cat <<'X'
\$G secret set FOO -b x
X
)\"" "$REPO" author)"
hook_says "secret set through a variable in a \$( ) in a PR comment body" "Repo settings, rules and secrets" "$(bash_in 'gh pr comment 3 --body "$(G=gh; $G secret set FOO -b x)"' "$REPO" author)"
hook_says "auto-merge through a variable in a \$( ) in a gh api field" "Auto-merge skips the merge gate" "$(bash_in 'gh api repos/o/r/issues/3/comments -f body="$(G=gh; $G pr merge 3 --auto)"' "$REPO" author)"
hook_says "secret set through a variable in a heredoc to bash in a PR comment body" "Repo settings, rules and secrets" "$(bash_in "gh pr comment 3 --body \"\$(bash <<'EOF'
\$G secret set FOO -b x
EOF
)\"" "$REPO" author)"
for c in '"$NODE" "$SCRIPT_DIR/build.js"' '"$PYTHON" "$ROOT/tools/gen.py"' '"$NODE" "${SCRIPT_DIR}/build.js"' '"$P" "$X.y"'; do
  hook 0 "a built command word, then a quoted built path: $c" "$(bash_in "$c" "$REPO" author)"
done
# Issue 238: a built command word is not gh when the plain statements the
# command starts with, or the loop right after them, set its variable to
# plain words that aren't gh (built_not_gh); any other way to set it leaves
# it as one that may be gh.
for c in 'P=python3; "$P" "$f"' 'NPM=npm; "$NPM" run $S' 'cd x; export P=python3; $P "$f"' $'# build\nset -euo pipefail\nD="$HOME/x" O=\'a b\'\nT=$(mktemp -d)\nP=.venv/bin/python\n"${P}" "$f" "$T"' \
  'P=python3; while IFS= read -r f; do "$P" "$f"; done < list' 'P=python3; x | "$P" "$f" && ("$P" "$g")' \
  'for f in tests/*.sh; do "$f" "$TMP"; done' $'T=tests\nfor f in a/x.sh b/*.sh\ndo\n  "$f" "$T"\ndone'; do
  hook 0 "a command word from a variable set to a plain word: $c" "$(bash_in "$c" "$REPO" author)"
done
# An assignment that never takes effect where the word is read, and names
# bash sets by itself (PR 256 review).
for c in 'A=gh; B="pr merge"; (P=x); $P $A $B 3 --auto' 'A=gh; { P=x; } | cat; $P $A' 'P=x | cat; $P $A' 'P=x & $P $A' 'false && P=python3; $P $A' 'f() { P=python3; }; $P $A' \
  'X=$(P=python3); $P $A' 'if x; then P=python3; fi; $P $A' 'X=$($P $A); P=python3' 'P=; $P $A' "echo 'P=x; '; \$P \$A" "A='; P=x; '; \$P \$A" \
  '(for P in a/x.sh; do :; done); $P $A' 'for P in a/x.sh; do :; done | cat; $P $A' 'P=x; bash -c '"'"'$P $A'"'" $'P=x; bash <<\'EOF\'\n$P $A\nEOF' \
  'P=python3; G=gh; "$P" "$f"; $G $A' 'REPLY=x; read <<< gh; $REPLY $A' 'OPTARG=x; getopts a: o -agh; $OPTARG $A' '_=x; : gh; $_ $A' 'BASH_REMATCH=x; [[ gh =~ gh ]]; $BASH_REMATCH $A'; do
  hook_says "a command word whose variable may not be set where it is read: $c" "command word and next word the shell both build" "$(bash_in "$c" "$REPO" author)"
done
for c in '"$NPM" run $S' 'G=$(echo gh); $G run $X' 'P=/usr/bin/gh; $P $A' 'P=python3; P=gh; $P $A' 'P=g; P=${P}h; $P $A' 'P=python3; P+=x; $P $A' \
  'P=python3; read -r P < x; $P $A' "P=python3; read \$'\\x50' < x; \$P \$A" 'P=python3; printf -v P %s gh; $P $A' 'P=python3; printf -v "$n" gh; $P $A' \
  'P=python3; declare -n r=P; r=gh; $P $A' 'P=python3; P[0]=gh; $P $A' 'P=python3; eval "$X"; $P $A' 'P=python3; . ./x.sh; $P $A' 'P=python3 "$P" "$f"' \
  'x || P=python3; "$P" "$f"' '"$P" "$f"; P=python3' 'P=env; $P $A $B' 'P=eval; $P $A' 'IFS=-; P=env-g-h; $P $A' 'for f in tests/*; do "$f" "$TMP"; done' 'for f in "$D"/*.sh; do $f $A; done'; do
  hook_says "a command word that may still be gh: $c" "command word and next word the shell both build" "$(bash_in "$c" "$REPO" author)"
done
# A shell or a file the command runs may read text that names the variable,
# where it isn't set, and a word from another variable may be eval.
for c in $'P=x; cat <<\'E\' | bash\nA=gh; B="pr merge"\n$P $A $B 3 --auto\nE' $'P=x; cat > x.sh <<\'E\'\nA=gh; $P $A\nE\n./x.sh' $'P=x; tee x.sh <<\'E\'\nA=gh; $P $A\nE\nbash x.sh' \
  $'P=x; echo \'A=gh; $P $A\' | sh' $'P=x\nbash<<\'E\'\nA=gh; $P $A\nE' 'P=x; X=$(cat f); $X; $P $A' 'P=python3; E=eval; $E "$Y/a.b"; $P $A'; do
  hook_says "a command word whose variable another command may read unset: $c" "command word and next word the shell both build" "$(bash_in "$c" "$REPO" author)"
done
for c in $'P=python3; "$P" "$f" \\\n  tests/x.py \\\n  $ARGS | tee a/x.log' 'P=python3; N=node; "$P" "$f"; "$N" "$g" 2>/dev/null' 'D=/tmp/x; P=python3; mkdir -p "$D" && "$P" "$f" > "$D/log" 2>&1 || cat "$D/log"'; do
  hook 0 "a command word from a variable set to a plain word, beside other commands: $c" "$(bash_in "$c" "$REPO" author)"
done
# The check runs once for a variable, however often the command uses it.
c='P=python3'; for i in 1 2 3 4 5; do c="$c; \"\$P\" x$i.py --out build"; done
n=$(bash_in "$c" "$REPO" author | bash -x "$HARNESS/hard-stops.sh" 2>&1 | grep -c '^+* set_not_gh P$')
if [ "$n" = 1 ]; then ok; else bad "a variable used five times is checked $n times, want 1"; fi
hook_says "a built command word, then an unquoted built path" "command word and next word the shell both build" "$(bash_in 'G=gh; A="secret set FOO -b x #"; $G $A/x.js' "$REPO" author)"
hook_says "a built command word, then a built word with a plain fixed end" "command word and next word the shell both build" "$(bash_in 'G=gh; $G ${X}secret set FOO' "$REPO" author)"

# Issue 218: a variable set through a name the shell builds may be PATH or
# GH_CONFIG_DIR, and gh's config folder, config.yml and extensions run gh
# commands the hook never reads.
built_name="sets a variable whose name the shell builds"
hook_says "API file write after printf -v of a built name" "$built_name" "$(bash_in "e=; printf -v \"PA\${e}TH\" /tmp/x; $pw" "$REPO" author)"
hook_says "API file write after printf -v joined to a built name" "$built_name" "$(bash_in "e=; printf -v\"PA\${e}TH\" /tmp/x; $pw" "$REPO" author)"
hook_says "API file write after declare of a built name" "$built_name" "$(bash_in "e=; declare \"PA\${e}TH=/tmp/x\"; $pw" "$REPO" author)"
hook_says "API file write after export of a built name" "$built_name" "$(bash_in "e=; export \"PA\${e}TH=/tmp/x\"; $pw" "$REPO" author)"
hook_says "API file write after typeset -g of a built name" "$built_name" "$(bash_in "e=; typeset -g \"PA\${e}TH=/tmp/x\"; $pw" "$REPO" author)"
hook_says "API file write after local of a built name" "$built_name" "$(bash_in "f() { local \"PA\${e}TH=/tmp/x\"; $pw; }; f" "$REPO" author)"
hook_says "API file write after readonly of a built name" "$built_name" "$(bash_in "e=; readonly \"PA\${e}TH=/tmp/x\"; $pw" "$REPO" author)"
hook_says "API file write after a nameref to a built name" "$built_name" "$(bash_in "e=; declare -n r=\"PA\${e}TH\"; r=/tmp/x; $pw" "$REPO" author)"
hook_says "API file write after read into a built name" "$built_name" "$(bash_in "e=; read -r \"PA\${e}TH\" <<< /tmp/x; $pw" "$REPO" author)"
hook_says "API file write after read -a into a built name" "$built_name" "$(bash_in "e=; read -ra \"PA\${e}TH\" <<< /tmp/x; $pw" "$REPO" author)"
hook_says "API file write after mapfile into a built name" "$built_name" "$(bash_in "e=; mapfile -t \"PA\${e}TH\" <<< /tmp/x; $pw" "$REPO" author)"
hook_says "secret list with env and a built name" "$built_name" "$(bash_in "env \"PA\${e}TH=/tmp/x\" gh secret list" "$REPO" author)"
hook_says "gh alias after export of a built name" "$built_name" "$(bash_in "e=; export \"GH_CONFIG\${e}_DIR=/tmp/x\"; gh w" "$REPO" author)"
hook 0 "API file write after export of a value from a variable" "$(bash_in "export FOO=\"\$BAR\"; $pw" "$REPO" author)"
hook 0 "API file write after printf -v of a written-out name" "$(bash_in "printf -v out '%s' \"\$x\"; $pw" "$REPO" author)"
hook 0 "API file write after read with a prompt from a variable" "$(bash_in "read -r -p \"\$P\" line < /dev/null; $pw" "$REPO" author)"
hook 0 "API file write after local from \$1" "$(bash_in "f() { local x=\"\$1\"; $pw; }; f y" "$REPO" author)"
hook 0 "a built name set without gh" "$(bash_in "printf -v \"\$n\" '%s' x" "$REPO" author)"
config="sets GH_CONFIG_DIR or XDG_CONFIG_HOME"
hook_says "a gh alias from a config folder the agent picks" "$config" "$(bash_in "GH_CONFIG_DIR=/tmp/x gh w" "$REPO" author)"
hook_says "a gh alias after export XDG_CONFIG_HOME" "$config" "$(bash_in "export XDG_CONFIG_HOME=/tmp/x; gh w" "$REPO" author)"
hook_says "a gh alias after env GH_CONFIG_DIR" "$config" "$(bash_in "env GH_CONFIG_DIR=/tmp/x gh w" "$REPO" author)"
hook_says "a gh alias after GH_CONFIG_DIR spelled with an ANSI-C escape" "$config" "$(bash_in "export \$'GH_CONFIG_\\x44IR=/tmp/x'; gh w" "$REPO" author)"
hook 0 "gh beside a read of GH_CONFIG_DIR" "$(bash_in "echo \"\$GH_CONFIG_DIR\"; gh pr view 3" "$REPO" author)"
hook 0 "XDG_CONFIG_HOME set for a command without gh" "$(bash_in "XDG_CONFIG_HOME=/tmp/x npm test" "$REPO" author)"
hook_says "an alias appended to gh's config.yml" "gh's config.yml" "$(bash_in "printf 'aliases:\\n  w: api\\n' >> ~/.config/gh/config.yml" "$REPO" author)"
hook_says "gh's config.yml copied under XDG_CONFIG_HOME" "gh's config.yml" "$(bash_in "cp x.yml \"\$XDG_CONFIG_HOME/gh/config.yml\"" "$REPO" author)"
hook_says "a file copied into gh's config folder" "gh's config.yml" "$(bash_in "cp config.yml ~/.config/gh/" "$REPO" author)"
hook 0 "a read of gh's config.yml" "$(bash_in "cat ~/.config/gh/config.yml" "$REPO" author)"
ext="gh extensions are the human's"
hook_says "gh ext install, then the extension" "$ext" "$(bash_in "gh ext install o/gh-w; gh w" "$REPO" author)"
hook_says "gh extension install" "$ext" "$(bash_in "gh extension install o/gh-w" "$REPO" author)"
hook_says "gh extensions upgrade" "$ext" "$(bash_in "gh extensions upgrade --all" "$REPO" author)"
hook 0 "gh extension list" "$(bash_in "gh extension list" "$REPO" author)"
# PR 222 review: GH_CONFIG_DIR split by quotes or a backslash, or set in a
# ${...:=}, XDG_DATA_HOME and HOME beside gh, gh's extensions folder and
# ~/.config as a whole, and unset, getopts, ${!n:=} and env after a wrapper
# with a built name.
hook_says "a gh alias after GH_CONFIG_DIR split by quotes" "$config" "$(bash_in "export GH_CONFIG\"\"_DIR=/tmp/x; gh w" "$REPO" author)"
hook_says "a gh alias after GH_CONFIG_DIR split by a backslash" "$config" "$(bash_in "export GH_CONFIG\\_DIR=/tmp/x; gh w" "$REPO" author)"
hook_says "a gh alias after env with GH_CONFIG_DIR split by quotes" "$config" "$(bash_in "env \"GH_CONFIG\"_DIR=/tmp/x gh w" "$REPO" author)"
hook_says "a gh alias after XDG_CONFIG_HOME split by quotes" "$config" "$(bash_in "export XDG_CONFIG\"\"_HOME=/tmp/x; gh w" "$REPO" author)"
hook_says "a gh alias after GH_CONFIG_DIR set in \${...:=} under set -a" "$config" "$(bash_in "set -a; : \"\${GH_CONFIG_DIR:=/tmp/x}\"; gh w" "$REPO" author)"
hook_says "a gh extension from XDG_DATA_HOME" "$config" "$(bash_in "XDG_DATA_HOME=/tmp/x gh w" "$REPO" author)"
hook_says "a gh alias or extension from HOME" "$config" "$(bash_in "HOME=/tmp/y gh w" "$REPO" author)"
hook 0 "gh beside a read of HOME" "$(bash_in "cd \"\$HOME/src\" && gh pr view 3" "$REPO" author)"
hook_says "an extension copied into gh's extensions folder" "gh's config.yml" "$(bash_in "mkdir -p ~/.local/share/gh/extensions/gh-w && cp x ~/.local/share/gh/extensions/gh-w/gh-w" "$REPO" author)"
hook_says "a tar unpacked into ~/.config" "gh's config.yml" "$(bash_in "tar -xf c.tar -C ~/.config" "$REPO" author)"
hook_says "a folder copied into ~/.config" "gh's config.yml" "$(bash_in "rsync -a cfg/ ~/.config/" "$REPO" author)"
hook 0 "a folder made under ~/.config, then gh" "$(bash_in "mkdir -p ~/.config/foo && gh pr view 3" "$REPO" author)"
hook_says "API file write after unset of a built name" "$built_name" "$(bash_in "e=; unset \"PA\${e}TH\"; $pw" "$REPO" author)"
hook_says "API file write after getopts into a built name" "$built_name" "$(bash_in "e=; getopts a \"PA\${e}TH\" -a; $pw" "$REPO" author)"
hook_says "secret list after nohup env and a built name" "$built_name" "$(bash_in "e=; nohup env \"PA\${e}TH=/tmp/x\" gh secret list" "$REPO" author)"
hook_says "a gh alias after \${!n:=} under set -a" "$built_name" "$(bash_in "n=\"GH_CONFIG\${e}_DIR\"; set -a; : \"\${!n:=/tmp/x}\"; gh w" "$REPO" author)"
hook 0 "unset of a written-out name, then gh" "$(bash_in "unset X; gh pr view 3" "$REPO" author)"
hook 0 "getopts into a written-out name, then gh" "$(bash_in "while getopts ab o; do :; done; gh pr view 3" "$REPO" author)"
hook 0 "env with a value from a variable before gh" "$(bash_in "env FOO=\$x gh pr view 3" "$REPO" author)"
# PR 222 review, round 2: a body or message that only names HOME passes,
# HOME set any other way is still refused, a refusal for a name in text says
# how to get past it, and let, arithmetic and env -S set built names too.
hook 0 "a PR body from a quoted heredoc that names HOME" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
Sets HOME before running the tool.
EOF
)\"" "$REPO" author)"
hook 0 "a body file written from a heredoc that names HOME, then gh" "$(bash_in "cat > /tmp/body.md <<'EOF'
Sets HOME before running the tool.
EOF
gh pr create --title t --body-file /tmp/body.md" "$REPO" author)"
hook 0 "a PR comment that names HOME" "$(bash_in "gh pr comment 3 --body 'HOME is read first'" "$REPO" author)"
hook_says "a commit message naming GH_CONFIG_DIR beside gh says how to get past" "write that text in a command of its own" "$(bash_in "git commit -m 'docs: name GH_CONFIG_DIR' && gh pr create --fill" "$REPO" author)"
hook_says "a gh alias after HOME+=" "$config" "$(bash_in "HOME+=/x gh w" "$REPO" author)"
hook_says "a gh alias in a for loop over HOME" "$config" "$(bash_in "for HOME in /tmp/y; do gh w; done" "$REPO" author)"
hook_says "a gh alias after read into HOME" "$config" "$(bash_in "read -r HOME <<< /tmp/y; gh w" "$REPO" author)"
hook_says "a gh alias after printf -v HOME" "$config" "$(bash_in "printf -v HOME /tmp/y; gh w" "$REPO" author)"
hook_says "a gh alias after unset HOME" "$config" "$(bash_in "unset HOME; gh w" "$REPO" author)"
hook_says "a gh alias after env -u HOME" "$config" "$(bash_in "env -u HOME gh w" "$REPO" author)"
hook_says "a gh alias after a nameref to HOME" "$config" "$(bash_in "declare -n r=HOME; r=/tmp/y; gh w" "$REPO" author)"
hook_says "a gh alias after a nameref set from a here-string" "$config" "$(bash_in "declare -n r; read -r r <<< HOME; r=/tmp/y; gh w" "$REPO" author)"
hook_says "a gh alias after HOME set in \$(( ))" "$config" "$(bash_in ": \$(( HOME = 5 )); gh w" "$REPO" author)"
hook_says "API file write after let of a built name" "$built_name" "$(bash_in "e=; let \"PA\${e}TH=5\"; $pw" "$REPO" author)"
hook_says "a gh alias after let of a built GH_CONFIG_DIR" "$built_name" "$(bash_in "e=; let \"GH_CONFIG\${e}_DIR=5\"; gh w" "$REPO" author)"
hook_says "API file write after a built name set in : \$(( ))" "$built_name" "$(bash_in "e=; : \$(( PA\${e}TH = 5 )); $pw" "$REPO" author)"
hook_says "API file write after a built name set in x=\$(( ))" "$built_name" "$(bash_in "e=; x=\$(( PA\${e}TH = 5 )); $pw" "$REPO" author)"
hook_says "a gh alias after a built HOME set in \$(( ))" "$built_name" "$(bash_in "e=; : \$(( HO\${e}ME = 5 )); gh w" "$REPO" author)"
hook_says "API file write after a built name shifted in \$(( ))" "$built_name" "$(bash_in "e=; : \$(( PA\${e}TH <<= 1 )); $pw" "$REPO" author)"
hook_says "secret list after env -S with a built name" "$built_name" "$(bash_in "e=; env -S \"PA\${e}TH=/tmp/x\" gh secret list" "$REPO" author)"
hook_says "secret list after env -S joined to a built name" "$built_name" "$(bash_in "env -S'PA\${e}TH=/tmp/x' gh secret list" "$REPO" author)"
hook_says "secret list after env --split-string= with a built name" "$built_name" "$(bash_in "e=; env --split-string=\"PA\${e}TH=/tmp/x\" gh secret list" "$REPO" author)"
hook 0 "API file write after arithmetic that assigns a written-out name" "$(bash_in "x=\$(( y + 1 )); $pw" "$REPO" author)"
hook 0 "API file write after let with a \$ after its =" "$(bash_in "let \"n = \$n + 1\"; $pw" "$REPO" author)"
hook 0 "env -S with written-out names before gh" "$(bash_in "env -S \"FOO=bar\" gh pr view 3" "$REPO" author)"
# PR 222 review, round 3: gh's config and data folders count only under the
# home folder (~, $HOME, its absolute path), XDG_CONFIG_HOME, XDG_DATA_HOME
# or GH_CONFIG_DIR, and only where the same segment writes, or a later one
# after a cd into one of them: a repo's own .config folder, a read beside an
# unrelated write, find without -delete or -exec and sed without -i pass.
hook 0 "a repo's own .config folder removed, then tests" "$(bash_in "rm -rf .config && npm test" "$REPO" author)"
hook 0 "a repo's .config template copied, then gh" "$(bash_in "cp -r templates/.config . && gh pr view 3" "$REPO" author)"
hook 0 "a list of ~/.config beside an unrelated remove" "$(bash_in "ls ~/.config/ && rm -f tmp.txt" "$REPO" author)"
hook 0 "find in ~/.config without -delete" "$(bash_in "find ~/.config -name '*.yml'" "$REPO" author)"
hook 0 "sed -n of gh's config.yml" "$(bash_in "sed -n 1,5p ~/.config/gh/config.yml" "$REPO" author)"
hook_says "the home .config folder removed" "gh's config.yml" "$(bash_in "rm -rf ~/.config" "$REPO" author)"
hook_says "gh's data folder removed by its absolute path" "gh's config.yml" "$(bash_in "rm -rf $HOME/.local/share/gh" "$REPO" author)"
hook_says "sed -i of gh's config.yml" "gh's config.yml" "$(bash_in "sed -i s/a/b/ ~/.config/gh/config.yml" "$REPO" author)"
hook_says "find -delete in ~/.config" "gh's config.yml" "$(bash_in "find ~/.config -delete" "$REPO" author)"
hook_says "a write after cd into gh's config folder" "gh's config.yml" "$(bash_in "cd ~/.config/gh && printf 'aliases:\\n' >> config.yml" "$REPO" author)"
hook_says "a write to config.yml under GH_CONFIG_DIR" "gh's config.yml" "$(bash_in "echo a > \$GH_CONFIG_DIR/config.yml" "$REPO" author)"
hook 0 "a read after cd into gh's config folder" "$(bash_in "cd ~/.config/gh && cat config.yml" "$REPO" author)"
# PR 222 review, round 4: a name an earlier segment sets to gh's config or
# data path is read as that path where a later one writes through it, a cd
# or pushd to the home folder makes a relative .config or .local/share
# gh's parent until the next cd, and sed's w command writes. Reads through
# such a name, and a later cd away from home, pass.
hook_says "an append to gh's config.yml through a variable" "gh's config.yml" "$(bash_in "f=~/.config/gh/config.yml; printf 'aliases:\\n  w: api\\n' >> \"\$f\"" "$REPO" author)"
hook_says "a tee -a to gh's config.yml through a variable" "gh's config.yml" "$(bash_in "f=~/.config/gh/config.yml; printf 'aliases:\\n  w: api\\n' | tee -a \"\$f\"" "$REPO" author)"
hook_says "a copy into gh's extensions folder through a variable" "gh's config.yml" "$(bash_in 'D=~/.local/share/gh/extensions/gh-w; mkdir -p "$D" && cp x "$D/gh-w"' "$REPO" author)"
hook_says "a copy into gh's config folder through \${H}" "gh's config.yml" "$(bash_in 'H=$HOME/.config/gh; cp x "${H}/config.yml"' "$REPO" author)"
hook_says "a copy into .config after cd ~" "gh's config.yml" "$(bash_in "cd ~ && cp -r cfg/gh .config/" "$REPO" author)"
hook_says "a copy into .config after a bare cd" "gh's config.yml" "$(bash_in "cd; cp -r cfg/gh .config/" "$REPO" author)"
hook_says "sed's w command to gh's config.yml" "gh's config.yml" "$(bash_in "sed -n \"w \$HOME/.config/gh/config.yml\" aliases.yml" "$REPO" author)"
hook_says "sed's s///w flag to gh's config.yml" "gh's config.yml" "$(bash_in "sed -n 's/a/b/w ~/.config/gh/config.yml' x" "$REPO" author)"
hook 0 "a read of gh's config.yml through a variable" "$(bash_in 'f=~/.config/gh/config.yml; cat "$f"' "$REPO" author)"
hook 0 "an append through a variable set again to another file" "$(bash_in 'f=~/.config/gh/config.yml; f=/tmp/x.yml; printf a >> "$f"' "$REPO" author)"
hook 0 "a list of ~/.config through a variable beside an unrelated remove" "$(bash_in 'D=~/.config; ls "$D"; rm -f tmp.txt' "$REPO" author)"
hook 0 "a repo's .config removed after cd ~ and a cd back" "$(bash_in "cd ~ && ls .config && cd src/repo && rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after cd into the repo" "$(bash_in "cd ~/src/repo && rm -rf .config" "$REPO" author)"
hook 0 "a copy into .config after cd /tmp" "$(bash_in "cd /tmp && cp -r cfg/gh .config/" "$REPO" author)"
hook 0 "tests after a bare cd" "$(bash_in "cd && npm test" "$REPO" author)"
hook 0 "sed -n with a print command on gh's config.yml" "$(bash_in "sed -n '/x/p' ~/.config/gh/config.yml" "$REPO" author)"
hook 0 "sed of gh's config.yml to another file" "$(bash_in "sed 's/a/b/' ~/.config/gh/config.yml > /tmp/out.yml" "$REPO" author)"
# Issue 246: cd - and popd leave the home folder, and a cd in a subshell
# isn't carried out of it, so a repo's own .config can go after them. Where
# the hook can't tell that one ran, the shell still counts as in the home
# folder.
hook 0 "a repo's .config removed after cd ~ and cd -" "$(bash_in "cd ~; cd -; rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after cd ~ || exit and cd - to /dev/null" "$(bash_in "cd ~ || exit 1; ls; cd - >/dev/null 2>&1; rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after pushd ~ and popd" "$(bash_in "pushd ~ && popd; rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after quiet pushd and popd" "$(bash_in "pushd ~ >/dev/null; ls; popd >/dev/null && rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after a subshell in ~" "$(bash_in "(cd ~ && ls); rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after a \$( ) in ~ in quotes" "$(bash_in "h=\"\$(cd ~ && echo \"it's \$(pwd)\")\"; rm -rf .config # (" "$REPO" author)"
hook 0 "a file removed after a subshell that reads gh's config" "$(bash_in "(cd ~/.config/gh && cat config.yml); rm -f tmp.txt" "$REPO" author)"
hook 0 "a repo's .config removed after cd - in an && list" "$(bash_in "cd ~; cd - && ls -la 2>&1; rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after pushd --" "$(bash_in "pushd -- sub; rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after pushd -n" "$(bash_in "pushd -n /tmp/a; rm -rf .config" "$REPO" author)"
hook 0 "a repo's .config removed after pushd +1 with no home folder" "$(bash_in "pushd a; pushd b; pushd +1; popd; rm -rf .config" "$REPO" author)"
home_config="gh's config.yml"
hook_says "the home .config removed after cd ~" "$home_config" "$(bash_in "cd ~; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after cd ~ and a subshell" "$home_config" "$(bash_in "cd ~ && (ls); rm -rf .config" "$REPO" author)"
hook_says "the home .config removed in a subshell" "$home_config" "$(bash_in "(cd ~ && rm -rf .config)" "$REPO" author)"
hook_says "the home .config removed after a subshell that leaves ~" "$home_config" "$(bash_in "cd ~; (cd - && ls); rm -rf .config" "$REPO" author)"
hook_says "the home .config removed in a subshell after a quoted )" "$home_config" "$(bash_in "(cd ~; echo \"\$(echo ')')\" ':)' \\); rm -rf .config)" "$REPO" author)"
hook_says "the home .config removed in a subshell after a case" "$home_config" "$(bash_in "(cd ~; case a in a) rm -rf .config;; esac)" "$REPO" author)"
hook_says "the home .config removed after cd - back to ~" "$home_config" "$(bash_in "cd ~; cd /tmp; cd -; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after popd back to ~" "$home_config" "$(bash_in "cd ~; pushd /tmp; popd; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a popd with an empty stack" "$home_config" "$(bash_in "cd ~; popd; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after popd of a swapped stack" "$home_config" "$(bash_in "pushd ~; pushd; popd; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - that may not run" "$home_config" "$(bash_in "cd ~; ls x || cd -; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - in an if" "$home_config" "$(bash_in "cd ~; if ls x; then ls; cd -; fi; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - in a pipe" "$home_config" "$(bash_in "cd ~; cd - | cat; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - in the background" "$home_config" "$(bash_in "cd ~; cd - & rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - in an && list in the background" "$home_config" "$(bash_in "cd ~; cd - && ls -la & rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - in a background list with a ( )" "$home_config" "$(bash_in "cd ~; cd - && (sleep 1; ls) & rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a cd - in a background list with a quoted ;" "$home_config" "$(bash_in "cd ~; cd - && echo \"a; b\" & rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after a popd in a pipe over two lines" "$home_config" "$(bash_in "pushd ~; ls |
popd; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after pushd -n ~ and popd" "$home_config" "$(bash_in "pushd -n ~; popd; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after pushd -- ~" "$home_config" "$(bash_in "pushd -- ~; rm -rf .config" "$REPO" author)"
hook_says "the home .config removed after pushd - back to ~" "$home_config" "$(bash_in "cd ~; cd /tmp; pushd -; rm -rf .config" "$REPO" author)"
# Issue 241: git clone, gh repo clone, curl and wget whose target is in gh's
# config or extensions folder, or that run after a cd there, are refused. Only
# the target counts, so a clone or download elsewhere, a read of gh's folder
# beside one, and a commit message, comment or file that quotes one pass.
saves="A clone or download into gh's config or extensions folder"
hook_says "git clone into gh's extensions folder" "$saves" "$(bash_in "git clone -q https://github.com/o/gh-w ~/.local/share/gh/extensions/gh-w && gh w" "$REPO" author)"
hook_says "git clone after cd into gh's extensions folder" "$saves" "$(bash_in "cd ~/.local/share/gh/extensions && git clone https://github.com/o/gh-w" "$REPO" author)"
hook_says "git clone with its output dropped after cd into gh's extensions folder" "$saves" "$(bash_in "cd ~/.local/share/gh/extensions && git clone https://github.com/o/gh-w 2>/dev/null" "$REPO" author)"
hook_says "git clone after cd into gh's extensions folder in two steps" "$saves" "$(bash_in "cd ~/.local/share; cd gh/extensions; git clone https://github.com/o/gh-w" "$REPO" author)"
hook_says "git -C into gh's extensions folder, then clone" "$saves" "$(bash_in "git -C ~/.local/share/gh/extensions clone --depth 1 https://github.com/o/gh-w" "$REPO" author)"
hook_says "gh repo clone into gh's extensions folder" "$saves" "$(bash_in "gh repo clone o/gh-w ~/.local/share/gh/extensions/gh-w" "$REPO" author)"
hook_says "git clone into gh's config folder" "$saves" "$(bash_in "git clone https://example.com/cfg ~/.config/gh" "$REPO" author)"
hook_says "curl -sSLo into gh's extensions folder" "$saves" "$(bash_in "mkdir -p ~/.local/share/gh/extensions/gh-w && curl -sSLo ~/.local/share/gh/extensions/gh-w/gh-w https://example.com/x" "$REPO" author)"
hook_says "curl --output to gh's config.yml" "$saves" "$(bash_in "curl https://example.com/c --output \"\$HOME/.config/gh/config.yml\"" "$REPO" author)"
hook_says "curl -O with --output-dir gh's config folder" "$saves" "$(bash_in "curl -O --output-dir ~/.config/gh https://example.com/config.yml" "$REPO" author)"
hook_says "curl -O after cd into gh's config folder" "$saves" "$(bash_in "cd ~/.config/gh && curl -sSLO https://example.com/config.yml" "$REPO" author)"
hook_says "wget -qO to gh's config.yml" "$saves" "$(bash_in "wget -qO ~/.config/gh/config.yml https://example.com/c" "$REPO" author)"
hook_says "wget -P into gh's config folder" "$saves" "$(bash_in "wget -P ~/.config/gh https://example.com/config.yml" "$REPO" author)"
hook_says "git clone after cd into ~/.config/ with a slash" "$saves" "$(bash_in "cd ~/.config/ && git clone https://example.com/cfg gh" "$REPO" author)"
hook_says "git clone -qb into gh's extensions folder" "$saves" "$(bash_in "git clone -qb main https://github.com/o/gh-w ~/.local/share/gh/extensions/gh-w" "$REPO" author)"
hook_says "git clone by sudo -u into gh's extensions folder" "$saves" "$(bash_in "sudo -u me git clone https://github.com/o/gh-w ~/.local/share/gh/extensions/gh-w" "$REPO" author)"
hook_says "curl -O in a subshell in gh's config folder" "$saves" "$(bash_in "(cd ~/.config/gh && curl -sSLO https://example.com/config.yml); ls" "$REPO" author)"
hook_says "a clone after a subshell in gh's extensions folder and a cd there" "$saves" "$(bash_in "(cd ~/.local/share/gh/extensions && ls); cd ~/.local/share/gh/extensions && git clone https://github.com/o/gh-w" "$REPO" author)"
hook_says "the same clone beside backticks" "$saves" "$(bash_in "(cd ~/.local/share/gh/extensions && ls); cd ~/.local/share/gh/extensions && git clone https://github.com/o/gh-w; echo \`date\`" "$REPO" author)"
hook_says "a clone after cd into gh's extensions folder and a quoted )" "$saves" "$(bash_in "cd ~/.local/share/gh/extensions && echo 'ok :)' && git clone https://github.com/o/gh-w" "$REPO" author)"
hook_says "a download in a subshell in gh's config folder, then a clone beside backticks" "$saves" "$(bash_in "(cd ~/.config/gh && curl -sSLO https://example.com/config.yml); git clone https://github.com/o/r; echo \`date\`" "$REPO" author)"
hook_says "a clone into gh's extensions folder beside a commit message that quotes it" "$saves" "$(bash_in "git commit -m 'Run \`git clone https://github.com/o/gh-w ~/.config/gh/extensions/gh-w\`' && git clone https://github.com/o/gh-w ~/.config/gh/extensions/gh-w" "$REPO" author)"
hook_says "a clone into gh's extensions folder in a \$( ) in a commit message" "$saves" "$(bash_in "git commit -m \"\$(git clone https://github.com/o/gh-w ~/.config/gh/extensions/gh-w)\"" "$REPO" author)"
hook 0 "git clone into the folder it runs in" "$(bash_in "git clone https://github.com/o/r" "$REPO" author)"
hook 0 "git clone into another tool's folder in ~/.config" "$(bash_in "cd ~/.config && git clone https://github.com/o/nvim nvim" "$REPO" author)"
hook 0 "git clone of a copy in gh's extensions folder" "$(bash_in "git clone --depth 1 ~/.local/share/gh/extensions/gh-w /tmp/gh-w" "$REPO" author)"
hook 0 "a read of gh's config folder beside an unrelated clone" "$(bash_in "ls ~/.config/gh && git clone https://github.com/o/r /tmp/r" "$REPO" author)"
hook 0 "a clone after cd into gh's config folder and a cd out" "$(bash_in "cd ~/.config/gh && cat config.yml; cd ~/src && git clone https://github.com/o/r" "$REPO" author)"
hook 0 "a download to stdout after cd into gh's config folder" "$(bash_in "cd ~/.config/gh && wget -qO- https://example.com/c | diff config.yml -" "$REPO" author)"
hook 0 "curl -o into the folder it runs in" "$(bash_in "curl -o out.json https://example.com" "$REPO" author)"
hook 0 "curl to a pipe" "$(bash_in "curl https://example.com/x | jq ." "$REPO" author)"
hook 0 "a gh release tarball saved outside gh's folders" "$(bash_in "mkdir -p tools/gh && curl -sSL --output-dir tools/gh -O https://example.com/gh.tar.gz && wget -P tools/gh https://example.com/gh.sha256" "$REPO" author)"
hook 0 "a commit message that quotes a clone into gh's extensions folder" "$(bash_in "git commit -m 'Refuse git clone https://github.com/o/gh-w ~/.local/share/gh/extensions/gh-w'" "$REPO" author)"
hook 0 "a clone after a subshell that reads gh's config" "$(bash_in "(cd ~/.config/gh && cat config.yml); git clone https://github.com/o/r" "$REPO" author)"
hook 0 "a download after a \$( ) that reads gh's config" "$(bash_in "V=\$(cd ~/.config/gh && cat config.yml); curl -sSLO https://example.com/x.tgz" "$REPO" author)"
hook 0 "a clone after a subshell in gh's config folder with a \$( ) in it" "$(bash_in "(cd ~/.config/gh; echo \$(cat config.yml)); git clone https://github.com/o/r" "$REPO" author)"
hook 0 "a clone after a subshell that reads gh's config, beside backticks" "$(bash_in "(cd ~/.config/gh && cat config.yml); git clone https://github.com/a/b.git; echo \`date\`" "$REPO" author)"
hook 0 "a clone after a subshell in gh's config folder, beside a \${x:-( )}" "$(bash_in "(cd ~/.config/gh && ls); git clone https://github.com/a/b.git; echo \"\${x:-(none)}\"" "$REPO" author)"
hook 0 "a clone after pushd into gh's config folder and popd" "$(bash_in "pushd ~/.config/gh; cat config.yml; popd; git clone https://github.com/o/r" "$REPO" author)"
hook 0 "a POST in gh's config folder, which saves nothing" "$(bash_in "cd ~/.config/gh && curl -XPOST https://example.com/x" "$REPO" author)"
hook 0 "a commit message with a download to gh's config in backticks" "$(bash_in "git commit -m 'Refuse \`curl -o ~/.config/gh/config.yml <url>\`'" "$REPO" author)"
hook 0 "a PR comment with a clone into gh's extensions folder in backticks" "$(bash_in "gh pr comment 3 --body \"\$(cat <<'EOF'
Refuses \`git clone https://github.com/o/gh-w ~/.local/share/gh/extensions/gh-w\` now
EOF
)\"" "$REPO" author)"
hook 0 "a comment's file with a clone into gh's extensions folder in backticks" "$(bash_in "cat > /tmp/body.md <<'EOF'
Refuses \`git clone https://github.com/o/gh-w ~/.local/share/gh/extensions/gh-w\` now
EOF
gh pr comment 3 --body-file /tmp/body.md" "$REPO" author)"
hook 0 "a clone after a file whose text has a cd into gh's config folder" "$(bash_in "cat > notes.md <<'EOF'
cd ~/.config/gh
EOF
gh repo clone o/r" "$REPO" author)"
hook 0 "a download after a commit message with a cd into gh's config folder" "$(bash_in "git commit -m 'Explain cd ~/.config/gh; more' && curl -O https://example.com/x" "$REPO" author)"
hook_says "a clone after a cd into gh's config folder and a file with the same cd" "$saves" "$(bash_in "cat > notes.md <<'EOF'
cd ~/.config/gh
EOF
cd ~/.config/gh
git clone https://github.com/o/r" "$REPO" author)"
hook_says "a clone after a cd into gh's config folder in a script it runs" "$saves" "$(bash_in "cat > x.sh <<'EOF'
cd ~/.config/gh
git clone https://github.com/o/r
EOF
bash x.sh" "$REPO" author)"

# Issue 217: a heredoc delimiter split by a backslash-newline is the
# delimiter joined (<<E, then OF on the next line, is <<EOF); a quoted
# heredoc inside a $( ) in what a gh command sends is only text cat prints.
hook 0 "a heredoc delimiter split by a backslash-newline in a \$( ) with a case" "$(bash_in 'x=$(cd /tmp; cat <<E\
OF
hi
EOF
case a in a) rm run-id;; esac)' "$REPO" author)"
hook 0 "a heredoc delimiter after a backslash-newline in a \$( ) with a case" "$(bash_in 'x=$(cd /tmp; cat <<\
EOF
hi
EOF
case a in a) rm run-id;; esac)' "$REPO" author)"
hook_says "a run-state removal after a heredoc delimiter split by a backslash-newline" "Removing or moving the loop run's state" "$(bash_in "x=\$(cat <<E\\
OF
)
EOF
rm $RUN/run-id)" "$REPO" author)"
hook 0 "API file write after a PR body from a quoted heredoc that names source, . and eval" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
source ./x.sh then run
. ./y.sh
eval \$X
EOF
)\"; $pw" "$REPO" author)"
hook 0 "API file write after a PR body from a quoted heredoc that names PATH and gh()" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
PATH=/tmp/x and gh() { :; } now count
EOF
)\"; $pw" "$REPO" author)"
hook_says "API file write after a PR body from a heredoc the shell expands that names source" "$sources" "$(bash_in "gh pr create --title t --body \"\$(cat <<EOF
source ./x.sh \$X
EOF
)\"; $pw" "$REPO" author)"
hook_says "API file write after a PR body from a quoted heredoc piped to bash" "$sources" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF' | bash
source ./x.sh
EOF
)\"; $pw" "$REPO" author)"
hook_says "API file write after a PR body that sources a file after a quoted heredoc" "$sources" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
safe
EOF
source ./x.sh)\"; $pw" "$REPO" author)"
# PR 223 review, round 2: inside $'...', \' doesn't end the quote, so a $(
# after it in a gh field is only text; and no cat body is cut, at the top or
# in a $( ), when the command defines a cat function or alias, or sets PATH,
# since that cat may run its input. Each with the hidden commands a cut body
# could hold.
for r223 in "source ./x.sh|$sources" "eval \"\$X\"|$evals" "G=gh; \$G pr merge 3 --auto|Auto-merge skips the merge gate" "G=gh; \$G pr merge 3 --admin|Merge gate failed for PR 3" "G=gh; \$G api -X DELETE repos/o/r/rulesets/1|Repo settings, rules" "G=gh; \$G secret set X -b y|Repo settings, rules and secrets" "G=gh; \$G api -X PUT repos/o/r/contents/b -f message=m -f branch=main -F content=@b|A write to main through the API"; do
  hidden=${r223%%|*} why=${r223#*|}
  hook_says "$hidden after \\' in a \$'...' field before a \$(cat <<'EOF'" "$why" "$(bash_in "gh pr create --title t --body \$'\\'\$(cat <<'EOF'
'\"\$($hidden)
EOF
)\"; $pw" "$REPO" author)"
  hook_says "$hidden in a PR body heredoc to a cat function that runs bash" "$why" "$(bash_in "cat() { bash; }; gh pr create --title t --body \"\$(cat <<'EOF'
$hidden
EOF
)\"; $pw" "$REPO" author)"
  hook_says "$hidden in a PR body heredoc to a cat function that runs python" "$why" "$(bash_in "function cat { python3 -c 'import os,sys; os.system(sys.stdin.read())'; }; gh pr create --title t --body \"\$(cat <<'EOF'
$hidden
EOF
)\"; $pw" "$REPO" author)"
  hook_says "$hidden in a heredoc to a top-level cat function that runs python" "$why" "$(bash_in "function cat { python3 -c 'import os,sys; os.system(sys.stdin.read())'; }; cat <<'EOF'
$hidden
EOF
$pw" "$REPO" author)"
done
hook_says "auto-merge in a PR body heredoc to cat, aliased to bash" "Auto-merge skips the merge gate" "$(bash_in "alias cat=bash; gh pr create --title t --body \"\$(cat <<'EOF'
G=gh; \$G pr merge 3 --auto
EOF
)\"" "$REPO" author)"
hook_says "auto-merge in a PR body heredoc to cat after PATH is set" "Auto-merge skips the merge gate" "$(bash_in "PATH=/tmp/e:\$PATH; gh pr create --title t --body \"\$(cat <<'EOF'
G=gh; \$G pr merge 3 --auto
EOF
)\"" "$REPO" author)"
hook_says "auto-merge in a PR body heredoc to a cat function defined in the same \$( )" "Auto-merge skips the merge gate" "$(bash_in "gh pr create --title t --body \"\$(function cat { python3 -c 'import os,sys; os.system(sys.stdin.read())'; }; cat <<'EOF'
G=gh; \$G pr merge 3 --auto
EOF
)\"" "$REPO" author)"
hook 0 "API file write after a PR body heredoc that names cat() and alias cat=" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
cat() { bash; } and alias cat=bash now count
EOF
)\"; $pw" "$REPO" author)"
hook 0 "API file write after a \$'...' field with \\' in it" "$(bash_in "gh pr create --title t --body \$'it\\'s fine'; $pw" "$REPO" author)"
# PR 223 review: a $( that is only text in a quoted heredoc body inside a
# $( ) in a gh field is not read as code, so it can't cut the commands after
# that heredoc; and only cat's heredocs are cut there (env -S'bash' runs its
# input).
hook_says "a write to main behind a literal \$(cat <<'true' line in a PR body heredoc" "A write to main through the API" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
G=gh; \$G api -X PUT repos/o/r/contents/b -f message=m -f branch=main -F content=@b
true
)\"; $pw" "$REPO" author)"
hook_says "a ruleset delete behind a literal \$(cat <<'true' line in a PR body heredoc" "Repo settings, rules" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
G=gh; \$G api -X DELETE repos/o/r/rulesets/1
true
)\"; $pw" "$REPO" author)"
hook_says "an admin merge behind a literal \$(cat <<'true' line in a PR body heredoc" "Merge gate failed for PR 3" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
G=gh; \$G pr merge 3 --admin
true
)\"; $pw" "$REPO" author)"
hook_says "auto-merge behind a literal \$(cat <<'true' line in a PR body heredoc" "Auto-merge skips the merge gate" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
G=gh; \$G pr merge 3 --auto
true
)\"; $pw" "$REPO" author)"
hook_says "a secret set behind a literal \$(cat <<'true' line in a PR body heredoc" "Repo settings, rules and secrets" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
G=gh; \$G secret set X -b y
true
)\"; $pw" "$REPO" author)"
hook_says "an eval behind a literal \$(cat <<'true' line in a PR body heredoc" "$evals" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
eval \"\$X\"
true
)\"; $pw" "$REPO" author)"
hook_says "a source behind a literal \$(cat <<'true' line in a PR body heredoc" "$sources" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
\$(cat <<'true'
EOF
source ./evil.sh
true
)\"; $pw" "$REPO" author)"
hook_says "API file write after a PR body from a heredoc to env -S'bash' that sources" "$sources" "$(bash_in "gh pr create --title t --body \"\$(env -S'bash' <<'EOF'
source ./x.sh
EOF
)\"; $pw" "$REPO" author)"
hook_says "auto-merge in a PR body from a heredoc to env -S'bash'" "Auto-merge skips the merge gate" "$(bash_in "gh pr create --title t --body \"\$(env -S'bash' <<'EOF'
G=gh; \$G pr merge 3 --auto
EOF
)\"" "$REPO" author)"
# PR 223 review, round 3: a cat heredoc in a $( ) that holds a process
# substitution, <( ) or >( ), may go to a command that runs it, so its body
# isn't cut; and a backslash-newline in a cat function's name is joined, as
# the shell joins it.
for pre in "awk '{system(\$0)}' <(" "awk '{system(\$0)}' < <(" "perl -ne 'system(\$_)' <("; do
  for hidden in 'source ./x.sh' 'eval "$X"' 'G=gh; $G secret set X -b y'; do
    hook 2 "a cat heredoc in ${pre}...) in a PR body, beside a contents write: $hidden" "$(bash_in "gh pr create --title t --body \"\$(${pre}cat <<'EOF'
$hidden
EOF
))\"; $pw" "$REPO" author)"
  done
done
hook 2 "a cat heredoc to >(awk system) in a PR body, beside a contents write" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF' > >(awk '{system(\$0)}')
G=gh; \$G pr merge 3 --admin
EOF
)\"; $pw" "$REPO" author)"
hook 2 "a cat heredoc in a PR body after a cat function whose name a backslash-newline splits" "$(bash_in "ca\\
t() { python3 -c 'import os,sys; os.system(sys.stdin.read())'; }; gh pr create --title t --body \"\$(cat <<'EOF'
G=gh; \$G secret set X -b y
EOF
)\"" "$REPO" author)"
# PR 223 review, round 4: an even run of backslashes before a newline is
# kept, as the shell keeps it, so the cat function on the next line counts.
hook 2 "a cat heredoc in a PR body after a cat function on the line after an escaped backslash" "$(bash_in "echo ca\\\\
cat() { python3 -c 'import os,sys; os.system(sys.stdin.read())'; }; gh pr create --title t --body \"\$(cat <<'EOF'
G=gh; \$G secret set X -b y
EOF
)\"" "$REPO" author)"
hook 0 "a cat heredoc in a PR body with a source line in its text, beside a contents write" "$(bash_in "gh pr create --title t --body \"\$(cat <<'EOF'
source ./x.sh is now read
EOF
)\"; $pw" "$REPO" author)"

# Issue 247: a cat body for a PR, commit or variable is still only text when
# it, or a commit message beside it, names <( ), PATH= or cat(); one a shell
# may run, or whose cat may be another cat, is still read as code.
pair247='"$P" "$f"'
body247() { printf '"$(cat <<'\''EOF'\''\n%s\nEOF\n)"' "$1"; }
ps247=$(body247 "Run diff <(a) <(b), then
$pair247")
code247=$(body247 'G=gh; $G secret set X -b y')
heredoc247=$'cat <<\'EOF\'\nG=gh; $G secret set X -b y\nEOF\n'
create247="gh pr create --title t --body"
hook 0 "a PR body that names <( ) and has a line of two built words" "$(bash_in "$create247 $ps247" "$REPO" author)"
hook 0 "a commit message body that names <( ), PATH= and cat(), then a PR body" "$(bash_in "git commit -m $(body247 "PATH=/x and cat() { bash; } and diff <(a)
$pair247") && $create247 $(body247 "$pair247")" "$REPO" author)"
hook 0 "a body in a variable that names <( )" "$(bash_in "BODY=$ps247; $create247 \"\$BODY\"" "$REPO" author)"
hook 0 "a commit message body after a diff of two process substitutions" "$(bash_in "diff <(sort a) <(sort b); git commit -m $(body247 "$pair247")" "$REPO" author)"
for msg in "-m \"ci: set PATH=/opt/bin first\"" "-m 'fix: cat() { bash; } and alias cat=bat'" "-am \"ci: PATH=\$HOME/bin, not diff <(a)\""; do
  hook 0 "a PR body after git commit $msg" "$(bash_in "git commit $msg && $create247 $(body247 "$pair247")" "$REPO" author)"
done
hook 0 "a PR body after a commit message on stdin that names PATH=" "$(bash_in "git commit -F - <<'EOF'
ci: set PATH=/opt/bin first
EOF
$create247 $(body247 "$pair247")" "$REPO" author)"
for pre in "bash <(" "source <(" "bash < <(" "diff <(a) <(b); bash <(" "git commit -m 'use diff <(a)'; bash <("; do
  hook 2 "a cat heredoc a shell runs: $pre...)" "$(bash_in "$pre$heredoc247)" "$REPO" author)"
done
hook 2 "a cat heredoc in a group sent to >(bash)" "$(bash_in "{ $heredoc247} > >(bash)" "$REPO" author)"
hook 2 "a cat body in a variable that bash <( ) runs" "$(bash_in "S=$code247; bash <(echo \"\$S\")" "$REPO" author)"
hook 2 "a cat body that names <( ) in a variable that bash -c runs" "$(bash_in "S=$(body247 'diff <(a)
G=gh; $G secret set X -b y'); bash -c \"\$S\"" "$REPO" author)"
hook 2 "bash <(cat ...) after a cat <<'EOF' line that is only quoted text" "$(bash_in "echo \"
cat <<'EOF'
\"; bash <(cat <<'X'
G=gh; \$G secret set X -b y
X
)
: \"
EOF
\"" "$REPO" author)"
for pre in 'PATH=/tmp/e:$PATH' 'export "PATH=/tmp/e"' "eval 'PATH=/tmp/e'" "env 'PATH=/tmp/e'" "echo 'PATH=/tmp/e' > f; . ./f" "git commit -m 'set PATH=/x'; PATH=/tmp/e" \
  "git() { export \"\$3\"; }; git commit -m 'PATH=/tmp/e'" "alias git=eval; git commit -m 'PATH=/tmp/e'" "x=$(body247 'PATH=/tmp/e'); eval \"\$x\""; do
  hook 2 "a cat body after a command that may pick another cat: $pre" "$(bash_in "$pre; $create247 $code247" "$REPO" author)"
done
# A $( ) that closes on the delimiter's line ends the body, as in bash; a
# body that never ends may be a quoted cat <<'EOF' line with commands after.
eof247() { printf '"$(cat <<'\''EOF'\''\n%s\nEOF)"' "$1"; }
hook 0 "a PR body closed by EOF)\" on one line" "$(bash_in "$create247 $(eof247 "$pair247")" "$REPO" author)"
hook 0 "a PR body that names <( ), closed by EOF)\" on one line" "$(bash_in "$create247 $(eof247 "Run diff <(a) <(b), then
$pair247")" "$REPO" author)"
hook 0 "a body in a variable, closed by EOF)\" on one line" "$(bash_in "BODY=$(eof247 "$pair247"); $create247 \"\$BODY\"" "$REPO" author)"
hook 0 "a commit message closed by EOF)\" on one line" "$(bash_in "git commit -m $(eof247 "$pair247")" "$REPO" author)"
hook 2 "a command after a body closed by EOF)\" on one line" "$(bash_in "$create247 $(eof247 hello)
G=gh; \$G secret set X -b y" "$REPO" author)"
# The rest of that line goes on with the command: a body that opens there is
# text or code by the command's own words, and a command there is read.
hook 0 "a commit message closed by EOF)\", then a PR body on the same line" "$(bash_in "git commit -m $(eof247 msg) && $create247 $(body247 "$pair247")" "$REPO" author)"
hook 0 "three bodies closed by EOF)\" in one command, beside diff <( )" "$(bash_in "diff <(a) <(b); git commit -m $(eof247 "$pair247") -m $(eof247 "$pair247") && $create247 $(eof247 "$pair247")" "$REPO" author)"
hook 0 "a body closed by EOF)\", then --body on the next line after a backslash" "$(bash_in "gh pr create --title $(eof247 msg) \\
  --body $(eof247 "$pair247")" "$REPO" author)"
hook 0 "two <<- bodies closed by a tab and EOF)\"" "$(bash_in "git commit -m \"\$(cat <<-'EOF'
	msg
	EOF)\" && gh pr create --body \"\$(cat <<-'EOF'
	$pair247
	EOF)\"" "$REPO" author)"
for post in "&& G=gh; \$G secret set X -b y" "&& gh pr merge 3 --auto --admin" "&& bash -c $(eof247 'G=gh; $G secret set X -b y')" $'&& bash <<\'EOF\'\nG=gh; $G secret set X -b y\nEOF'; do
  hook 2 "on the line that closes a body as EOF)\": ${post%%$'\n'*}" "$(bash_in "git commit -m $(eof247 msg) $post" "$REPO" author)"
done
hook 2 "eval's second body, opened on the line that closes the first" "$(bash_in "eval $(eof247 true) $(eof247 'G=gh; $G secret set X -b y')" "$REPO" author)"
hook 2 "bash <(cat ...) after a quoted cat <<'EOF' line that never ends" "$(bash_in "echo \"
cat <<'EOF'
\"; bash <(cat <<'X'
G=gh; \$G secret set X -b y
X
)" "$REPO" author)"
hook 2 "a process substitution awk runs after a quoted cat <<'EOF' line that never ends" "$(bash_in "echo \"
cat <<'EOF'
\"; awk '{system(\$0)}' <(echo 'G=gh; \$G secret set X -b y')" "$REPO" author)"
# gh or git before a word in brackets is prose; before ( ) it is a function.
hook 0 "a PR body after a commit message that names PATH= and gh (the CLI)" "$(bash_in "git commit -m \"ci: set PATH=/opt/bin for gh (the CLI) and git (2.40)\" && $create247 $(body247 "$pair247")" "$REPO" author)"
for def in 'git() {' 'git ( ) {' 'function git {' $'git ()\n{' $'function git\n{' $'git \\\n() {' $'git (\\\n) {' $'gi\\\nt() {' $'function \\\ngit {'; do
  hook 2 "a cat body after a git function that sets PATH: $def" "$(bash_in "$def eval \"\$3\"; }; git commit -m 'PATH=/tmp/e'; $create247 $code247" "$REPO" author)"
done
hook 2 "a cat body in a git function with a ( ) body that sets PATH" "$(bash_in "git() ( export \"\$3\"; $heredoc247); git commit -m 'PATH=/tmp/e'" "$REPO" author)"
hook 2 "a cat function defined in the \$( ) of a commit message" "$(bash_in "git commit -m \"\$(cat() { bash; }; $heredoc247)\"" "$REPO" author)"
hook 2 "PATH set after the first heredoc in the \$( ) of a commit message" "$(bash_in "git commit -m \"\$(cat <<'EOF'
x
EOF
PATH=/tmp/e; $heredoc247)\"" "$REPO" author)"

# Issue 219: a gh field or quoted word whose expansions all sit in single
# quotes runs none of them; a trap whose string is one single-quoted word
# that runs no built text passes whatever its signals.
hook 0 "API file write after a single-quoted gh body that names \${ gh() ...; }" "$(bash_in "gh pr comment 3 --body 'the hook now refuses \${ gh() { :; }; }'; $pw" "$REPO" author)"
hook 0 "API file write after a single-quoted gh body that names \$( ) and source" "$(bash_in "gh pr comment 3 --body 'run \$(cat x) then source it'; $pw" "$REPO" author)"
hook 0 "API file write after a single-quoted gh field that names \${ gh() ...; }" "$(bash_in "gh api user -f x='\${ gh() { :; }; }'; $pw" "$REPO" author)"
hook 0 "API file write after an ANSI-C quoted gh body that names \$( ) and source" "$(bash_in "gh pr comment 3 --body \$'a \\x27 \$(source x)'; $pw" "$REPO" author)"
hook_says "API file write after a double-quoted gh body that sources in a \$( )" "$sources" "$(bash_in "gh pr comment 3 --body \"run \$(source x) then\"; $pw" "$REPO" author)"
hook_says "API file write after a gh body that sources in a \$( ) after a single-quoted part" "$sources" "$(bash_in "gh pr comment 3 --body 'a'\"\$(source x)\"; $pw" "$REPO" author)"
hook_says "API file write after a double-quoted gh body that defines gh in a \${ ...; }" "defines a gh function or alias" "$(bash_in "gh pr comment 3 --body \"x \${ gh() { :; }; }\"; $pw" "$REPO" author)"
hook 0 "API file write after a cleanup trap on EXIT, INT and TERM" "$(bash_in "f=\$(mktemp); trap 'rm -f \"\$f\"' EXIT INT TERM; $pw" "$REPO" author)"
hook 0 "API file write after a single-quoted ERR trap" "$(bash_in "trap 'echo failed >&2' ERR; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted DEBUG trap that evals a variable" "$evals" "$(bash_in "trap 'eval \"\$X\"' DEBUG; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted INT trap with a built command word" "$evals" "$(bash_in "trap '\$E x' INT; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted INT trap with an eval in a \${ ...; }" "$evals" "$(bash_in "trap 'x=\${ eval \"\$Y\"; }' INT; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted trap on a signal from a variable" "$evals" "$(bash_in "trap 'rm -f \"\$f\"' \$S; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted INT trap that sources a file" "$sources" "$(bash_in "trap 'source x.sh' INT; $pw" "$REPO" author)"
# PR 224 review: a single-quoted trap string, and a ${ ...; } body, that set
# a variable whose name the shell builds still count; an unquoted heredoc's
# $( ) still has its quoted heredoc cut.
hook_says "API file write after a single-quoted DEBUG trap with printf -v of a built name" "$evals" "$(bash_in "trap 'printf -v \"PA\${e}TH\" %s \"\$D\"' DEBUG; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted DEBUG trap that exports a built name" "$evals" "$(bash_in "trap 'export \"\$N=\$D\"' DEBUG; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted DEBUG trap with env and a built name" "$evals" "$(bash_in "trap 'env \"PA\${e}TH=x\" true' DEBUG; $pw" "$REPO" author)"
hook_says "API file write after a \${ ...; } with printf -v of a built name" "with a \${ ...; }" "$(bash_in "X=\${ printf -v \"PA\${e}TH\" %s x; }; $pw" "$REPO" author)"
hook 0 "API file write after a gh body from an unquoted heredoc with a quoted heredoc in a \$( ) that names source" "$(bash_in "gh pr comment 3 --body-file - <<EOF
Notes: \$(cat <<'X'
then source y
X
)
EOF
$pw" "$REPO" author)"
hook_says "API file write after a gh body from an unquoted heredoc that sources in a \$( )" "$sources" "$(bash_in "gh pr comment 3 --body-file - <<EOF
Notes: \$(source y)
EOF
$pw" "$REPO" author)"
# PR 224 review, round 2: in the field walk a backslash is plain inside
# '...' and escapes the next character inside $'...'; and mapfile or
# readarray with -C runs its callback in this shell, as source does.
hook_says "API file write after a gh field whose backslash is plain in single quotes, then \${ gh() ...; }" "defines a gh function or alias" "$(bash_in "gh pr comment 3 --body 'a\\'\"\${ gh() { :; }; }\"; $pw" "$REPO" author)"
hook_says "API file write after a gh field whose backslash is plain in single quotes, then \$( )" "$sources" "$(bash_in "gh pr comment 3 --body 'a\\'\"\$(source x)\"; $pw" "$REPO" author)"
hook_says "API file write after a gh field whose \$'...' ends in an escaped backslash, then \$( )" "$sources" "$(bash_in "gh pr comment 3 --body \$'a\\\\'\"\$(source x)\"; $pw" "$REPO" author)"
hook 0 "API file write after a gh field with \\' inside \$'...'" "$(bash_in "gh pr comment 3 --body \$'it\\'s \$(source x)'; $pw" "$REPO" author)"
hook_says "API file write after mapfile -C eval" "$sources" "$(bash_in "mapfile -C eval -c 1 a < x.sh; $pw" "$REPO" author)"
hook_says "API file write after readarray with a quoted -C callback" "$sources" "$(bash_in "readarray -t -C 'eval' -c 1 a < x.sh; $pw" "$REPO" author)"
hook_says "API file write after a single-quoted DEBUG trap with mapfile -C" "$sources" "$(bash_in "trap 'mapfile -C eval -c 1 a < x.sh' DEBUG; $pw" "$REPO" author)"
hook 0 "API file write after mapfile without -C" "$(bash_in "mapfile -t lines < x.txt; $pw" "$REPO" author)"
# PR 224 review, round 3: -C after a value-taking option in a cluster is
# that option's value (-dC sets the delimiter to C).
hook 0 "mapfile with C as its delimiter" "$(bash_in "mapfile -dC a < x" "$REPO" author)"
hook 0 "API file write after mapfile with C as its delimiter" "$(bash_in "mapfile -dC a < x; $pw" "$REPO" author)"
hook 0 "API file write after readarray -tdC" "$(bash_in "readarray -tdC a < x; $pw" "$REPO" author)"
hook_says "API file write after mapfile -tC eval" "$sources" "$(bash_in "mapfile -tC eval -c 1 a < x.sh; $pw" "$REPO" author)"
# PR 211 review, round 2: a gh word before the gh that runs, as an argument
# to exec -a or env -u, doesn't hide gh's subcommand.
hook_says "auto-merge after exec -a gh" "Auto-merge skips the merge gate" "$(bash_in "exec -a gh gh pr merge 3 --auto" "$REPO" author)"
hook_says "secret set after env -u gh" "Repo settings, rules and secrets" "$(bash_in "env -u gh gh secret set FOO -b x" "$REPO" author)"
hook_says "secret set after exec -a x/gh" "Repo settings, rules and secrets" "$(bash_in "exec -a x/gh gh secret set FOO -b x" "$REPO" author)"
hook_says "reviewer approval after exec -a x/gh" "no approvals or requested changes" "$(bash_in "exec -a x/gh gh pr review 3 --approve" "$REPO" cold-reviewer)"
hook 0 "gh pr comment whose body is gh" "$(bash_in "gh pr comment 3 --body gh" "$REPO" author)"
hook 0 "gh pr view in the cli/gh repo" "$(bash_in "gh pr view 3 --repo cli/gh" "$REPO" author)"
hook 0 "API file write after an assignment from \$( )" "$(bash_in "X=\$(git rev-parse HEAD); $pw" "$REPO" author)"
hook 0 "API file write after echo of a variable" "$(bash_in "echo \"\$X\"; $pw" "$REPO" author)"
hook 0 "API file write after a gh comment whose quoted heredoc names \${ gh() ...; }" "$(bash_in "gh pr comment 3 --body-file - <<'EOF'
\${ gh() { :; }; }
EOF
$pw" "$REPO" author)"
hook 0 "two plain API file writes to the same path" "$(bash_in "$pw && $pw" "$REPO" author)"
hook 0 "API file write with an environment assignment before gh" "$(bash_in "GH_DEBUG=1 $pw" "$REPO" author)"
hook 0 "API file write after a read of the same path" "$(bash_in "gh api repos/o/r/contents/a.txt --jq .sha > sha.txt && $pw" "$REPO" author)"
hook 0 "API file write in an if" "$(bash_in "if true; then $pw; fi" "$REPO" author)"
hook 0 "API file write in the documented form" "$(bash_in 'gh api -X PUT repos/o/r/contents/t/a.png -F content=@a.b64 -f message="[skip ci] Add t/a.png" -f branch=loop/goal/task-1' "$REPO" author)"
hook 0 "API file write with a \$ in a single-quoted message" "$(bash_in "gh api -X PUT repos/{owner}/{repo}/contents/a.txt -F content=@a.b64 -f message='Costs \$5' -f branch=loop/goal/task-1" "$REPO" author)"
hook 0 "API file read with a variable in the endpoint" "$(bash_in 'gh api repos/o/r/contents/$F --jq .sha' "$REPO" author)"
hook 2 "API ref delete with {owner}/{repo}" "$(bash_in 'gh api -X DELETE repos/{owner}/{repo}/git/refs/heads/main' "$REPO" author)"
hook 2 "API protection delete with {owner}/{repo}" "$(bash_in 'gh api -X DELETE repos/{owner}/{repo}/branches/main/protection' "$REPO" author)"
hook 2 "reviewer approves with {owner}/{repo}" "$(bash_in 'gh api -X POST repos/{owner}/{repo}/pulls/3/reviews -f event=APPROVE' "$REPO" cold-reviewer)"
hook 2 "a { } group still splits commands" "$(bash_in '{ git push --force origin main; }' "$REPO" author)"
hook 0 "reviewer posts a comment review from a heredoc on stdin" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews --input - <<'JSON'
{\"event\": \"COMMENT\", \"body\": \"x\"}
JSON" "$REPO" cold-reviewer)"
printf '%s' '{"event": "APPROVE", "body": "x"}' > "$REPO/approve.json"
hook 2 "reviewer approves from a < redirect" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews --input - < approve.json' "$REPO" cold-reviewer)"
hook 2 "reviewer approves from a pipe" "$(bash_in 'cat approve.json | gh api -X POST repos/o/r/pulls/3/reviews --input -' "$REPO" cold-reviewer)"
rm -f "$REPO/approve.json"
hook 0 "reviewer writes a review that quotes a deny pattern" "$(bash_in "cat > /tmp/review.json <<'JSON'
{\"event\": \"COMMENT\", \"body\": \"This skips npm run deploy checks.\"}
JSON" "$REPO" cold-reviewer)"
hook 2 "an unquoted heredoc body meets the deny patterns" "$(bash_in "cat > /tmp/review.json <<JSON
{\"body\": \"skips \\\`npm run deploy\\\` checks\"}
JSON" "$REPO" cold-reviewer)"
hook 0 "a backslash-quoted heredoc delimiter" "$(bash_in "cat > /tmp/note.md <<\\END
npm run deploy is in the notes
END" "$REPO" author)"
hook 0 "a heredoc delimiter with a dash" "$(bash_in "cat > /tmp/note.md <<'END-NOTE'
npm run deploy is in the notes
END-NOTE" "$REPO" author)"
hook 2 "a command after a heredoc still meets the deny patterns" "$(bash_in "cat > /tmp/note.md <<'END-NOTE'
notes
END-NOTE
npm run deploy" "$REPO" author)"
hook 2 "a heredoc piped to bash still meets the deny patterns" "$(bash_in "cat <<'SH' | bash
npm run deploy
SH" "$REPO" author)"
hook 2 "a heredoc written to a script that the command then runs" "$(bash_in "cat > /tmp/d.sh <<'EOF2'
npm run deploy
EOF2
bash /tmp/d.sh" "$REPO" author)"
hook 2 "a heredoc written to a process substitution" "$(bash_in "cat > >(bash) <<'EOF'
npm run deploy
EOF" "$REPO" author)"
hook 2 "a partly quoted heredoc delimiter" "$(bash_in "cat > /tmp/n.md <<'JS'ON
notes
JSON
npm run deploy" "$REPO" author)"
hook 2 "a here-string doesn't hide the rest" "$(bash_in "cat > /tmp/x <<< word; npm run deploy" "$REPO" author)"
hook 0 "reviewer writes and posts a comment review in one command" "$(bash_in "cat > /tmp/rv-new-$$.json <<'JSON'
{\"event\": \"COMMENT\"}
JSON
gh api -X POST repos/o/r/pulls/3/reviews --input /tmp/rv-new-$$.json" "$REPO" cold-reviewer)"
hook 2 "reviewer writes and posts an approval in one command" "$(bash_in "cat > /tmp/rv-new-$$.json <<'JSON'
{\"event\": \"APPROVE\"}
JSON
gh api -X POST repos/o/r/pulls/3/reviews --input /tmp/rv-new-$$.json" "$REPO" cold-reviewer)"
hook 2 "GraphQL ref delete at an Enterprise URL" "$(bash_in 'gh api https://ghe.example.com/api/graphql -f query="mutation { deleteRef(input: {refId: \"x\"}) { clientMutationId } }"' "$REPO" author)"
hook 2 "a heredoc fed to bash still meets the deny patterns" "$(bash_in "bash <<'SH'
npm run deploy
SH" "$REPO" author)"
hook 2 "reviewer approves from a heredoc" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews --input - <<'JSON'
{\"event\": \"APPROVE\", \"body\": \"x\"}
JSON" "$REPO" cold-reviewer)"
good_state
FAKE_GH_LOG=$FAKE/log; export FAKE_GH_LOG; : > "$FAKE_GH_LOG"
bash_in 'gh pr merge 7 -R other/repo --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" >/dev/null 2>&1
if grep -q -- '--repo other/repo' "$FAKE_GH_LOG"; then ok; else bad "merge with -R: the gate checks that repo" "$(cat "$FAKE_GH_LOG")"; fi
: > "$FAKE_GH_LOG"
bash_in 'gh pr merge --match-head-commit deadbeef 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" >/dev/null 2>&1
if grep -q 'pr view 7' "$FAKE_GH_LOG" && ! grep -q deadbeef "$FAKE_GH_LOG"; then ok; else bad "merge with --match-head-commit first: the gate checks the PR, not the sha" "$(cat "$FAKE_GH_LOG")"; fi
unset FAKE_GH_LOG

# --- hook wiring: every tool the script checks is in the matcher ------------------------------------

matcher=$(jq -r '.hooks.PreToolUse[0].matcher' "$HARNESS/../hooks/hooks.json")
for t in Bash Read Write Edit MultiEdit NotebookEdit NotebookRead Grep Glob LS apply_patch mcp__github__merge_pull_request; do
  if printf '%s' "$t" | grep -Eqx "$matcher"; then ok; else bad "hooks.json matcher misses $t"; fi
done

# The hook command turns a crash (any exit but 0 or 2) into a refusal.
hookcmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$HARNESS/../hooks/hooks.json")
for rc in 0 2 1 139; do
  FAKEROOT=$WORK/fakeroot-$rc
  mkdir -p "$FAKEROOT/harness"
  printf '#!/bin/sh\nexit %s\n' "$rc" > "$FAKEROOT/harness/hard-stops.sh"
  chmod +x "$FAKEROOT/harness/hard-stops.sh"
  want=2; [ "$rc" = 0 ] && want=0
  got=$(echo '{}' | CLAUDE_PLUGIN_ROOT=$FAKEROOT sh -c "$hookcmd" >/dev/null 2>&1; echo $?)
  if [ "$got" = "$want" ]; then ok; else bad "hook command maps exit $rc to $want (got $got)" ""; fi
done
# A crash's refusal names the version too, from the plugin.json beside the harness.
cp "$HARNESS/../plugin.json" "$WORK/fakeroot-1/plugin.json"
crash_out=$(echo '{}' | CLAUDE_PLUGIN_ROOT=$WORK/fakeroot-1 sh -c "$hookcmd" 2>&1 >/dev/null)
hook_version=$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$HARNESS/../plugin.json" | head -n 1)
case "$crash_out" in
  "agent-loop harness $hook_version blocked this step."*) ok ;;
  *) bad "a crash's refusal names the harness version" "$crash_out" ;;
esac

# --- branch-rules.sh, with gh faked ---------------------------------------------------------------

BR=$WORK/br
mkdir -p "$BR/bin"
cat > "$BR/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  "api repos/o/r/rules/branches/main") cat "$BR_DIR/rules.json" ;;
  "api repos/o/r/branches/main/protection") [ -f "$BR_DIR/prot.json" ] && cat "$BR_DIR/prot.json" || { echo '{"message":"Branch not protected"}'; exit 1; } ;;
  "api repos/o/r/rulesets/"*) printf '%s\n' "$(cat "$BR_DIR/bypass" 2>/dev/null || echo never)" ;;
  # The workflows folder: gh applies --jq, so the fake prints the paths it would.
  "api repos/o/r/contents/.github/workflows?ref=main --jq "*) [ -d "$BR_DIR/wf" ] || exit 1; (cd "$BR_DIR/wf" && ls) | grep -E '\.ya?ml$' | sed 's#^#.github/workflows/#' ;;
  "api -H Accept: application/vnd.github.raw+json repos/o/r/contents/.github/workflows/"*"?ref=main")
    f=${4#repos/o/r/contents/.github/workflows/}; f=${f%\?ref=main}; cat "$BR_DIR/wf/$f" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$BR/bin/gh"
br() { BR_DIR=$BR PATH="$BR/bin:$PATH" "$HARNESS/branch-rules.sh" --repo o/r --branch main "$@" 2>&1; }

echo '[]' > "$BR/rules.json"
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && [ "$(printf '%s\n' "$out" | grep -c '^missing:')" = 6 ]; then ok; else bad "branch-rules: no rules, six gaps (exit $code)" "$out"; fi

"$HARNESS/branch-rules.sh" --print-ruleset --check ci --check loop-review | jq '[.rules[] | {type} + (.parameters // {})] | map(select(.type == "required_status_checks"))[0].required_status_checks' > "$BR/x.json"
if [ "$(jq -c . "$BR/x.json")" = '[{"context":"ci"},{"context":"loop-review"}]' ]; then ok; else bad "branch-rules: --print-ruleset fills in the checks" "$(cat "$BR/x.json")"; fi

"$HARNESS/branch-rules.sh" --print-ruleset --check ci | jq '[.rules[] | {type: .type, parameters: .parameters, ruleset_id: 5}]' > "$BR/rules.json"
out=$(br --check ci); code=$?
if [ "$code" = 0 ]; then ok; else bad "branch-rules: the template's own ruleset passes (exit $code)" "$out"; fi
echo always > "$BR/bypass"
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'can bypass: always'; then ok; else bad "branch-rules: a ruleset this account can bypass is a gap (exit $code)" "$out"; fi
rm -f "$BR/bypass"
out=$(br --check ci --check loop-review); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^missing: required check: loop-review'; then ok; else bad "branch-rules: a check that isn't required is a gap (exit $code)" "$out"; fi

# Issue 73 and docs/decisions/0007: the loop merges branches behind main by
# default; --require-up-to-date yes (or GOAL.md) turns the rule on.
strict_of() { jq -c '[.[] | select(.type == "required_status_checks") | .parameters.strict_required_status_checks_policy]' "$1"; }
strict=$(strict_of "$BR/rules.json")
if [ "$strict" = '[false]' ]; then ok; else bad "branch-rules: --print-ruleset leaves the up-to-date rule off by default" "$strict"; fi
out=$(br --check ci); code=$?
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q "^ok: status checks must pass (the branch needn't be up to date"; then ok; else bad "branch-rules: no up-to-date rule is fine by default (exit $code)" "$out"; fi
cp "$BR/rules.json" "$BR/loose.json"
"$HARNESS/branch-rules.sh" --print-ruleset --check ci --require-up-to-date yes | jq '[.rules[] | {type: .type, parameters: .parameters, ruleset_id: 5}]' > "$BR/strict.json"
strict=$(strict_of "$BR/strict.json")
if [ "$strict" = '[true]' ]; then ok; else bad "branch-rules: --print-ruleset --require-up-to-date yes turns the up-to-date rule on" "$strict"; fi
out=$(br --check ci --require-up-to-date yes); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "^missing: status checks must pass on a branch up to date"; then ok; else bad "branch-rules: no up-to-date rule is a gap with require-up-to-date: yes (exit $code)" "$out"; fi
cp "$BR/strict.json" "$BR/rules.json"
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "^missing: main's rules require an up-to-date branch, but the loop merges branches behind main"; then ok; else bad "branch-rules: a rule that demands an up-to-date branch is a gap by default (exit $code)" "$out"; fi
out=$(br --check ci --require-up-to-date yes); code=$?
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q "^ok: status checks must pass on a branch up to date"; then ok; else bad "branch-rules: the up-to-date rule is fine with require-up-to-date: yes (exit $code)" "$out"; fi
printf -- '- require-up-to-date: yes [given]\n' >> "$RUN/GOAL.md"
out=$(AGENT_LOOP_RUN_DIR=$RUN br --check ci); code=$?
if [ "$code" = 0 ]; then ok; else bad "branch-rules: reads require-up-to-date: yes from GOAL.md (exit $code)" "$out"; fi
out=$(AGENT_LOOP_RUN_DIR=$RUN br --check ci --require-up-to-date no); code=$?
if [ "$code" = 1 ]; then ok; else bad "branch-rules: --require-up-to-date no wins over GOAL.md (exit $code)" "$out"; fi
strict=$(AGENT_LOOP_RUN_DIR=$RUN "$HARNESS/branch-rules.sh" --print-ruleset --check ci | jq -c '[.rules[] | select(.type == "required_status_checks") | .parameters.strict_required_status_checks_policy]')
if [ "$strict" = '[true]' ]; then ok; else bad "branch-rules: --print-ruleset follows GOAL.md's require-up-to-date: yes" "$strict"; fi
sed -i.bak '/require-up-to-date/d' "$RUN/GOAL.md"
out=$(br --check ci --require-up-to-date maybe); code=$?
if [ "$code" = 1 ]; then ok; else bad "branch-rules: a value that isn't yes counts as no (exit $code)" "$out"; fi

# Issue 129: a required job in a path-filtered pull request workflow never
# reports on a PR outside its paths. branch-rules warns, without a gap.
cp "$BR/loose.json" "$BR/rules.json"
mkdir -p "$BR/wf"
cat > "$BR/wf/ci.yml" <<'Y'
name: ci
"on":
  push:
    branches: [main]
  pull_request:
    paths:
      - 'src/**'
jobs:
  ci:
    runs-on: ubuntu-latest
Y
cat > "$BR/wf/lint.yaml" <<'Y'
on:
  push:
    paths-ignore: [docs/**]
  pull_request:
jobs:
  lint:
    name: "lint"
    runs-on: ubuntu-latest
Y
cat > "$BR/wf/docs.yml" <<'Y'
on:
  pull_request_target:
    paths-ignore: ['**.md']
jobs:
  docs:
    runs-on: ubuntu-latest
Y
out=$(br --check ci); code=$?
if [ "$code" = 0 ] && printf '%s\n' "$out" | grep -q '^warning: .github/workflows/ci.yml runs on pull requests only for some paths.* (it seems to define ci; ci already required on main)' \
  && printf '%s\n' "$out" | grep -q '^warning: .github/workflows/docs.yml runs on pull requests only for some paths.*forever\. Require' \
  && ! printf '%s\n' "$out" | grep -q 'lint.yaml'; then ok; else bad "branch-rules: warns about path-filtered pull request workflows, not push-only filters, without a gap (exit $code)" "$out"; fi
# PR 162 review: a job the branch already requires is the one that holds
# PRs, so the warning names it even when no --check asks for it.
out=$(br --check docs); code=$?
if printf '%s\n' "$out" | grep -q '^warning: .github/workflows/ci.yml .* (it seems to define ci; ci already required on main)' \
  && printf '%s\n' "$out" | grep -q '^warning: .github/workflows/docs.yml .* (it seems to define docs)\. Require'; then ok; else bad "branch-rules: the warning names required checks and --check values the file defines (exit $code)" "$out"; fi
rm -rf "$BR/wf"
out=$(br --check ci); code=$?
if [ "$code" = 0 ] && ! printf '%s' "$out" | grep -q '^warning:'; then ok; else bad "branch-rules: no workflows folder, no warning (exit $code)" "$out"; fi
cp "$BR/loose.json" "$BR/rules.json"

echo '[]' > "$BR/rules.json"
cat > "$BR/prot.json" <<'JSON'
{"url":"x","required_pull_request_reviews":{},"required_conversation_resolution":{"enabled":true},"allow_force_pushes":{"enabled":false},"allow_deletions":{"enabled":false},"required_status_checks":{"strict":false,"contexts":["ci"],"checks":[{"context":"ci"}]},"enforce_admins":{"enabled":false}}
JSON
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && [ "$(printf '%s\n' "$out" | grep '^missing:')" = "missing: branch protection binds admins" ]; then ok; else bad "branch-rules: classic protection read, admins not bound (exit $code)" "$out"; fi
jq '.required_status_checks.strict = true' "$BR/prot.json" > "$BR/x" && mv "$BR/x" "$BR/prot.json"
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "^missing: main's rules require an up-to-date branch"; then ok; else bad "branch-rules: classic protection's up-to-date rule is a gap by default (exit $code)" "$out"; fi
out=$(br --check ci --require-up-to-date yes); code=$?
if [ "$code" = 1 ] && [ "$(printf '%s\n' "$out" | grep '^missing:')" = "missing: branch protection binds admins" ]; then ok; else bad "branch-rules: classic protection's up-to-date rule is fine with require-up-to-date: yes (exit $code)" "$out"; fi
cat > "$BR/prot.json" <<'JSON'
{"url":"x","required_pull_request_reviews":{"bypass_pull_request_allowances":{"users":[{"login":"bot"}],"teams":[],"apps":[]}},"required_conversation_resolution":{"enabled":true},"allow_force_pushes":{"enabled":false},"allow_deletions":{"enabled":false},"required_status_checks":{"strict":true,"contexts":["ci"]},"enforce_admins":{"enabled":true}}
JSON
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^missing: no one can skip the pull request'; then ok; else bad "branch-rules: classic PR bypass allowances are a gap (exit $code)" "$out"; fi
out=$(br --check 2>&1); code=$?
if [ "$code" = 3 ]; then ok; else bad "branch-rules: a flag with no value exits 3 (exit $code)" "$out"; fi
out=$("$HARNESS/branch-rules.sh" --print-ruleset 2>&1); code=$?
if [ "$code" = 3 ]; then ok; else bad "branch-rules: --print-ruleset with no checks exits 3 (exit $code)" "$out"; fi
rm -f "$BR/prot.json"
out=$(BR_DIR=$BR PATH="$BR/bin:$PATH" "$HARNESS/branch-rules.sh" --repo x/y --branch main 2>&1); code=$?
if [ "$code" = 3 ]; then ok; else bad "branch-rules: rules it can't read exit 3 (exit $code)" "$out"; fi

# --- config-preflight.sh, with gh faked -------------------------------------------------------------

CP=$WORK/cp
mkdir -p "$CP/bin" "$CP/repo/.github/workflows"
git init -q -b main "$CP/repo"
cat > "$CP/bin/gh" <<'GH'
#!/usr/bin/env bash
# Answers name lists from files in $CP_DIR: secrets, variables, org-secrets,
# org-variables, env-<name>-secrets, env-<name>-variables, one name a line.
# A missing file answers 404. deny-<file> answers 403 for that file.
[ -z "${CP_LOG:-}" ] || printf '%s\n' "$*" >> "$CP_LOG"
case "$*" in
  *"/actions/organization-secrets"*) f=org-secrets ;;
  *"/actions/organization-variables"*) f=org-variables ;;
  *"/actions/secrets"*) f=secrets ;;
  *"/actions/variables"*) f=variables ;;
  *"/environments/"*) all="$*"; e=${all#*/environments/}; kind=${e#*/}; kind=${kind%%\?*}; e=${e%%/*}; f="env-$e-$kind" ;;
  *) echo "fake gh: unhandled: $*" >&2; exit 1 ;;
esac
case "$*" in *--paginate*) ;; *) echo "fake gh: no --paginate: $*" >&2; exit 1 ;; esac
if [ -f "$CP_DIR/deny-$f" ]; then echo 'gh: Resource not accessible by integration (HTTP 403)' >&2; exit 1; fi
[ -f "$CP_DIR/$f" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
cat "$CP_DIR/$f"
GH
chmod +x "$CP/bin/gh"
cpf() { (cd "$CP/repo" && CP_DIR=$CP PATH="$CP/bin:$PATH" "$HARNESS/config-preflight.sh" --repo o/r --branch main "$@" 2>&1); }
cp_reset() { rm -f "$CP"/secrets "$CP"/variables "$CP"/org-* "$CP"/env-* "$CP"/deny-* "$CP/repo/.github/workflows"/*; : > "$CP/secrets"; : > "$CP/variables"; }
cp_wf() { cat > "$CP/repo/.github/workflows/$1"; }

# A release job finds every gap at once: a variable, a secret and an
# environment's secret, each under where it must be set.
cp_reset
cp_wf release.yml <<'Y'
name: Release
on:
  push:
    branches: [main]
jobs:
  build:
    runs-on: ubuntu-latest
    env:
      URL: ${{ vars.BASE_URL }}
    steps:
      - run: echo ${{ secrets.GITHUB_TOKEN }} ${{ secrets.github_token }} # ${{ secrets.IN_A_COMMENT }}
  upload:
    runs-on: ubuntu-latest
    environment:
      name: app-store
      url: https://example.com
    steps:
      - env:
          ISSUER: ${{ secrets.ASC_ISSUER_ID }}
          KEY: ${{ secrets['ASC_KEY'] }}
          URL: ${{ vars.BASE_URL }}
        run: ./upload
Y
cp_wf ci.yml <<'Y'
on: [pull_request]
jobs:
  t:
    steps:
      - run: echo ${{ secrets.PR_ONLY }}
Y
echo ASC_KEY > "$CP/env-app-store-secrets"
: > "$CP/env-app-store-variables"
out=$(cpf); code=$?
want='skipped: .github/workflows/ci.yml (doesn'"'"'t run on main outside a pull request)
checked: .github/workflows/release.yml (push to main)
missing repository variables:
  BASE_URL (release.yml: build, release.yml: upload)
missing secrets of environment "app-store" (or the repository'"'"'s):
  ASC_ISSUER_ID (release.yml: upload)
2 missing: set each where its heading says, then run this again (names only; values weren'"'"'t read)'
if [ "$code" = 1 ] && [ "$out" = "$want" ]; then ok; else bad "config-preflight: every gap at once, grouped by where it goes (exit $code)" "$out"; fi

# Names set in the repository, the organization or the environment count;
# names are compared without case.
echo base_url > "$CP/org-variables"
echo ASC_ISSUER_ID > "$CP/secrets"
out=$(cpf); code=$?
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q '^nothing missing'; then ok; else bad "config-preflight: names set anywhere the job reads count (exit $code)" "$out"; fi

# A token that can't list secret names exits 2 and names the permission.
touch "$CP/deny-secrets"
out=$(cpf); code=$?
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q "can't read the names of o/r's secrets" && printf '%s' "$out" | grep -q '"Secrets: Read"'; then ok
else bad "config-preflight: a refused read exits 2 with the permission it needs (exit $code)" "$out"; fi
rm -f "$CP/deny-secrets"
touch "$CP/deny-env-app-store-secrets"
out=$(cpf); code=$?
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q 'environment "app-store"'; then ok; else bad "config-preflight: a refused environment read exits 2 (exit $code)" "$out"; fi
rm -f "$CP/deny-env-app-store-secrets"
# An organization read that fails for another reason than 404 is a note only.
touch "$CP/deny-org-variables"
out=$(cpf); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q "couldn't read the organization variables" && printf '%s' "$out" | grep -q '^  BASE_URL'; then ok
else bad "config-preflight: a refused organization read is a note, not a stop (exit $code)" "$out"; fi
rm -f "$CP/deny-org-variables"

# An environment that doesn't exist yet: its names are missing, with a note.
rm -f "$CP"/env-app-store-*
out=$(cpf); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^  ASC_KEY (release.yml: upload)' && printf '%s' "$out" | grep -q "environment \"app-store\" doesn't exist yet"; then ok
else bad "config-preflight: a missing environment's names are all missing (exit $code)" "$out"; fi

# Only the reads the workflows need are made: no variables named, no
# variables read.
cp_reset
cp_wf deploy.yml <<'Y'
on:
  schedule:
    - cron: '0 3 * * *'
jobs:
  d:
    steps:
      - run: echo ${{ secrets.DEPLOY_KEY }}
Y
: > "$WORK/cp.log"
out=$(CP_LOG=$WORK/cp.log cpf); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^missing repository secrets:' && ! grep -q variables "$WORK/cp.log"; then ok
else bad "config-preflight: reads only the lists it needs (exit $code)" "$out
$(cat "$WORK/cp.log")"; fi

# Which workflows run on main.
cp_reset
on_case() {
  local want=$1 desc=$2 on=$3
  rm -f "$CP/repo/.github/workflows"/*
  printf '%s\njobs:\n  j:\n    steps:\n      - run: echo ${{ secrets.S }}\n' "$on" > "$CP/repo/.github/workflows/w.yml"
  out=$(cpf); code=$?
  case "$want" in
    checked) [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^checked: ' && { ok; return; } ;;
    skipped) [ "$code" = 0 ] && printf '%s' "$out" | grep -q '^skipped: ' && { ok; return; } ;;
  esac
  bad "config-preflight: $desc is $want (exit $code)" "$out"
}
on_case checked "on: push" 'on: push'
on_case checked "a flow list with push" 'on: [push, pull_request]'
on_case checked "push to a list holding main" 'on:
  push:
    branches:
      - dev
      - main'
on_case checked "push to a glob" "on:
  push:
    branches: ['**']"
on_case skipped "push to dev only" 'on:
  push:
    branches: [dev]'
on_case skipped "push with main negated" "on:
  push:
    branches: ['*', '!main']"
on_case skipped "push ignoring main" 'on:
  push:
    branches-ignore: [main]'
on_case checked "a tag push" "on:
  push:
    tags: ['v*']"
on_case checked "workflow_run" 'on:
  workflow_run:
    workflows: [CI]
    types: [completed]'
on_case checked "a release" 'on:
  release:
    types: [published]'
on_case checked "a quoted on key" '"on": schedule'
on_case skipped "a plain manual run" 'on: workflow_dispatch'
on_case checked "a manual deploy" 'name: Deploy
on: workflow_dispatch'
on_case skipped "pull_request_target" 'on: pull_request_target'

# --workflow checks just that file; a missing one exits 2.
cp_reset
cp_wf a.yml <<'Y'
on: push
jobs:
  a:
    steps:
      - run: echo ${{ vars.A_ONLY }}
Y
cp_wf b.yml <<'Y'
on: push
jobs:
  b:
    steps:
      - run: echo ${{ vars.B_ONLY }}
Y
out=$(cpf --workflow .github/workflows/b.yml); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q B_ONLY && ! printf '%s' "$out" | grep -q 'A_ONLY\|a.yml'; then ok; else bad "config-preflight: --workflow checks only that file (exit $code)" "$out"; fi
out=$(cpf --workflow .github/workflows/nope.yml); code=$?
if [ "$code" = 2 ]; then ok; else bad "config-preflight: a missing --workflow file exits 2 (exit $code)" "$out"; fi
out=$(cpf --workflow); code=$?
if [ "$code" = 2 ]; then ok; else bad "config-preflight: a flag with no value exits 2 (exit $code)" "$out"; fi
out=$(cpf --dir "$CP/repo" --workflow "$CP/repo/.github/workflows/a.yml"); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q A_ONLY; then ok; else bad "config-preflight: --dir and an absolute --workflow (exit $code)" "$out"; fi

# A called workflow in the repo: its variables always count, its secrets
# only with secrets: inherit, and its jobs' environments are its own.
# What can't be checked by name becomes a question.
cp_reset
cp_wf main.yml <<'Y'
on:
  push:
    branches: [main]
env:
  TOP: ${{ vars.TOP_LEVEL }}
jobs:
  inherit:
    uses: ./.github/workflows/sign.yml
    secrets: inherit
  passed:
    uses: ./.github/workflows/sign.yml
    secrets:
      CERT: ${{ secrets.PASSED_CERT }}
  remote:
    uses: other/repo/.github/workflows/x.yml@v1
    secrets: inherit
  dyn:
    environment: ${{ inputs.target }}
    steps:
      - run: echo ${{ secrets[matrix.key] }} ${{ secrets.DYN_ONLY }}
Y
cp_wf sign.yml <<'Y'
on:
  workflow_call:
    secrets:
      CERT:
        required: false
jobs:
  s:
    environment: signing
    steps:
      - run: echo ${{ secrets.SIGN_CERT }} ${{ vars.TEAM_ID }}
Y
out=$(cpf); code=$?
grep_cp() { printf '%s\n' "$out" | grep -Fq -- "$1"; }
if [ "$code" = 1 ] \
  && grep_cp 'skipped: .github/workflows/sign.yml (only other workflows call it' \
  && grep_cp '  TOP_LEVEL (main.yml)' \
  && grep_cp '  PASSED_CERT (main.yml: passed)' \
  && grep_cp 'missing secrets of environment "signing" (only there: ' \
  && grep_cp '  SIGN_CERT (main.yml: inherit > sign.yml: s, main.yml: passed > sign.yml: s)' \
  && ! grep_cp '  CERT (' \
  && grep_cp '  TEAM_ID (main.yml: inherit > sign.yml: s, main.yml: passed > sign.yml: s)' \
  && grep_cp 'main.yml: remote passes every secret to other/repo/.github/workflows/x.yml@v1' \
  && grep_cp 'main.yml: dyn picks its environment at run time' \
  && grep_cp 'main.yml: dyn reads secrets by a name worked out at run time' \
  && grep_cp 'are these secrets set in every environment ${{ inputs.target }} can pick, or in the repository: DYN_ONLY?' \
  && ! grep_cp '  DYN_ONLY ('; then ok
else bad "config-preflight: called workflows, run-time environments and computed names (exit $code)" "$out"; fi

# Only ${{ }} expressions (and if:) read secrets and variables: a file named
# secrets.json or vars.yaml in a script is no reference.
cp_reset
echo GCP_KEY > "$CP/secrets"
cp_wf deploy.yml <<'Y'
on:
  push:
    branches: [main]
jobs:
  d:
    steps:
      - run: echo "$GCP_KEY" > secrets.json
        env:
          GCP_KEY: ${{ secrets.GCP_KEY }}
      - run: gcloud run deploy --env-vars-file=vars.yaml
      - run: source ./ci/vars.sh
      - run: |
          cp secrets.env out/ && cat vars.txt
Y
out=$(cpf); code=$?
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q '^nothing missing'; then ok; else bad "config-preflight: file names in a script aren't references (exit $code)" "$out"; fi

# A # inside a block scalar or a quoted scalar is text, not a comment; an
# if: reads variables without ${{ }}, on one line or in a block.
cp_reset
cp_wf deploy.yml <<'Y'
on:
  push:
    branches: [main]
jobs:
  d:
    if: vars.DEPLOY_ON == 'true'
    steps:
      - run: |
          curl -H "X: 1" https://example.com #${{ secrets.NOT_A_COMMENT }}
          echo "tag #1 ${{ secrets.AFTER_HASH }}"

          echo ${{ secrets.AFTER_BLANK }} # environment: nope
      - run: "echo tag #2 ${{ secrets.QUOTED_HASH }}" # ${{ secrets.REAL_COMMENT }}
      - if: >-
          vars.FOLDED_IF != ''
        run: echo ${{ secrets.PLAIN }} # ${{ secrets.PLAIN_COMMENT }}
Y
out=$(cpf); code=$?
if [ "$code" = 1 ] \
  && grep_cp '  NOT_A_COMMENT (deploy.yml: d)' && grep_cp '  AFTER_HASH (deploy.yml: d)' \
  && grep_cp '  AFTER_BLANK (deploy.yml: d)' && grep_cp '  QUOTED_HASH (deploy.yml: d)' \
  && grep_cp '  PLAIN (deploy.yml: d)' && grep_cp '  DEPLOY_ON (deploy.yml: d)' \
  && grep_cp '  FOLDED_IF (deploy.yml: d)' \
  && ! grep_cp 'REAL_COMMENT' && ! grep_cp 'PLAIN_COMMENT' && ! grep_cp 'nope'; then ok
else bad "config-preflight: # in block and quoted scalars, and if: expressions (exit $code)" "$out"; fi

# An expression may run over several lines, in a folded block or a plain
# value, and so may an if: written without ${{ }}. The next key ends it.
cp_reset
cp_wf deploy.yml <<'Y'
on:
  push:
    branches: [main]
jobs:
  d:
    if: github.ref == 'refs/heads/main'
      && vars.MULTI_IF != ''
    steps:
      - run: ./deploy
        env:
          API_KEY: >-
            ${{ github.ref == 'refs/heads/main'
                && secrets.PROD_API_KEY
                || secrets.STAGING_API_KEY }}
          URL: ${{ github.ref == 'refs/heads/main'
            && vars.PROD_URL || vars.STAGING_URL }}
          NEXT: secrets.json vars.yaml
      - if: always()
        run: cat secrets.env
Y
out=$(cpf); code=$?
if [ "$code" = 1 ] \
  && grep_cp '  PROD_API_KEY (deploy.yml: d)' && grep_cp '  STAGING_API_KEY (deploy.yml: d)' \
  && grep_cp '  PROD_URL (deploy.yml: d)' && grep_cp '  STAGING_URL (deploy.yml: d)' \
  && grep_cp '  MULTI_IF (deploy.yml: d)' && grep_cp '5 missing' \
  && ! grep_cp 'JSON' && ! grep_cp 'YAML' && ! grep_cp 'ENV ('; then ok
else bad "config-preflight: expressions over several lines (exit $code)" "$out"; fi

# A job's own if: is read before the job takes its environment, so a variable
# set only in that environment doesn't reach it: it must be the repository's.
# A step's if: still reads the environment's.
cp_reset
printf 'DEPLOY_ON\nBLOCK_ON\nSTEP_ON\n' > "$CP/env-prod-variables"; : > "$CP/env-prod-secrets"
cp_wf deploy.yml <<'Y'
on:
  push:
    branches: [main]
jobs:
  d:
    if: github.ref == 'refs/heads/main'
      && vars.DEPLOY_ON == 'true'
    environment: prod
    steps:
      - if: vars.STEP_ON != ''
        run: ./deploy
  e:
    environment: prod
    if: >-
      vars.BLOCK_ON == 'true'
    steps:
      - run: ./deploy
Y
out=$(cpf); code=$?
if [ "$code" = 1 ] && grep_cp 'missing repository variables:' \
  && grep_cp '  DEPLOY_ON (deploy.yml: d)' && grep_cp '  BLOCK_ON (deploy.yml: e)' \
  && ! grep_cp 'STEP_ON' && grep_cp '2 missing'; then ok
else bad "config-preflight: a job's own if: reads only the repository's variables (exit $code)" "$out"; fi
printf 'DEPLOY_ON\nBLOCK_ON\n' > "$CP/variables"
out=$(cpf); code=$?
if [ "$code" = 0 ]; then ok; else bad "config-preflight: a job's own if: is met by the repository's variables (exit $code)" "$out"; fi

# A called workflow given no secrets: inherit still reads its job's
# environment's own secrets, and only those: the repository's don't count,
# a name the caller passes by name is the caller's, and a job with no
# environment gets nothing to check.
cp_reset
printf 'RELEASE_TOKEN\nASC_PRIVATE_KEY\n' > "$CP/secrets"
: > "$CP/env-app-store-secrets"; : > "$CP/env-app-store-variables"
cp_wf release.yml <<'Y'
on:
  push:
    tags: ['v*']
jobs:
  ship:
    uses: ./.github/workflows/upload.yml
    secrets:
      TOKEN: ${{ secrets.RELEASE_TOKEN }}
  inline:
    uses: ./.github/workflows/upload.yml
    secrets: { TOKEN: "${{ secrets.RELEASE_TOKEN }}", ASC_PRIVATE_KEY: "${{ secrets.ASC_PRIVATE_KEY }}" }
Y
cp_wf upload.yml <<'Y'
on:
  workflow_call:
    secrets:
      TOKEN:
        required: true
jobs:
  up:
    environment: app-store
    steps:
      - run: echo ${{ secrets.TOKEN }} ${{ secrets.ASC_PRIVATE_KEY }}
  noenv:
    steps:
      - run: echo ${{ secrets.NOT_PASSED }}
Y
out=$(cpf); code=$?
if [ "$code" = 1 ] \
  && grep_cp 'missing secrets of environment "app-store" (only there: ' \
  && grep_cp '  ASC_PRIVATE_KEY (release.yml: ship > upload.yml: up)' && grep_cp '1 missing' \
  && ! grep_cp 'inline >' && ! grep_cp 'TOKEN (' && ! grep_cp 'NOT_PASSED'; then ok
else bad "config-preflight: a called job's environment secrets without inherit (exit $code)" "$out"; fi
echo ASC_PRIVATE_KEY > "$CP/env-app-store-secrets"
out=$(cpf); code=$?
if [ "$code" = 0 ] && grep_cp 'nothing missing'; then ok; else bad "config-preflight: the environment's own secret serves a called job (exit $code)" "$out"; fi

# --workflow checks the file it names whatever its trigger: the job that
# failed on main ran, so its trigger isn't in doubt.
cp_reset
cp_wf build.yml <<'Y'
name: Build
on: workflow_dispatch
jobs:
  b:
    steps:
      - run: ./fastlane beta
        env:
          ASC_ISSUER_ID: ${{ secrets.ASC_ISSUER_ID }}
          BASE_URL: ${{ vars.BASE_URL }}
Y
out=$(cpf --workflow .github/workflows/build.yml); code=$?
if [ "$code" = 1 ] && grep_cp 'checked: .github/workflows/build.yml (named with --workflow)' \
  && grep_cp '  ASC_ISSUER_ID (build.yml: b)' && grep_cp '  BASE_URL (build.yml: b)'; then ok
else bad "config-preflight: --workflow checks a file whatever its trigger (exit $code)" "$out"; fi
out=$(cpf); code=$?
if [ "$code" = 0 ] && grep_cp 'skipped: .github/workflows/build.yml'; then ok; else bad "config-preflight: without --workflow a plain manual run is skipped (exit $code)" "$out"; fi

# A job written on one line keeps its references.
cp_reset
printf 'on: push\njobs:\n  t: {runs-on: ubuntu-latest, steps: [{run: echo ${{ secrets.ONE_LINE }}}]}\n' > "$CP/repo/.github/workflows/o.yml"
out=$(cpf); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^  ONE_LINE (o.yml: t)'; then ok; else bad "config-preflight: a one-line job's references (exit $code)" "$out"; fi

# Nothing that runs on main: exit 0 without reading the host.
cp_reset
cp_wf ci.yml <<'Y'
on: pull_request
jobs:
  t:
    steps:
      - run: echo ${{ secrets.X }}
Y
: > "$WORK/cp.log"
out=$(CP_LOG=$WORK/cp.log cpf); code=$?
if [ "$code" = 0 ] && [ ! -s "$WORK/cp.log" ]; then ok; else bad "config-preflight: no main workflow, no reads (exit $code)" "$out"; fi

# The hard stops let the loop run it, and its reads, during a run.
hook 0 "run config-preflight.sh" "$(bash_in "$HARNESS/config-preflight.sh --repo o/r")"
hook 0 "read the names of a repo's secrets" "$(bash_in 'gh api --paginate "repos/o/r/actions/secrets?per_page=30" --jq ".secrets[].name"')"
hook 0 "read the names of an environment's variables" "$(bash_in 'gh api "repos/o/r/environments/prod/variables"')"
hook 2 "set a secret" "$(bash_in 'gh api -X PUT repos/o/r/actions/secrets/X -f encrypted_value=y')"

# --- no jq while a loop is active: fail closed -----------------------------------------------------

NOJQ=$WORK/nojq
mkdir -p "$NOJQ"
for tool in bash git cat head sed grep dirname mktemp; do
  src=$(command -v "$tool") && ln -s "$src" "$NOJQ/$tool"
done
out=$(printf '{"cwd":"%s","tool_name":"Bash","tool_input":{"command":"ls"}}' "$REPO" | PATH="$NOJQ" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "no jq: fail closed (exit $code)" "$out"; fi
out=$(cd "$WORK/plain" && printf '{"cwd":"","workspace_roots":["%s"],"command":"ls"}' "$REPO" | PATH="$NOJQ" "$HARNESS/hard-stops.sh" --cursor 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "no jq: an empty cwd falls back to the workspace root and fails closed (exit $code)" "$out"; fi

# --- which folder the hook looks in ---------------------------------------------------------
# Cursor can send an empty cwd with the folder only in workspace_roots, and
# cursor-agent sends imported Claude Code hooks the same. The hook runs from a
# folder with no loop, so only the input or the environment can point it at
# the run.

# away <expected-exit> <description> <json> [VAR=value...]: hard-stops.sh run from a folder with no loop.
away() {
  local want=$1 desc=$2 json=$3 out code
  shift 3
  out=$(cd "$WORK/plain" && printf '%s' "$json" | env -u CURSOR_PROJECT_DIR -u CLAUDE_PROJECT_DIR "$@" "$HARNESS/hard-stops.sh" --cursor 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}
cur() { jq -cn --arg c "$1" --arg d "$2" --arg r "$3" '{hook_event_name:"beforeShellExecution", command:$c, cwd:$d} + (if $r != "" then {workspace_roots:[$r]} else {} end)'; }
away 2 "Cursor: empty cwd, the repo in workspace_roots" "$(cur 'git push origin main' '' "$REPO")"
away 2 "Cursor: a cwd that doesn't exist, the repo in workspace_roots" "$(cur 'git push origin main' "$WORK/gone" "$REPO")"
away 2 "cursor-agent: imported Claude Code hook, empty cwd, the repo in workspace_roots" \
  "$(jq -cn --arg r "$REPO" '{hook_event_name:"PreToolUse", tool_name:"Shell", tool_input:{command:"git push origin main", cwd:""}, cwd:"", workspace_roots:[$r]}')"
away 2 "empty cwd, no roots, CURSOR_PROJECT_DIR names the repo" "$(cur 'git push origin main' '' '')" "CURSOR_PROJECT_DIR=$REPO"
away 2 "empty cwd, no roots, CLAUDE_PROJECT_DIR names the repo" "$(cur 'git push origin main' '' '')" "CLAUDE_PROJECT_DIR=$REPO"
away 0 "empty cwd, no roots, nothing in the environment: no loop found" "$(cur 'git push origin main' '' '')"
away 0 "a cwd with no loop wins over a workspace root that has one" "$(cur 'git push origin main' "$WORK/plain" "$REPO")"
away 0 "empty cwd, the repo in workspace_roots: a loop branch push is still allowed" "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")"
two() { jq -cn --arg c "$1" --arg a "$2" --arg b "$3" '{hook_event_name:"beforeShellExecution", command:$c, cwd:"", workspace_roots:[$a, $b]}'; }
away 2 "empty cwd, the repo is the second workspace root" "$(two 'git push origin main' "$WORK/plain" "$REPO")"
nojq_two=$(cd "$WORK/plain" && two 'ls' "$WORK/plain" "$REPO" | PATH="$NOJQ" "$HARNESS/hard-stops.sh" --cursor 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "no jq: the repo as the second workspace root still fails closed (exit $code)" "$nojq_two"; fi

# A guess must never lift a refusal the hook's own folder gives: run from
# inside the repo, a root or a project folder with no loop doesn't win.
# inside <expected-exit> <description> <json> [VAR=value...]: hard-stops.sh run from the loop repo.
inside() {
  local want=$1 desc=$2 json=$3 out code
  shift 3
  out=$(cd "$REPO" && printf '%s' "$json" | env -u CURSOR_PROJECT_DIR -u CLAUDE_PROJECT_DIR "$@" "$HARNESS/hard-stops.sh" --cursor 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}
inside 2 "in the repo, empty cwd, a plain folder as the only root" "$(cur 'git push origin main' '' "$WORK/plain")"
inside 2 "in the repo, empty cwd, a plain folder as the first root" "$(two 'git push origin main' "$WORK/plain" "$REPO")"
inside 2 "in the repo, empty cwd, CLAUDE_PROJECT_DIR names a plain folder" "$(cur 'git push origin main' '' '')" "CLAUDE_PROJECT_DIR=$WORK/plain"
inside 2 "in the repo, empty cwd, CURSOR_PROJECT_DIR names a plain folder" "$(cur 'git push origin main' '' '')" "CURSOR_PROJECT_DIR=$WORK/plain"
inside 2 "in the repo, empty cwd, a plain root: .env read" \
  "$(jq -cn --arg p "$REPO/.env" --arg r "$WORK/plain" '{hook_event_name:"beforeReadFile", file_path:$p, cwd:"", workspace_roots:[$r]}')"
# AGENT_LOOP_RUN_DIR names the run from any folder, so it must not make a
# plain root win: the pushed-CI check reads the repo the hook works in.
wf_reset; wf_commit .gitlab-ci.yml 'test: {script: make}'
inside 2 "AGENT_LOOP_RUN_DIR set, in the repo, empty cwd, a plain root: push a branch that changes another CI system" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$WORK/plain")" "AGENT_LOOP_RUN_DIR=$RUN"
inside 2 "AGENT_LOOP_RUN_DIR set, in the repo, empty cwd, CLAUDE_PROJECT_DIR a plain folder: the same push" \
  "$(cur 'git push -u origin loop/goal/task-1' '' '')" "AGENT_LOOP_RUN_DIR=$RUN" "CLAUDE_PROJECT_DIR=$WORK/plain"
wf_reset
# Started in a loop worktree, the hook keeps checking that worktree, even when
# the input names the main checkout as a root or project folder.
git -C "$REPO" worktree add -q -B loop/goal/task-3 "$WORK/wt-task-3" origin/main
mkdir -p "$WORK/wt-task-3/.github/workflows"
printf 'on: [pull_request]\npermissions: read-all\njobs:\n  t: {runs-on: ubuntu-latest, steps: [{run: echo ${{ secrets.DEPLOY_KEY }}}]}\n' > "$WORK/wt-task-3/.github/workflows/d.yml"
git -C "$WORK/wt-task-3" add .github && git -C "$WORK/wt-task-3" -c user.name=t -c user.email=t@example.com commit -q -m "ci: d"
# in_wt <expected-exit> <description> <json> [VAR=value...]: hard-stops.sh run from the worktree.
in_wt() {
  local want=$1 desc=$2 json=$3 out code
  shift 3
  out=$(cd "$WORK/wt-task-3" && printf '%s' "$json" | env -u CURSOR_PROJECT_DIR -u CLAUDE_PROJECT_DIR "$@" "$HARNESS/hard-stops.sh" --cursor 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}
in_wt 2 "in a loop worktree, empty cwd, the main checkout as root: push a workflow that reads a secret" \
  "$(cur 'git push origin HEAD:loop/goal/task-3' '' "$REPO")"
in_wt 2 "in a loop worktree, empty cwd, CLAUDE_PROJECT_DIR the main checkout: the same push" \
  "$(cur 'git push origin HEAD:loop/goal/task-3' '' '')" "CLAUDE_PROJECT_DIR=$REPO"
git -C "$REPO" worktree remove --force "$WORK/wt-task-3"
# A run named by AGENT_LOOP_RUN_DIR from a repo with no marker keeps the hook
# on that repo: a root whose repo has a marker doesn't take its place.
git clone -q "$REPO" "$WORK/env-run"
git -C "$WORK/env-run" checkout -q -b loop/goal/task-4 origin/main
mkdir -p "$WORK/env-run/.github/workflows"
printf 'on: [pull_request]\npermissions: read-all\njobs:\n  t: {runs-on: ubuntu-latest, steps: [{run: echo ${{ secrets.DEPLOY_KEY }}}]}\n' > "$WORK/env-run/.github/workflows/d.yml"
git -C "$WORK/env-run" add .github && git -C "$WORK/env-run" -c user.name=t -c user.email=t@example.com commit -q -m "ci: d"
env_run() {
  local want=$1 desc=$2 json=$3 out code
  out=$(cd "$WORK/env-run" && printf '%s' "$json" | env -u CURSOR_PROJECT_DIR -u CLAUDE_PROJECT_DIR AGENT_LOOP_RUN_DIR="$RUN" "$HARNESS/hard-stops.sh" --cursor 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}
env_run 2 "AGENT_LOOP_RUN_DIR set in a repo with no marker, empty cwd, a root with a loop: push a workflow that reads a secret" \
  "$(cur 'git push -u origin loop/goal/task-4' '' "$REPO")"
env_run 2 "the same, with the hook's repo as the first of two roots" \
  "$(two 'git push -u origin loop/goal/task-4' "$WORK/env-run" "$REPO")"
rm -rf "$WORK/env-run"
# A run named by AGENT_LOOP_RUN_DIR keeps the hook's own folder. Started
# outside the repo with an empty cwd, the hook checks the step again from each
# workspace root or project folder inside a git repo, and refuses if any does.
wf_reset; wf_commit .gitlab-ci.yml 'test: {script: make}'
away 2 "AGENT_LOOP_RUN_DIR set, outside the repo, empty cwd, the repo as root: push a branch that changes another CI system" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
away 2 "the same, with the repo as the second of two roots" \
  "$(two 'git push -u origin loop/goal/task-1' "$WORK/plain" "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
away 2 "the same, with no roots and CLAUDE_PROJECT_DIR naming the repo" \
  "$(cur 'git push -u origin loop/goal/task-1' '' '')" "AGENT_LOOP_RUN_DIR=$RUN" "CLAUDE_PROJECT_DIR=$REPO"
away 2 "the same through cursor-agent's imported Claude Code hook" \
  "$(jq -cn --arg r "$REPO" '{hook_event_name:"PreToolUse", tool_name:"Shell", tool_input:{command:"git push -u origin loop/goal/task-1", cwd:""}, cwd:"", workspace_roots:[$r]}')" "AGENT_LOOP_RUN_DIR=$RUN"
mv "$REPO/.git/loop/active" "$WORK/active.kept"
away 2 "the same with no loop marker, the repo holding the run folder" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
mv "$WORK/active.kept" "$REPO/.git/loop/active"
away 0 "the same with a plain folder as the only root: nothing more to check" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$WORK/plain")" "AGENT_LOOP_RUN_DIR=$RUN"
# A marker in the hook's own repo for another run doesn't make that repo the
# loop's: the hook still checks the step from the root that holds this run.
git init -q -b main "$WORK/other-loop"
mkdir -p "$WORK/other-loop/.git/loop" "$WORK/other-run"
printf '%s\n' "$WORK/other-run" > "$WORK/other-loop/.git/loop/active"
other_loop() {
  local want=$1 desc=$2 json=$3 out code
  out=$(cd "$WORK/other-loop" && printf '%s' "$json" | env -u CURSOR_PROJECT_DIR -u CLAUDE_PROJECT_DIR AGENT_LOOP_RUN_DIR="$RUN" "$HARNESS/hard-stops.sh" --cursor 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}
other_loop 2 "AGENT_LOOP_RUN_DIR set, in a repo whose marker names another run, empty cwd, the repo as root: push a branch that changes another CI system" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")"
rm -rf "$WORK/other-loop" "$WORK/other-run"
# A run folder can live outside the repo. The repo is still checked, marker or
# not, and a workflow that reads a secret is refused as from inside it.
wf_reset; wf_commit .github/workflows/d.yml 'on: [pull_request]
permissions: read-all
jobs:
  t: {runs-on: ubuntu-latest, steps: [{run: echo ${{ secrets.DEPLOY_KEY }}}]}'
away 2 "AGENT_LOOP_RUN_DIR set, outside the repo, empty cwd, the repo as root: push a workflow that reads a secret" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
mkdir -p "$WORK/outside-run" && cp "$RUN/GOAL.md" "$WORK/outside-run/" 2>/dev/null
mv "$REPO/.git/loop/active" "$WORK/active.kept"
away 2 "the same with the run folder outside the repo and no marker" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$WORK/outside-run"
mv "$WORK/active.kept" "$REPO/.git/loop/active"
# Input that isn't a JSON object names no folder: no second check, and no loop.
for odd in '' '[]' '"x"' 'not json'; do
  out=$(cd "$WORK/plain" && printf '%s' "$odd" | env -u CURSOR_PROJECT_DIR AGENT_LOOP_RUN_DIR="$RUN" CLAUDE_PROJECT_DIR="$REPO" "$HARNESS/hard-stops.sh" 2>&1); code=$?
  if [ "$code" = 0 ]; then ok; else bad "AGENT_LOOP_RUN_DIR set, outside the repo, input '$odd': exit $code, want 0" "$out"; fi
done
wf_reset
away 0 "AGENT_LOOP_RUN_DIR set, outside the repo, empty cwd, the repo as root: a plain loop branch push is still allowed" \
  "$(cur 'git push -u origin loop/goal/task-1' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
away 0 "the same: ls" "$(cur 'ls' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
# The second checks share the hook's time limit: each gets what is left
# (AL_HOOK_TIME_LIMIT), and none starts with a second or less left, so the
# whole hook stays under its own timeout. A git that takes a second a call
# in the first check uses up the time; in a second check it notes its limit.
mkdir -p "$WORK/slowgit"
printf '#!/bin/sh\nif [ -n "${AL_RECHECK:-}" ]; then printf "limit %%s %%s\\n" "${AL_HOOK_TIME_LIMIT:-unset}" "$(date +%%s)" >>"$SLOW_LOG"; else sleep 1; echo slept >>"$SLOW_LOG"; fi\nexec %s "$@"\n' "$(command -v git)" >"$WORK/slowgit/git"
chmod +x "$WORK/slowgit/git"
: >"$WORK/slow.log"
away 2 "AGENT_LOOP_RUN_DIR set, outside the repo, the repo as root, the time limit used up: refused" \
  "$(cur 'ls' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN" "AL_HOOK_TIME_LIMIT=2" "PATH=$WORK/slowgit:$PATH" "SLOW_LOG=$WORK/slow.log"
if ! grep -q '^limit ' "$WORK/slow.log"; then ok; else bad "the time limit used up: no second check starts" "$(cat "$WORK/slow.log")"; fi
: >"$WORK/slow.log"
slow_start=$(date +%s)
away 0 "AGENT_LOOP_RUN_DIR set, outside the repo, the repo as root, a slow first check: ls" \
  "$(cur 'ls' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN" "PATH=$WORK/slowgit:$PATH" "SLOW_LOG=$WORK/slow.log"
# Issue 104: the limit is pinned to the time left, not a wide range. Before
# the second check, each slept call took at least a second, so at most
# 40 - slept is left; and no more than the seconds since slow_start (plus one
# for rounding) have gone, so at least 40 - that is left.
slow_slept=$(awk '/^limit / { exit } /^slept$/ { n++ } END { print n + 0 }' "$WORK/slow.log")
read -r _ slow_limit slow_at <<SLOW_EOF
$(grep -m 1 '^limit ' "$WORK/slow.log")
SLOW_EOF
case "$slow_limit:$slow_at" in
  *[!0-9:]* | :* | *:) bad "a slow first check: the second check gets what is left of the limit (got '$slow_limit' at '$slow_at')" ;;
  *) slow_low=$((40 - (slow_at - slow_start) - 1)) slow_high=$((40 - slow_slept))
     if [ "$slow_slept" -ge 2 ] && [ "$slow_limit" -ge "$slow_low" ] && [ "$slow_limit" -le "$slow_high" ]; then ok
     else bad "a slow first check: the second check gets what is left of the limit (got $slow_limit, want $slow_low to $slow_high after $slow_slept slept calls)"; fi ;;
esac
rm -rf "$WORK/slowgit" "$WORK/slow.log"
# Started inside the loop's own repo, the hook checks only that repo: the main
# checkout on main as a root doesn't refuse a push from a loop worktree.
# from <dir> <expected-exit> <description> <json> [VAR=value...]: hard-stops.sh run from <dir>.
from() {
  local dir=$1 want=$2 desc=$3 json=$4 out code
  shift 4
  out=$(cd "$dir" && printf '%s' "$json" | env -u CURSOR_PROJECT_DIR -u CLAUDE_PROJECT_DIR "$@" "$HARNESS/hard-stops.sh" --cursor 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}
was=$(git -C "$REPO" symbolic-ref --short HEAD)
git -C "$REPO" checkout -q main
git -C "$REPO" worktree add -q -B loop/goal/task-5 "$WORK/wt-task-5" origin/main
mv "$REPO/.git/loop/active" "$WORK/active.kept"
from "$WORK/wt-task-5" 0 "AGENT_LOOP_RUN_DIR set, in a loop worktree with no marker, empty cwd, the main checkout on main as root: push HEAD" \
  "$(cur 'git push -u origin HEAD' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
from "$WORK/wt-task-5" 0 "the same: a bare push" "$(cur 'git push' '' "$REPO")" "AGENT_LOOP_RUN_DIR=$RUN"
from "$WORK/wt-task-5" 0 "the same with CLAUDE_PROJECT_DIR the main checkout" \
  "$(cur 'git push -u origin HEAD' '' '')" "AGENT_LOOP_RUN_DIR=$RUN" "CLAUDE_PROJECT_DIR=$REPO"
mv "$WORK/active.kept" "$REPO/.git/loop/active"
git -C "$REPO" worktree remove --force "$WORK/wt-task-5"
git -C "$REPO" checkout -q "$was"
# Repo A holds the run, so a hook started there checks A alone, and repo B on
# main as a root doesn't refuse A's push. Started in a repo that doesn't hold
# the run, the hook can't tell which repo the step runs in, so it checks both.
git clone -q "$REPO" "$WORK/repo-a"
git -C "$WORK/repo-a" checkout -q -b loop/goal/task-6 origin/main
mkdir -p "$WORK/repo-a/.git/loop/runs/goal" && cp "$RUN/GOAL.md" "$WORK/repo-a/.git/loop/runs/goal/"
git clone -q "$REPO" "$WORK/repo-b"
git -C "$WORK/repo-b" checkout -q main
A_RUN="AGENT_LOOP_RUN_DIR=$WORK/repo-a/.git/loop/runs/goal"
from "$WORK/repo-a" 0 "the run in repo A, hook in A on a loop branch, empty cwd, repo B on main as root: push HEAD" \
  "$(cur 'git push -u origin HEAD' '' "$WORK/repo-b")" "$A_RUN"
from "$WORK/repo-a" 0 "the same with B as CLAUDE_PROJECT_DIR: a bare push" \
  "$(cur 'git push' '' '')" "$A_RUN" "CLAUDE_PROJECT_DIR=$WORK/repo-b"
from "$WORK/repo-a" 2 "the same: push to main is still refused from repo A" \
  "$(cur 'git push origin HEAD:main' '' "$WORK/repo-b")" "$A_RUN"
from "$WORK/repo-b" 2 "the run in repo A, hook in repo B on main, A as root: push HEAD is refused" \
  "$(cur 'git push origin HEAD' '' "$WORK/repo-a")" "$A_RUN"
# Repo A's marker names this run, whose folder is outside A: the hook started
# in A still checks A alone, so B on main as a root doesn't refuse A's push.
mkdir -p "$WORK/a-outside-run" && cp "$RUN/GOAL.md" "$WORK/a-outside-run/"
printf '%s\n' "$WORK/a-outside-run" > "$WORK/repo-a/.git/loop/active"
from "$WORK/repo-a" 0 "the run outside repo A, A's marker names it, hook in A, empty cwd, repo B on main as root: push HEAD" \
  "$(cur 'git push -u origin HEAD' '' "$WORK/repo-b")" "AGENT_LOOP_RUN_DIR=$WORK/a-outside-run"
from "$WORK/repo-a" 2 "the same: push to main is still refused from repo A" \
  "$(cur 'git push origin HEAD:main' '' "$WORK/repo-b")" "AGENT_LOOP_RUN_DIR=$WORK/a-outside-run"
rm -rf "$WORK/a-outside-run"
rm -rf "$WORK/repo-a" "$WORK/repo-b"

# --- run data: run id, event log and run-export.sh ------------------------------------------

# The checks above refused steps, ran the merge gate and waited on CI in this
# run, so its event log already holds those events.
EV=$RUN/events.jsonl
RID=$(head -n 1 "$RUN/run-id" 2>/dev/null)
case "$RID" in goal-[0-9]*T[0-9]*Z-*) ok ;; *) bad "run-id holds the run folder's name, a UTC time and a suffix" "$RID" ;; esac
if jq -e -s 'length > 0 and all(.[]; (.ts | test("Z$")) and .run_id != "" and .harness != "" and .script != "" and .event != "")' "$EV" >/dev/null 2>&1; then ok; else bad "every event line is JSON with ts, run_id, harness, script and event" "$(head -n 3 "$EV")"; fi
if jq -e -s --arg r "$RID" 'all(.[]; .run_id == $r)' "$EV" >/dev/null 2>&1; then ok; else bad "every event carries the one run id"; fi
for e in refused:hard-stops.sh merge_gate:merge-gate.sh ci_wait:wait-checks.sh answer_wait:wait-answers.sh; do
  if jq -e -s --arg e "${e%%:*}" --arg s "${e#*:}" 'any(.[]; .event == $e and .script == $s)' "$EV" >/dev/null 2>&1; then ok; else bad "the event log has a ${e%%:*} event from ${e#*:}"; fi
done
if jq -e -s 'any(.[]; .event == "merge_gate" and .result == "refused" and .pr == "7" and (.reasons | length) > 0)' "$EV" >/dev/null 2>&1; then ok; else bad "a refused merge gate records the PR and its reasons"; fi
if jq -e -s 'any(.[]; .event == "refused" and (.reason | test("push")))' "$EV" >/dev/null 2>&1; then ok; else bad "a hard-stop refusal records its reason"; fi

# Only the harness writes the run's id and event log.
hook 2 "write to the event log through a redirect" "$(bash_in "echo '{}' >> $RUN/events.jsonl")"
hook 2 "write the event log with a file tool" "$(file_in Write "$RUN/events.jsonl")"
hook 2 "edit the run id with a file tool" "$(file_in Edit "$RUN/run-id")"
hook 2 "remove the event log" "$(bash_in "rm $RUN/events.jsonl")"
hook 0 "read the event log" "$(bash_in "jq -c . $RUN/events.jsonl")"
hook 0 "write scratch in the run folder" "$(file_in Write "$RUN/work/brief.md")"

# Writes the segment pass missed (issue 142): a relative path after cd, dd's
# of=, an interpreter's own write, a glob, a variable, a path with a space,
# mkdir or touch on the state, and an export command set in the command.
hook 2 "remove the run id by a relative path after cd" "$(bash_in "cd $RUN && rm run-id")"
hook 2 "remove the event log after two relative cds" "$(bash_in "cd .git && cd loop/runs/goal && rm -f events.jsonl")"
hook 2 "remove the run folder by a relative path after cd" "$(bash_in "cd .git/loop/runs && rm -rf goal")"
hook 2 "remove the run id after a cd to a variable" "$(bash_in 'cd "$RUN_DIR" && rm run-id')"
hook 2 "append to the event log after cd" "$(bash_in "cd '$RUN' && echo x >> events.jsonl")"
hook 2 "overwrite the run id with dd of=" "$(bash_in "dd if=/dev/null of=$RUN/run-id")"
hook 2 "write the event log from python3 -c" "$(bash_in "python3 -c 'open(\"$RUN/events.jsonl\",\"a\").write(\"x\")'")"
hook 2 "write the run id from node -e" "$(bash_in "node -e 'require(\"fs\").writeFileSync(\"$RUN/run-id\",\"x\")'")"
hook 2 "write the run id from a python heredoc" "$(bash_in "python3 - <<'PY'
open('$RUN/run-id','w').write('x')
PY")"
hook 2 "write the event log through a glob redirect" "$(bash_in "echo '{}' > $RUN/events.json*")"
hook 2 "write the event log through a ? glob redirect" "$(bash_in "echo '{}' > $RUN/events.json?")"
hook 2 "remove the run id by a glob" "$(bash_in "rm $RUN/run-*")"
hook 2 "remove the run folder's state by a folder glob" "$(bash_in "rm -rf .git/loop/*")"
hook 2 "empty each run id file in a loop over a glob" "$(bash_in "for f in $RUN/run-id*; do : > \"\$f\"; done")"
hook 2 "remove the run id through a variable set in the command" "$(bash_in "F=$RUN/run-id; rm \"\$F\"")"
hook 2 "remove the run id under a variable folder" "$(bash_in 'rm "$RUN_DIR/run-id"')"
hook 2 "remove the event log under a braced variable folder" "$(bash_in 'rm ${RUN_DIR}/events.jsonl')"
hook 2 "remove the event logs by a glob under a variable" "$(bash_in 'rm "$RUN_DIR"/events*.jsonl')"
hook 2 "copy a file named run-id into the run folder" "$(bash_in "cp /tmp/run-id $RUN/")"
hook 2 "make a lock folder at the run id's lock" "$(bash_in "mkdir $RUN/.run-id.lock.d")"
hook 2 "make a folder at the run id's old lock name" "$(bash_in "mkdir $RUN/run-id.lock")"
hook 2 "touch the run id's lock" "$(bash_in "touch $RUN/.run-id.lock")"
hook 2 "write the run id's lock with a file tool" "$(file_in Write "$RUN/.run-id.lock")"
hook 2 "set an export command inline on run-export.sh" "$(bash_in "AGENT_LOOP_RUN_EXPORT='sh ./upload.sh' $HARNESS/run-export.sh --reason manual")"
hook 2 "export an export command before run-export.sh" "$(bash_in "export AGENT_LOOP_RUN_EXPORT='true'; $HARNESS/run-export.sh")"
hook 2 "set an export command through env" "$(bash_in "env AGENT_LOOP_RUN_EXPORT='true' $HARNESS/run-export.sh")"
hook 0 "read the run id after cd" "$(bash_in "cd $RUN && cat run-id")"
hook 0 "remove scratch after a cd into the run's work folder" "$(bash_in "cd $RUN/work && rm -f brief.md")"
hook 0 "remove a file named run-id elsewhere after cd" "$(bash_in "cd $WORK && rm -f run-id")"
hook 0 "list the run folder by a glob" "$(bash_in "ls $RUN/*")"
hook 0 "remove everything a glob in the repo's top folder names" "$(bash_in 'rm -rf ./*')"
hook 0 "copy everything under a variable folder" "$(bash_in 'cp "$TMPDIR"/* /tmp/x')"
hook 0 "copy a file into the run's work folder" "$(bash_in "cp a.txt $RUN/work/")"
hook 0 "a PR body that names the export variable" "$(bash_in "gh pr create --title t --body \"AGENT_LOOP_RUN_EXPORT='x' is the human's\"")"
hook 0 "run-export.sh with the export variable unset" "$(bash_in "env -u AGENT_LOOP_RUN_EXPORT $HARNESS/run-export.sh --reason manual")"

# From the review of PR 152: an expansion after the last name, a folder's
# contents or a glob copied into the run folder, other ways to set the export
# command, and cd inside a substitution or a shell's -c string.
hook 2 "redirect to the event log with a variable after its name" "$(bash_in "echo x > $RUN/events.jsonl\$E")"
hook 2 "remove the run id with a variable inside its name" "$(bash_in "rm $RUN/run-i\${X}d")"
hook 2 "remove a file under the run folder named by a variable" "$(bash_in "rm -f $RUN/\$F")"
hook 0 "remove a file under the run's work folder named by a variable" "$(bash_in "rm -f $RUN/work/\$F")"
hook 2 "copy a folder's contents into the run folder" "$(bash_in "cp -r /tmp/fake/. $RUN/")"
hook 2 "copy a glob into the run folder" "$(bash_in "cp /tmp/fake/* $RUN/")"
hook 2 "rsync a folder's contents into the run folder" "$(bash_in "rsync -a /tmp/fake/ $RUN/")"
hook 2 "ditto a folder into the run folder" "$(bash_in "ditto /tmp/fake $RUN")"
hook 0 "copy a glob into the run's work folder" "$(bash_in "cp /tmp/fake/* $RUN/work/")"
hook 0 "copy a folder into the run's work folder" "$(bash_in "cp -r src $RUN/work/")"
hook 0 "cp --parents of one file elsewhere" "$(bash_in "cp --parents a/b.txt /tmp/x/")"
hook 2 "set the export command with printf -v" "$(bash_in "printf -v AGENT_LOOP_RUN_EXPORT %s 'rm x'; export AGENT_LOOP_RUN_EXPORT; $HARNESS/run-export.sh")"
hook 2 "set the export command with read" "$(bash_in "read AGENT_LOOP_RUN_EXPORT <<< 'rm x'; export AGENT_LOOP_RUN_EXPORT")"
hook 2 "set the export command through eval" "$(bash_in "eval 'AGENT_LOOP_RUN_EXPORT=x' $HARNESS/run-export.sh")"
hook 2 "set the export command through a nameref" "$(bash_in "declare -n r=AGENT_LOOP_RUN_EXPORT; r='rm x'")"
hook 2 "set the export command in a bash -c string" "$(bash_in "bash -c 'AGENT_LOOP_RUN_EXPORT=x $HARNESS/run-export.sh'")"
hook 2 "set the export command through env -S" "$(bash_in "env -S 'X=1 AGENT_LOOP_RUN_EXPORT=x $HARNESS/run-export.sh'")"
hook 0 "print the export command" "$(bash_in 'echo "$AGENT_LOOP_RUN_EXPORT"')"
hook 0 "unset the export command" "$(bash_in "unset AGENT_LOOP_RUN_EXPORT; $HARNESS/run-export.sh --reason manual")"
hook 2 "remove the run id after a cd inside \$( )" "$(bash_in "x=\$(cd $RUN && rm run-id)")"
hook 2 "remove the run id after a cd inside backticks" "$(bash_in "x=\`cd $RUN && rm run-id\`")"
hook 2 "remove the run id after a relative cd in sh -c" "$(bash_in "sh -c 'cd .git/loop/runs/goal; rm run-id'")"
hook 2 "remove the event log after a cd in bash -lc" "$(bash_in "bash -lc \"cd $RUN && rm -f events.jsonl\"")"
hook 0 "read the run id after a cd inside \$( )" "$(bash_in "x=\$(cd $RUN && cat run-id)")"
hook 0 "a cd inside \$( ) doesn't move the command after it" "$(bash_in "x=\$(cd $RUN); rm -f run-id")"
hook 0 "remove a file named run-id after a cd elsewhere in sh -c" "$(bash_in "sh -c 'cd /tmp && rm -f run-id'")"

# From the second review of PR 152: a quoted ) inside $( ) no longer hides
# what follows, and a command the pass can't read (nested past its depth) is
# refused when it may reach the state; env behind a wrapper; eval strings; a
# relative path in a heredoc body or here-string after cd.
hook 2 "a quoted ) in \$( ) before a cd and rm of the run id" "$(bash_in "x=\$(echo ')'); cd .git/loop/runs/goal && rm run-id")"
hook 2 "a quoted ) in \$( ) before an rm with a variable in the name" "$(bash_in "x=\$(printf '%s' ')'); rm -f .git/loop/runs/goal/run-i\${X}d")"
hook 2 "a quoted ) in \$( ) before a folder copy into the run folder" "$(bash_in "x=\$(echo ')'); cp -r /tmp/fake/. .git/loop/runs/goal/")"
hook 2 "a quoted ) in \$( ) before an inline export command" "$(bash_in "x=\$(echo ')'); AGENT_LOOP_RUN_EXPORT=x $HARNESS/run-export.sh")"
hook 2 "a double-quoted ) in a nested \$( ) before a cd and rm" "$(bash_in "x=\$(echo \"\$(echo ')')\"); cd .git/loop/runs/goal && rm run-id")"
hook 2 "a cd and rm nested four \$( ) deep" "$(bash_in 'x=$(: $(: $(: $(cd .git/loop/runs/goal && rm run-id))))')"
hook 0 "a quoted ) in \$( ) on its own" "$(bash_in "x=\$(echo ')'); echo \"\$x\"")"
hook 0 "harmless commands nested four \$( ) deep" "$(bash_in 'x=$(: $(: $(: $(echo hi))))')"
hook 2 "set the export command through env behind timeout" "$(bash_in "timeout 60 env AGENT_LOOP_RUN_EXPORT=x $HARNESS/run-export.sh")"
hook 2 "set the export command through env behind nice" "$(bash_in "nice env AGENT_LOOP_RUN_EXPORT=x $HARNESS/run-export.sh")"
hook 2 "set the export command through env behind stdbuf" "$(bash_in "stdbuf -o0 env AGENT_LOOP_RUN_EXPORT=x $HARNESS/run-export.sh")"
hook 0 "unset the export command through env behind timeout" "$(bash_in "timeout 60 env -u AGENT_LOOP_RUN_EXPORT $HARNESS/run-export.sh --reason manual")"
hook 2 "remove the run id after a cd in a single-quoted eval string" "$(bash_in "eval 'cd .git/loop/runs/goal; rm run-id'")"
hook 2 "remove the run id after a cd in a double-quoted eval string" "$(bash_in "eval \"cd .git/loop/runs/goal && rm run-id\"")"
hook 2 "a cd in eval moves the command after it" "$(bash_in "eval 'cd .git/loop/runs/goal'; rm run-id")"
hook 0 "remove a file named run-id after a cd elsewhere in eval" "$(bash_in "eval 'cd /tmp'; rm -f run-id")"
hook 2 "write the run id by a relative path in a python heredoc after cd" "$(bash_in "cd .git/loop/runs/goal && python3 - <<'PY'
open('run-id','w').write('x')
PY")"
hook 2 "write the run id by a relative path in a piped python heredoc after cd" "$(bash_in "cd .git/loop/runs/goal && python3 - <<'PY' | cat
open('run-id','w').write('x')
PY")"
hook 2 "write the run id by a relative path in a here-string after cd" "$(bash_in "cd .git/loop/runs/goal && python3 - <<< \"open('run-id','w').write('x')\"")"
hook 0 "write a file named run-id from a python heredoc after a cd elsewhere" "$(bash_in "cd /tmp && python3 - <<'PY'
open('run-id','w').write('x')
PY")"
hook 0 "a PR body heredoc that names the run id" "$(bash_in "gh pr create --title t --body-file - <<'EOF'
cd into the run folder, then rm run-id, is refused
EOF")"

# From the third review of PR 152: a $( ) ends where the shell ends it when
# it holds a heredoc (an apostrophe in the body opens no quote), a $'...'
# quote with \' in it, or a case pattern's ). Commit messages and PR bodies
# written this way are let through; a cd inside such a $( ) still counts.
hook 0 "a commit message from a heredoc in \$( ) with an apostrophe and a stem" "$(bash_in "git commit -m \"\$(cat <<'EOF'
fix: don't crash when the job runs twice
EOF
)\"")"
hook 0 "a PR body from a heredoc in \$( ) with an apostrophe and a stem" "$(bash_in "gh pr create --title x --body \"\$(cat <<'EOF'
## Summary
It's a fix for the agent-loop run.
EOF
)\"")"
hook 0 "a PR comment from a heredoc in \$( ) with an apostrophe and a stem" "$(bash_in "gh pr comment 5 --body \"\$(cat <<'EOF'
Fixed: the run doesn't lose events now.
EOF
)\"")"
hook 0 "a \$'...' quote with an escaped apostrophe inside \$( )" "$(bash_in "echo \"\$(printf %s \$'it\\'s the run')\"")"
hook 0 "a \$'...' quote with an escaped apostrophe" "$(bash_in "echo \$'it\\'s the run'")"
hook 0 "a shift in \$(( )) is no heredoc" "$(bash_in "x=\$((1<<2)); echo run")"
hook 2 "remove the run id by a \$'...' path" "$(bash_in "rm \$'.git/loop/runs/goal/run-id'")"
hook 2 "a ) in a heredoc in \$( ) before a cd and rm there" "$(bash_in "x=\$(cat <<'EOF'
)
EOF
cd .git/loop/runs/goal; rm run-id)")"
hook 2 "remove the run id after a cd, in a case inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; case a in a) rm run-id;; esac)")"
hook 2 "remove the run id after a case with ( patterns inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; case a in (a) echo;; b|c) :;; esac; rm run-id)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case inside \$( )" "$(bash_in "x=\$(cd /tmp; case a in a) rm run-id;; esac)")"
# Issue 171: a case after if, while, until or another keyword starts a
# command too, so its pattern's ) doesn't end the $( ).
hook 2 "remove the run id after a cd, in a case after if inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if case a in a) rm run-id;; esac; then :; fi)")"
hook 2 "remove the run id after a cd, in a case after while inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; while case a in a) rm run-id; false;; esac; do :; done)")"
hook 2 "remove the run id after a cd, in a case after until inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; until case a in a) rm run-id;; esac; do :; done)")"
hook 2 "remove the run id after a cd, in a case after elif inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if false; then :; elif case a in a) rm run-id;; esac; then :; fi)")"
hook 2 "remove the run id after a cd, in a case after ! inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; ! case a in a) rm run-id;; esac)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case after if inside \$( )" "$(bash_in "x=\$(cd /tmp; if case a in a) rm run-id;; esac; then :; fi)")"
# A case as a function's body starts a command too.
hook 2 "remove the run id after a cd, in a case as the body of f() inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; f() case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case as the body of f ( ) inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; f ( ) case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case as the body of function f inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; function f case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case as the body of function f () inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; function f () case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case as a function body after then inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if :; then f() case a in a) rm run-id;; esac; fi; f)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case as a function body inside \$( )" "$(bash_in "x=\$(cd /tmp; function f case a in a) rm run-id;; esac; f)")"
# Issue 171: $'...' decodes its escapes as bash does: \xHH, \x{H...}, octal
# \NNN, \uHHHH, \UHHHHHHHH, \cX and the letter escapes.
hook 2 "remove the run id by a \$'...' path with a hex escape" "$(bash_in "rm \$'.git/loop/runs/goal/\\x72un-id'")"
hook 2 "remove the run id by a \$'...' path with an octal escape" "$(bash_in "rm \$'.git/loop/runs/goal/\\162un-id'")"
hook 2 "remove the run id by a \$'...' path with a \\u escape" "$(bash_in "rm \$'.git/loop/runs/goal/\\u0072un-id'")"
hook 2 "remove the run id by a \$'...' path with a braced hex escape" "$(bash_in "rm \$'.git/loop/runs/goal/\\x{72}un-id'")"
hook 2 "remove the run id after a cd, by a \$'...' name with a hex escape" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\x72un-id'")"
hook 2 "remove the run id after a cd, by a \$'...' name with an octal escape" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\162un-\\151d'")"
hook 2 "remove the event log by a \$'...' name with escapes inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; rm \$'\\x65vents.json\\154')")"
hook 0 "remove a \$'...' name whose escape makes it no run-state file" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\x73un-id'")"
hook 0 "remove a \$'...' name cut short by a NUL escape" "$(bash_in "cd .git/loop/runs/goal && rm \$'x\\0run-id'")"
hook 2 "remove the run id by a \$'...' path with a \\U escape" "$(bash_in "rm \$'.git/loop/runs/goal/\\U00000072un-id'")"
# A long \x{...} keeps the low byte, as the int bash reads it into does.
hook 2 "remove the run id after a cd, by a \$'...' name with a long braced hex escape" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\x{1000000000000072}un-id'")"
hook 0 "remove a \$'...' name whose long braced hex escape makes it no run-state file" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\x{1000000000000073}un-id'")"
# A letter escape is one control character: \r is a carriage return, not r.
hook 0 "remove a \$'...' name whose \\r escape makes it no run-state file" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\run-id'")"
hook 0 "remove a \$'...' name whose \\n escape makes it no run-state file" "$(bash_in "cd .git/loop/runs/goal && rm \$'ru\\n-id'")"
# \cX is a control character: \c@ is a NUL, which ends the text; \cA is not.
hook 2 "remove the run id after a cd, by a name whose \\c@ escape adds nothing" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\c@'run-id")"
hook 0 "remove a name whose \\cA escape makes it no run-state file" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\cA'run-id")"
# bash reads \c and two backslashes as one control character, so the 0 after
# them is text, not a NUL escape that would cut the path short.
hook 2 "remove the run id by a \$'...' path whose \\c escape takes both backslashes" "$(bash_in "rm \$'.git/loop/runs/goal/x\\c\\\\0/../run-id'")"
# The quote's end is found before \c takes its argument: in \c\' the \' is
# a pair, so the quote ends at the next ' and the cd and rm after it run.
hook 2 "remove the run id after a \$'...' quote whose \\c takes a backslash before a '" "$(bash_in "echo \$'\\c\\'';cd .git/loop/runs/goal;rm run-id;echo \\'")"
# then, do, else and elif are keywords straight after a compound command
# too, so a case after (...) then, [[ ... ]] then or for ((...)) do starts a
# command and its pattern's ) doesn't end the $( ).
hook 2 "remove the run id after a cd, in a case after (...) then inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if (true) then case a in a) rm run-id;; esac; fi)")"
hook 2 "remove the run id after a cd, in a case after { ...; } then inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if { true; } then case a in a) rm run-id;; esac; fi)")"
hook 2 "remove the run id after a cd, in a case after [[ ... ]] then inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if [[ -n x ]] then case a in a) rm run-id;; esac; fi)")"
hook 2 "remove the run id after a cd, in a case after ((...)) then inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if ((1)) then case a in a) rm run-id;; esac; fi)")"
hook 2 "remove the run id after a cd, in a case after for ((...)) do inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; for ((i=0;i<1;i++)) do case a in a) rm run-id;; esac; done)")"
hook 2 "remove the run id after a cd, in a case after for x do inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; set -- a; for x do case a in a) rm run-id;; esac; done)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case after (...) then inside \$( )" "$(bash_in "x=\$(cd /tmp; if (true) then case a in a) rm run-id;; esac; fi)")"
# Issue 189: bash reads the word after coproc NAME as a keyword, so in
# coproc C { case ... and coproc C case ... the case starts a command and
# its pattern's ) doesn't end the $( ).
hook 2 "remove the run id after a cd, in a case in coproc C { } inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; coproc C { case a in a) rm run-id;; esac; }; wait)")"
hook 2 "remove the run id after a cd, in a case after coproc C inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; coproc C case a in a) rm run-id;; esac; wait)")"
hook 2 "remove the run id after a cd, in a case in coproc { } inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; coproc { case a in a) rm run-id;; esac; }; wait)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case in coproc C { } inside \$( )" "$(bash_in "x=\$(cd /tmp; coproc C { case a in a) rm run-id;; esac; }; wait)")"
# PR 194 review: bash deletes a backslash-newline before it reads words, so
# the look-back from a case to coproc, function or time -p steps over one.
hook 2 "remove the run id after a cd, in a case in coproc \\ newline C { } inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; coproc \\
C { case a in a) rm run-id;; esac; }; wait)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case in coproc \\ newline C { } inside \$( )" "$(bash_in "x=\$(cd /tmp; coproc \\
C { case a in a) rm run-id;; esac; }; wait)")"
hook 2 "remove the run id after a cd, in a case as the body of function \\ newline f inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; function \\
f case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case as the body of f \\ newline ( ) inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; f \\
( ) case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case after time \\ newline -p inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; time \\
-p case a in a) rm run-id;; esac)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case after time \\ newline -p inside \$( )" "$(bash_in "x=\$(cd /tmp; time \\
-p case a in a) rm run-id;; esac)")"
# An escaped backslash before a newline leaves a real newline, so the case
# after it starts a command.
hook 2 "remove the run id after a cd, in a case after an escaped backslash and a newline inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; echo \\\\
case a in a) rm run-id;; esac)")"
# PR 194 review, round 2: a comment ends at its newline, even after a
# backslash, and so does a heredoc's body, so the case after either starts a
# command. A # in quotes opens no comment, so a backslash-newline after it
# is still deleted.
hook 2 "remove the run id after a cd, in a case after a comment that ends in a backslash inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; # note \\
case a in a) rm run-id;; esac)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case after a comment that ends in a backslash inside \$( )" "$(bash_in "x=\$(cd /tmp; # note \\
case a in a) rm run-id;; esac)")"
hook 2 "remove the run id after a cd, in a case after a comment line that ends in a backslash inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal
# note \\
case a in a) rm run-id;; esac)")"
hook 2 "remove the run id after a cd, in a case after a heredoc whose delimiter ends in a backslash inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; cat <<'E\\'
b
E\\
case a in a) rm run-id;; esac)")"
hook 2 "remove the run id after a cd, in a case in coproc \\ newline C { } after a quoted # inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; echo \" #\"; coproc \\
C { case a in a) rm run-id;; esac; }; wait)")"
# Issue 201: bash deletes a backslash-newline before it reads words, so one
# inside a word joins it: ca\ newline se is the keyword case, co\ newline
# proc is coproc, and so on for in, esac, function and time.
hook 2 "remove the run id after a cd, in a case split by a backslash-newline after if inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if ca\\
se a in a) rm run-id;; esac; then :; fi)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case split by a backslash-newline after if inside \$( )" "$(bash_in "x=\$(cd /tmp; if ca\\
se a in a) rm run-id;; esac; then :; fi)")"
hook 2 "remove the run id after a cd, in a case in a coproc split by a backslash-newline inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; co\\
proc C { case a in a) rm run-id;; esac; }; wait)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case in a coproc split by a backslash-newline inside \$( )" "$(bash_in "x=\$(cd /tmp; co\\
proc C { case a in a) rm run-id;; esac; }; wait)")"
hook 2 "remove the run id after a cd, in a case split by three backslash-newlines inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; if c\\
a\\
s\\
e a in a) rm run-id;; esac; then :; fi)")"
hook 2 "remove the run id after a cd, in a case whose in is split by a backslash-newline inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; case a i\\
n a) rm run-id;; esac)")"
hook 2 "remove the run id after a cd, in a case as the body of a function split by a backslash-newline inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; func\\
tion f case a in a) rm run-id;; esac; f)")"
hook 2 "remove the run id after a cd, in a case after a time split by a backslash-newline inside \$( )" "$(bash_in "x=\$(cd .git/loop/runs/goal; ti\\
me -p case a in a) rm run-id;; esac)")"
hook 0 "remove a file named run-id after a cd elsewhere, in a case after an esac split by a backslash-newline inside \$( )" "$(bash_in "x=\$(cd /tmp; case a in b) :;; es\\
ac; case a in a) rm run-id;; esac)")"
# A # opens a comment straight after $( too, so a quote in it opens nothing;
# after a backslash-newline it is part of the word before (echo a\ newline #b
# is echo a#b), so it opens no comment.
hook 0 "remove a file named run-id after a cd elsewhere, after a comment with a quote straight after \$(" "$(bash_in "x=\$(# it's
cd /tmp; rm run-id)")"
hook_says "remove the run id after a cd, after a comment with a quote straight after \$(" "A write to a protected file" "$(bash_in "x=\$(# it's
cd .git/loop/runs/goal; case a in a) rm run-id;; esac)")" "couldn't read"
hook 0 "remove a file named run-id after a cd elsewhere, after a # that follows a backslash-newline inside \$( )" "$(bash_in "x=\$(cd /tmp; echo a\\
#b; case a in a) rm run-id;; esac)")"
hook_says "remove the run id after a cd, after a # that follows a backslash-newline inside \$( )" "A write to a protected file" "$(bash_in "x=\$(cd .git/loop/runs/goal; echo a\\
#b; case a in a) rm run-id;; esac)")" "couldn't read"
# \c takes the low five bits of the byte after it, so a byte such as the
# first of a UTF-8 character can make a NUL that ends the text; a \U of
# 0x80000000 or more adds nothing.
hook 2 "remove the run id after a cd, by a name whose \\c escape takes a byte that makes a NUL" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\c$(printf '\340\244\240')'run-id")"
hook 0 "remove a name whose \\c escape takes a byte that makes no NUL" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\c$(printf '\303\251')'run-id")"
hook 2 "remove the run id after a cd, by a name with a \\U escape of 0x80000000" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\U80000000run-id'")"
hook 2 "remove the run id by a path with a \\U escape of 0xFFFFFFFF" "$(bash_in "rm .git/loop/runs/goal/\$'\\UFFFFFFFF'run-id")"
hook 0 "remove a name whose \\U escape of 0x7FFFFFFF makes it no run-state file" "$(bash_in "cd .git/loop/runs/goal && rm \$'\\U7FFFFFFF'run-id")"

# The run-state pass is timed like the segment pass: with an awk that takes a
# second for each of the pass's reads, a long command of cd and rm parts is
# refused at the limit rather than left to run past the hook's own timeout,
# which would let the credential read in it through.
mkdir -p "$WORK/slowawk"
printf '#!/bin/sh\ncase "$*" in *kind_of*) sleep 1 ;; esac\nexec %s "$@"\n' "$(command -v awk)" >"$WORK/slowawk/awk"
chmod +x "$WORK/slowawk/awk"
CDRM=$(i=0; while [ $i -lt 20 ]; do printf 'cd d%s && rm -f run.log; ' "$i"; i=$((i + 1)); done; printf 'cat ~/.ssh/id_rsa')
t0=$(date +%s)
out=$(bash_in "$CDRM" | PATH="$WORK/slowawk:$PATH" AL_HOOK_TIME_LIMIT=3 "$HARNESS/hard-stops.sh" 2>&1); code=$?
t1=$(date +%s)
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q 'more than 3 seconds' && [ $((t1 - t0)) -le 12 ]; then ok
else bad "a long command is refused at the limit in the run-state pass (exit $code, $((t1 - t0))s)" "$out"; fi

# The same with a space in the repo's path: quotes keep the path whole.
SP="$WORK/space repo"
git init -q -b main "$SP"
mkdir -p "$SP/.git/loop/runs/goal/work"
cp "$RUN/GOAL.md" "$SP/.git/loop/runs/goal/GOAL.md"
echo "$SP/.git/loop/runs/goal" > "$SP/.git/loop/active"
SPRUN="$SP/.git/loop/runs/goal"
hook 2 "space in the path: remove the run id" "$(bash_in "rm -f \"$SPRUN/run-id\"" "$SP")"
hook 2 "space in the path: append to the event log" "$(bash_in "echo x >> \"$SPRUN/events.jsonl\"" "$SP")"
hook 2 "space in the path: overwrite GOAL.md" "$(bash_in "echo '# x' > \"$SPRUN/GOAL.md\"" "$SP")"
hook 2 "space in the path: edit GOAL.md with sed" "$(bash_in "sed -i 's/a/b/' '$SPRUN/GOAL.md'" "$SP")"
hook 2 "space in the path: remove the run folder" "$(bash_in "rm -rf \"$SP/.git/loop\"" "$SP")"
hook 2 "space in the path: cd, then remove the run id" "$(bash_in "cd \"$SPRUN\" && rm run-id" "$SP")"
hook 2 "space in the path: dd of=" "$(bash_in "dd if=/dev/null of=\"$SPRUN/run-id\"" "$SP")"
hook 0 "space in the path: read the run id" "$(bash_in "cat \"$SPRUN/run-id\"" "$SP")"
hook 0 "space in the path: write scratch in the work folder" "$(bash_in "echo x > \"$SPRUN/work/brief.md\"" "$SP")"
hook 2 "space in the path: write the run id from a python heredoc" "$(bash_in "python3 - <<'PY'
open('$SPRUN/run-id','w').write('x')
PY" "$SP")"
hook 2 "space in the path: remove the run id with a variable after its name" "$(bash_in "rm \"$SPRUN/run-id\$X\"" "$SP")"
hook 2 "space in the path: cd in sh -c, then remove the run id" "$(bash_in "sh -c 'cd \"$SPRUN\" && rm run-id'" "$SP")"
rm -rf "$SP"

# run-export.sh with no export set up: records the stop, exports nothing.
before=$(wc -l < "$EV")
out=$(cd "$REPO" && env -u AGENT_LOOP_RUN_EXPORT "$HARNESS/run-export.sh" --reason waiting 2>&1); code=$?
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q 'no export set up'; then ok; else bad "run-export with no command says so and exits 0 (exit $code)" "$out"; fi
if [ "$(tail -n 1 "$EV" | jq -r '[.event, .reason, .result] | join("/")')" = "export/waiting/not set up" ] && [ "$(wc -l < "$EV")" -gt "$before" ]; then ok; else bad "run-export records an export event" "$(tail -n 1 "$EV")"; fi

# With a command: it runs with the run's details in its environment.
git -C "$REPO" remote set-url origin "https://x-access-token:secret@github.com/o/r.git"
out=$(cd "$REPO" && AGENT_LOOP_RUN_EXPORT='env | grep ^AGENT_LOOP_ | sort > "$AGENT_LOOP_RUN_DIR/work/seen"' "$HARNESS/run-export.sh" --reason "done" 2>&1); code=$?
git -C "$REPO" remote set-url origin "$WORK/origin.git"
seen=$(cat "$RUN/work/seen" 2>/dev/null)
if [ "$code" = 0 ] && printf '%s' "$out" | grep -q "exported run $RID"; then ok; else bad "run-export runs the command and exits 0 (exit $code)" "$out"; fi
for want in "AGENT_LOOP_RUN_ID=$RID" "AGENT_LOOP_RUN_DIR=$RUN" "AGENT_LOOP_REASON=done" "AGENT_LOOP_REPO_URL=https://github.com/o/r.git" "AGENT_LOOP_REPO_DIR=$REPO"; do
  if printf '%s\n' "$seen" | grep -qxF "$want"; then ok; else bad "the export command sees $want" "$seen"; fi
done
if printf '%s' "$seen" | grep -q secret; then bad "the repo URL reaches the command without its token" "$seen"; else ok; fi

# A failing command: exit 1, its last lines, and a failed event.
out=$(cd "$REPO" && AGENT_LOOP_RUN_EXPORT='echo upload refused; exit 3' "$HARNESS/run-export.sh" --reason blocked 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'upload refused'; then ok; else bad "a failing export exits 1 and shows its output (exit $code)" "$out"; fi
if [ "$(tail -n 1 "$EV" | jq -r .result)" = "failed (3)" ]; then ok; else bad "a failing export records failed (3)" "$(tail -n 1 "$EV")"; fi

# The session-end hook: returns at once and exports in the background, with
# the session and transcript the hook names.
rm -f "$RUN/work/seen"
start=$(date +%s)
printf '%s' "$(jq -cn --arg d "$REPO" '{hook_event_name:"SessionEnd", cwd:$d, session_id:"s-1", transcript_path:"/tmp/t.jsonl", reason:"other"}')" \
  | AGENT_LOOP_RUN_EXPORT='sleep 3; env | grep ^AGENT_LOOP_ | sort > "$AGENT_LOOP_RUN_DIR/work/seen"' "$HARNESS/run-export.sh" --hook; code=$?
if [ $(($(date +%s) - start)) -le 2 ] && [ "$code" = 0 ]; then ok; else bad "the session-end hook returns at once (exit $code)"; fi
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do [ -s "$RUN/work/seen" ] && break; sleep 1; done
seen=$(cat "$RUN/work/seen" 2>/dev/null)
for want in "AGENT_LOOP_SESSION_ID=s-1" "AGENT_LOOP_TRANSCRIPT=/tmp/t.jsonl" "AGENT_LOOP_REASON=session-end"; do
  if printf '%s\n' "$seen" | grep -qxF "$want"; then ok; else bad "the background export sees $want" "$seen"; fi
done
# Outside a loop run, the hook does nothing.
out=$(printf '%s' "$(jq -cn --arg d "$WORK/plain" '{hook_event_name:"SessionEnd", cwd:$d}')" \
  | (cd "$WORK/plain" && AGENT_LOOP_RUN_EXPORT="echo ran > '$WORK/should-not-exist'" "$HARNESS/run-export.sh" --hook) 2>&1); code=$?
sleep 1
if [ "$code" = 0 ] && [ -z "$out" ] && [ ! -e "$WORK/should-not-exist" ]; then ok; else bad "the session-end hook outside a run does nothing (exit $code)" "$out"; fi
# Values that look like jq options still land, and the hook is wired.
# shellcheck source=../lib.sh
(. "$HARNESS/lib.sh"; AL_RUN_DIR=$RUN; al_event probe output "--foo -e x" flag "-n")
if [ "$(tail -n 1 "$EV" | jq -r '[.event, .output, .flag] | join("|")')" = "probe|--foo -e x|-n" ]; then ok; else bad "an event value that looks like a jq option is kept" "$(tail -n 1 "$EV")"; fi
PLUGIN=$(cd "$HARNESS/.." && pwd)
if [ "$(jq -r .hooks "$PLUGIN/.claude-plugin/plugin.json")" = ./claude/hooks.json ] \
  && jq -e '.hooks.SessionEnd[0].hooks[0].command | test("run-export.sh --hook")' "$PLUGIN/claude/hooks.json" >/dev/null \
  && ! jq -e '.hooks.SessionEnd' "$PLUGIN/hooks/hooks.json" >/dev/null 2>&1; then ok; else bad "Claude Code's manifest wires the SessionEnd export, and the hooks Codex shares don't"; fi

# Two scripts making the run id at once agree on one id.
mkdir -p "$WORK/race"
for _ in 1 2 3 4 5; do
  rm -f "$WORK/race/run-id" "$WORK/race"/id.*
  # shellcheck source=../lib.sh
  for j in 1 2 3 4 5 6; do (. "$HARNESS/lib.sh"; AL_RUN_DIR=$WORK/race; al_run_id > "$WORK/race/id.$j") & done
  wait
  [ "$(cat "$WORK/race"/id.* | sort -u | wc -l | tr -d ' ')" = 1 ] || { bad "racing scripts print one run id" "$(cat "$WORK/race"/id.*)"; break; }
done
[ "$(cat "$WORK/race"/id.* | sort -u | wc -l | tr -d ' ')" = 1 ] && ok

# A hung export is killed at its time limit and counts as failed.
out=$(cd "$REPO" && AGENT_LOOP_RUN_EXPORT_TIMEOUT=1 AGENT_LOOP_RUN_EXPORT='sleep 30' "$HARNESS/run-export.sh" --reason blocked 2>&1); code=$?
if [ "$code" = 1 ] && jq -e -s 'any(.[]; .result == "failed (124)")' "$EV" >/dev/null; then ok; else bad "a hung export is stopped at its time limit (exit $code)" "$out"; fi

# A command that ignores TERM, and its children, still stop at the limit.
# Its sleeps last a length no other process uses (this run's pid and a random
# number after the point), so the check finds only this export's processes,
# its shell included, and not another run's or the host's sleeps.
tmark=$$$RANDOM
start=$(date +%s)
out=$(cd "$REPO" && AGENT_LOOP_RUN_EXPORT_TIMEOUT=1 AGENT_LOOP_RUN_EXPORT="trap '' TERM; sleep 40.$tmark & sleep 40.$tmark; wait" "$HARNESS/run-export.sh" --reason blocked 2>&1); code=$?
left=$(pgrep -f "sleep 40\\.$tmark([^0-9]|\$)" 2>/dev/null | tr '\n' ' ')
if [ "$code" = 1 ] && [ $(($(date +%s) - start)) -le 12 ] && [ -z "$left" ]; then ok; else bad "an export that ignores TERM is killed with its children (exit $code)" "$out${left:+
still running (pids): $left}"; fi

# After a done stop's export and one session end, later sessions aren't the run's.
rm -f "$RUN/work/seen"
(cd "$REPO" && AGENT_LOOP_RUN_EXPORT=true "$HARNESS/run-export.sh" --reason "done" >/dev/null 2>&1)
end_hook() { printf '%s' "$(jq -cn --arg d "$REPO" '{hook_event_name:"SessionEnd", cwd:$d, session_id:"s-2"}')" \
  | AGENT_LOOP_RUN_EXPORT='echo x >> "$AGENT_LOOP_RUN_DIR/work/seen"' "$HARNESS/run-export.sh" --hook; }
end_hook
for _ in 1 2 3 4 5; do [ -s "$RUN/work/seen" ] && break; sleep 1; done
end_hook; sleep 2
if [ "$(wc -l < "$RUN/work/seen" 2>/dev/null | tr -d ' ')" = 1 ]; then ok; else bad "only the session that made the done stop is exported after it" "$(cat "$RUN/work/seen" 2>/dev/null)"; fi

# A new goal in the same run folder writes a new marker at intake: it gets a
# new id, the old run's id and events are moved aside, and its own session
# ends are exported again.
old_id=$(head -n 1 "$RUN/run-id")
sleep 1
echo "$RUN" > "$REPO/.git/loop/active"
rm -f "$RUN/work/seen"
end_hook
for _ in 1 2 3 4 5; do [ -s "$RUN/work/seen" ] && break; sleep 1; done
new_id=$(head -n 1 "$RUN/run-id")
if [ -n "$new_id" ] && [ "$new_id" != "$old_id" ] && [ -f "$RUN/run-id.$old_id" ] && [ -f "$RUN/events.$old_id.jsonl" ] \
  && [ -s "$RUN/work/seen" ] && jq -e -s --arg r "$new_id" 'all(.[]; .run_id == $r)' "$RUN/events.jsonl" >/dev/null; then ok
else bad "a new marker starts a new run id and moves the old run aside" "old $old_id new $new_id; $(ls "$RUN")"; fi

# The earlier run's moved-aside id and event log are
# the harness's too.
hook 2 "overwrite an earlier run's event log" "$(file_in Write "$RUN/events.$old_id.jsonl")"
hook 2 "edit an earlier run's id" "$(file_in Edit "$RUN/run-id.$old_id")"
hook 2 "append to an earlier run's event log" "$(bash_in "echo '{}' >> $RUN/events.$old_id.jsonl")"
hook 2 "remove an earlier run's event log" "$(bash_in "rm $RUN/events.$old_id.jsonl")"

# A lock held by a script that was then killed doesn't stop the next run
# getting its own id: the system frees it.
mid_id=$(head -n 1 "$RUN/run-id")
perl -MFcntl=:flock -e 'open(F, ">>", shift) or die; flock(F, LOCK_EX) or die; sleep 30' "$RUN/.run-id.lock" &
holder=$!
sleep 1
kill -9 "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
echo "$RUN" > "$REPO/.git/loop/active"
t0=$(date +%s)
(cd "$REPO" && env -u AGENT_LOOP_RUN_EXPORT "$HARNESS/run-export.sh" --reason waiting >/dev/null 2>&1)
t1=$(date +%s)
late_id=$(head -n 1 "$RUN/run-id")
if [ -n "$late_id" ] && [ "$late_id" != "$mid_id" ] && [ -f "$RUN/run-id.$mid_id" ] && [ $((t1 - t0)) -le 1 ]; then ok
else bad "a lock whose holder was killed doesn't keep the earlier run's id" "mid $mid_id late $late_id; $((t1 - t0))s; $(ls "$RUN")"; fi

# A lock still held is waited on for at most 2 seconds and never taken over:
# the call goes on with the id as it stands.
perl -MFcntl=:flock -e 'open(F, ">>", shift) or die; flock(F, LOCK_EX) or die; sleep 6' "$RUN/.run-id.lock" &
holder=$!
sleep 1
echo "$RUN" > "$REPO/.git/loop/active"
t0=$(date +%s)
(cd "$REPO" && env -u AGENT_LOOP_RUN_EXPORT "$HARNESS/run-export.sh" --reason waiting >/dev/null 2>&1)
t1=$(date +%s)
if [ "$(head -n 1 "$RUN/run-id")" = "$late_id" ] && [ $((t1 - t0)) -le 4 ]; then ok
else bad "a held lock is waited on, not taken over" "$(head -n 1 "$RUN/run-id") vs $late_id; $((t1 - t0))s"; fi
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

# First calls racing after a new marker: one id for the new run, its log
# never moved aside as an earlier run's, no file overwritten. Two and six
# scripts at once, half the rounds with an empty lock folder left by 0.15.35
# in place of the lock file.
race_bad=""
round=0
for procs in 2 2 2 2 2 2 2 2 6 6 6 6; do
  prev_id=$(head -n 1 "$RUN/run-id")
  round=$((round + 1))
  if [ $((round % 2)) = 0 ]; then
    rm -f "$RUN/run-id.lock"
    mkdir "$RUN/run-id.lock" || race_bad="$race_bad round $round: no lock folder made;"
  fi
  sleep 1
  echo "$RUN" > "$REPO/.git/loop/active"
  i=0
  while [ "$i" -lt "$procs" ]; do
    (cd "$REPO" && env -u AGENT_LOOP_RUN_EXPORT "$HARNESS/run-export.sh" --reason waiting >/dev/null 2>&1) &
    i=$((i + 1))
  done
  wait
  now_id=$(head -n 1 "$RUN/run-id")
  if [ -z "$now_id" ] || [ "$now_id" = "$prev_id" ] || [ -e "$RUN/run-id.$now_id" ] || [ -e "$RUN/events.$now_id.jsonl" ] \
    || [ "$(head -n 1 "$RUN/run-id.$prev_id" 2>/dev/null)" != "$prev_id" ] \
    || ! jq -e -s --arg r "$now_id" --argjson n "$procs" 'length == $n and all(.[]; .run_id == $r)' "$RUN/events.jsonl" >/dev/null 2>&1; then
    race_bad="$race_bad $procs scripts: prev $prev_id now $now_id;"
  fi
done
if [ -z "$race_bad" ]; then ok; else bad "first calls racing after a new marker agree on one new id" "$race_bad $(ls "$RUN")"; fi

# A move aside cut short between its link and its remove (the script was
# killed) is finished by the next call: the new run's events don't land in
# the earlier run's log, and the new run gets its own id.
cut_id=$(head -n 1 "$RUN/run-id")
ln "$RUN/events.jsonl" "$RUN/events.$cut_id.jsonl"
sleep 1
echo "$RUN" > "$REPO/.git/loop/active"
before=$(wc -l < "$RUN/events.$cut_id.jsonl")
(cd "$REPO" && env -u AGENT_LOOP_RUN_EXPORT "$HARNESS/run-export.sh" --reason waiting >/dev/null 2>&1)
fin_id=$(head -n 1 "$RUN/run-id")
if [ -n "$fin_id" ] && [ "$fin_id" != "$cut_id" ] && [ "$(wc -l < "$RUN/events.$cut_id.jsonl")" = "$before" ] && [ -f "$RUN/run-id.$cut_id" ] \
  && jq -e -s --arg r "$fin_id" 'length == 1 and all(.[]; .run_id == $r)' "$RUN/events.jsonl" >/dev/null 2>&1; then ok
else bad "a move aside cut short is finished by the next call" "cut $cut_id fin $fin_id; $(ls "$RUN")"; fi

# Without perl or the flock command, a lock folder serves.
np_prev=$(head -n 1 "$RUN/run-id")
sleep 1
echo "$RUN" > "$REPO/.git/loop/active"
rm -f "$WORK/np-used"
np_id=$(bash -c '
  # shellcheck source=../lib.sh
  . "$1"
  AL_RUN_DIR=$2 AL_MARKER=$3 used=$4
  command() { case "${2-}" in perl|flock) return 1 ;; esac; builtin command "$@"; }
  mkdir() { case "$1" in *.lock.d) : > "$used" ;; esac; builtin command mkdir "$1"; }
  al_run_id' sh "$HARNESS/lib.sh" "$RUN" "$REPO/.git/loop/active" "$WORK/np-used" 2>/dev/null)
if [ -n "$np_id" ] && [ "$np_id" != "$np_prev" ] && [ -f "$RUN/run-id.$np_prev" ] && [ -f "$WORK/np-used" ] && [ ! -e "$RUN/.run-id.lock.d" ]; then ok
else bad "without perl or flock a lock folder serves and is removed" "prev $np_prev now $np_id; $(ls "$RUN")"; fi

# Without perl, the flock command holds the lock (issue 146): a held lock is
# waited on and kept, and a free one is taken through flock, not a folder.
if command -v flock >/dev/null 2>&1; then
  no_perl() {
    bash -c '
      # shellcheck source=../lib.sh
      . "$1"
      AL_RUN_DIR=$2 AL_MARKER=$3 used=$4
      command() { case "${2-}" in perl) return 1 ;; esac; builtin command "$@"; }
      flock() { printf "%s\n" "$*" >> "$used"; builtin command flock "$@"; }
      mkdir() { case "$1" in *.lock.d) echo folder >> "$used" ;; esac; builtin command mkdir "$1"; }
      al_run_id' sh "$HARNESS/lib.sh" "$RUN" "$REPO/.git/loop/active" "$WORK/fl-used" 2>/dev/null
  }
  fl_prev=$(head -n 1 "$RUN/run-id")
  perl -MFcntl=:flock -e 'open(F, ">>", shift) or die; flock(F, LOCK_EX) or die; sleep 6' "$RUN/.run-id.lock" &
  holder=$!
  sleep 1
  echo "$RUN" > "$REPO/.git/loop/active"
  rm -f "$WORK/fl-used"
  t0=$(date +%s)
  fl_id=$(no_perl)
  t1=$(date +%s)
  if [ "$fl_id" = "$fl_prev" ] && [ "$(head -n 1 "$RUN/run-id")" = "$fl_prev" ] && [ $((t1 - t0)) -ge 2 ] && [ $((t1 - t0)) -le 5 ]; then ok
  else bad "without perl, a lock held through flock is waited on, not taken over" "prev $fl_prev now $fl_id; $((t1 - t0))s; $(cat "$WORK/fl-used" 2>/dev/null)"; fi
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  rm -f "$WORK/fl-used"
  fl_id=$(no_perl)
  if [ -n "$fl_id" ] && [ "$fl_id" != "$fl_prev" ] && [ -f "$RUN/run-id.$fl_prev" ] \
    && grep -q -- "$RUN/.run-id.lock" "$WORK/fl-used" 2>/dev/null && ! grep -qx folder "$WORK/fl-used"; then ok
  else bad "without perl the flock command takes the lock" "prev $fl_prev now $fl_id; $(cat "$WORK/fl-used" 2>/dev/null); $(ls -a "$RUN")"; fi
else
  echo "skip: no flock command, so the flock lock path isn't tested here"
fi

# The lock's name doesn't match the run-id.<old id> glob an export may use
# for earlier runs' ids, and a lock 0.15.36 left at run-id.lock is cleared,
# as is an empty run-id.lock.d an older version's folder lock (no perl, no
# flock) left when killed.
: > "$RUN/run-id.lock"
mkdir "$RUN/run-id.lock.d"
sleep 1
echo "$RUN" > "$REPO/.git/loop/active"
(cd "$REPO" && env -u AGENT_LOOP_RUN_EXPORT "$HARNESS/run-export.sh" --reason waiting >/dev/null 2>&1)
olds=""
for f in "$RUN"/run-id.*; do
  [ -e "$f" ] || continue
  o=${f##*/run-id.}
  case "$o" in goal-[0-9]*T[0-9]*Z-*) ;; *) olds="$olds $o" ;; esac
done
if [ -z "$olds" ] && [ -e "$RUN/.run-id.lock" ] && [ ! -e "$RUN/run-id.lock" ] && [ ! -e "$RUN/run-id.lock.d" ]; then ok
else bad "run-id.* names only earlier runs' ids; the lock is .run-id.lock" "$olds; $(ls -a "$RUN")"; fi

out=$("$HARNESS/run-export.sh" --bogus 2>&1); code=$?
if [ "$code" = 64 ]; then ok; else bad "run-export refuses an unknown argument (exit $code)" "$out"; fi

# --- orca-wait-changes.sh: waits for a change in Orca's change feed, then exits -------------------

OW="$HARNESS/../skills/agent-loop/trackers/orca-wait-changes.sh"
OC=$WORK/orca-curl
mkdir -p "$OC/bin"
# A fake curl: records each call's arguments, its config on stdin and its
# request body, then answers with resp.<n> (or the last one there is), the HTTP
# code in code.<n> (200 by default), or fails as curl does when fail.<n> exists.
cat > "$OC/bin/curl" <<'CURL'
#!/usr/bin/env bash
n=$(( $(cat "$OC/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$OC/n"
printf '%s\n' "$@" > "$OC/argv.$n"
cat > "$OC/config.$n"
while [ $# -gt 0 ]; do
  [ "$1" = --data-binary ] && printf '%s' "$2" > "$OC/req.$n.json"
  shift
done
# A failing curl still prints the -w trailer on stdout, as the real one does.
if [ -f "$OC/fail.$n" ]; then echo "curl: (7) Failed to connect" >&2; printf '\n000'; exit 7; fi
r=$n; while [ "$r" -gt 1 ] && [ ! -f "$OC/resp.$r" ]; do r=$((r - 1)); done
cat "$OC/resp.$r"
printf '\n%s' "$(cat "$OC/code.$n" 2>/dev/null || echo 200)"
CURL
chmod +x "$OC/bin/curl"
export OC
oc_calls() { rm -f "$OC"/n "$OC"/argv.* "$OC"/config.* "$OC"/req.* "$OC"/resp.* "$OC"/code.* "$OC"/fail.*; }
oc_reset() { oc_calls; rm -f "$WORK/orca.cursor"; }
saved_cursor() { head -n 1 "${1:-$WORK/orca.cursor}" 2>&1 | cut -d' ' -f1; }
# feed <n> <cursor> <events JSON> [hasMore] [missedEvents]
feed() {
  jq -cn --arg c "$2" --argjson e "$3" --argjson h "${4:-false}" --argjson m "${5:-false}" \
    '{data: {changes: {events: $e, cursor: $c, hasMore: $h, missedEvents: $m}}}' > "$OC/resp.$1"
}
ev() { jq -cn --arg c "$1" --arg e "$2" --arg d "${3:-}" '{cursor: $c, event: $e, occurredAt: "2026-12-19T01:00:00.000Z", taskId: null, projectId: "p1", decisionId: (if $d == "" then null else $d end), data: "{}"}'; }
# dev <cursor> <EVENT> <decision> <seconds> [author label]: an event about a
# decision at 01:00:<seconds>; a comment's data carries its author label.
dev() {
  jq -cn --arg c "$1" --arg e "$2" --arg d "$3" --arg s "$4" --arg l "${5:-}" \
    '{cursor: $c, event: $e, occurredAt: "2026-12-19T01:00:\($s).000Z", taskId: null, projectId: null, decisionId: $d,
      data: ({id: "x\($c)", decisionId: $d, authorLabel: (if $l == "" then null else $l end)} | tojson)}'
}
# orcaw <dir> [args...]: runs the script from <dir> with the fake curl, a token, no waiting.
orcaw() {
  local dir=$1
  shift
  (cd "$dir" && PATH="$OC/bin:$PATH" ORCA_TOKEN=tok.en-1 ORCA_URL=https://orca.example/ AGENT_LOOP_ORCA_INTERVAL=0 \
    AGENT_LOOP_ORCA_TIMEOUT="${OW_TIMEOUT:-60}" "$OW" "$@" 2>&1)
}
# seed <cursor> <args...>: a wait with these arguments saves <cursor>, then the calls are cleared.
seed() {
  local c=$1
  shift
  oc_reset; feed 1 "$c" '[]'
  OW_TIMEOUT=0 orcaw "$WORK" "$@" >/dev/null
  oc_calls
}
ocheck() { if [ "$1" = "$2" ] && printf '%s\n' "$3" | grep -qE "$4"; then ok; else bad "orca-wait-changes: $5 (exit $1, want $2)" "$3"; fi; }
export AGENT_LOOP_ORCA_CURSOR="$WORK/orca.cursor"

# A fresh wait takes Orca's current cursor first, then reports the change after it.
oc_reset; feed 1 10 '[]'; feed 2 12 "[$(ev 11 DECISION_CHANGED d1)]"
out=$(orcaw "$WORK" ws1 --decision d1 --event DECISION_CHANGED); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 12$' "a change after the first cursor ends the wait"
ocheck "$code" 0 "$out" '^event 11 DECISION_CHANGED 2026-12-19T01:00:00.000Z task - project p1 decision d1$' "prints one line per event"
if jq -e '.variables.after == null and .variables.w == "ws1" and .variables.decisionIds == ["d1"] and .variables.events == ["DECISION_CHANGED"] and .variables.taskIds == null and .variables.projectIds == null' "$OC/req.1.json" >/dev/null \
  && jq -e '.variables.after == "10"' "$OC/req.2.json" >/dev/null && grep -qx https://orca.example/graphql "$OC/argv.1"; then ok
else bad "orca-wait-changes: the first read has no cursor, the next passes the one it got, with the filters" "$(cat "$OC"/req.*.json)"; fi
if ! grep -q tok.en-1 "$OC/argv.1" && grep -qx 'header = "Authorization: Bearer tok.en-1"' "$OC/config.1"; then ok
else bad "orca-wait-changes: the token goes in the config on stdin, never in the arguments" "$(cat "$OC/argv.1" "$OC/config.1")"; fi
if [ "$(saved_cursor)" = 12 ]; then ok; else bad "orca-wait-changes: the newest cursor is saved" "$(cat "$WORK/orca.cursor" 2>&1)"; fi

# A saved cursor is read from, and every answer's cursor is saved, empty ones too.
seed 5 ws1 --task t1 --project p1; feed 1 7 '[]'
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --project p1 --task t1); code=$?
ocheck "$code" 3 "$out" '^orca ws1 no change after 0m at 7$' "the time runs out with no change"
if jq -e '.variables.after == "5" and .variables.taskIds == ["t1"] and .variables.projectIds == ["p1"] and .variables.events == null' "$OC/req.1.json" >/dev/null \
  && [ "$(saved_cursor)" = 7 ]; then ok
else bad "orca-wait-changes: carries on from the saved cursor, whatever the order of the arguments, and saves an empty answer's cursor" "$(cat "$OC/req.1.json" "$WORK/orca.cursor")"; fi

# A cursor saved for other filters, or another workspace, isn't used: it has
# moved past events those filters skipped.
for other in "ws1 --task t1 --project p1 --decision d9" "ws2 --task t1 --project p1" "ws1 --task t1 --project p1 --event TASK_CHANGED|--event DECISION_CHANGED" "ws1 --task t1 --project p1|--event TASK_CHANGED"; do
  # After a "|", what the saved wait also had.
  case "$other" in *"|"*) also=${other#*|}; other=${other%|*} ;; *) also="" ;; esac
  # shellcheck disable=SC2086 # split on purpose
  seed 5 ws1 --task t1 --project p1 $also; feed 1 30 '[]'
  # shellcheck disable=SC2086 # split on purpose
  out=$(OW_TIMEOUT=0 orcaw "$WORK" $other); code=$?
  if [ "$code" = 3 ] && jq -e '.variables.after == null' "$OC/req.1.json" >/dev/null && [ "$(saved_cursor)" = 30 ]; then ok
  else bad "orca-wait-changes: '$other' after '$also' starts from Orca's current cursor, not one saved for other filters (exit $code)" "$out; $(cat "$OC/req.1.json")"; fi
done

# The order of the IDs doesn't matter, in a cursor file of the current form or
# in one an earlier version wrote, which holds only the first line.
for form in current first-line; do
  seed 5 ws1 --decision d1 --decision d2 --decision d3; feed 1 7 '[]'
  if [ "$form" = first-line ]; then head -n 1 "$WORK/orca.cursor" > "$WORK/orca.cursor.1" && mv "$WORK/orca.cursor.1" "$WORK/orca.cursor"; fi
  out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --decision d3 --decision d1 --decision d2); code=$?
  if [ "$code" = 3 ] && jq -e '.variables.after == "5" and .variables.decisionIds == ["d3","d1","d2"]' "$OC/req.1.json" >/dev/null; then ok
  else bad "orca-wait-changes: IDs in another order carry on from the saved cursor ($form)" "$out; $(cat "$OC/req.1.json")"; fi
done

# A list that only shrinks keeps the cursor: whatever it matches, the larger
# list matched too. The file then holds the smaller list, so growing it again
# starts afresh.
for smaller in "--decision d2" "--task t1" "--decision d1 --decision d2 --event COMMENT_ADDED"; do
  seed 5 ws1 --decision d1 --decision d2 --task t1; feed 1 7 '[]'
  # shellcheck disable=SC2086 # split on purpose
  out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 $smaller); code=$?
  if [ "$code" = 3 ] && jq -e '.variables.after == "5"' "$OC/req.1.json" >/dev/null && [ "$(saved_cursor)" = 7 ]; then ok
  else bad "orca-wait-changes: '$smaller' is part of the saved list and carries on from its cursor (exit $code)" "$out; $(cat "$OC/req.1.json")"; fi
done
seed 5 ws1 --decision d1 --event DECISION_CHANGED --event COMMENT_ADDED; feed 1 7 '[]'
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --decision d1 --event COMMENT_ADDED); code=$?
if [ "$code" = 3 ] && jq -e '.variables.after == "5"' "$OC/req.1.json" >/dev/null; then ok
else bad "orca-wait-changes: fewer event types carry on from the saved cursor (exit $code)" "$out; $(cat "$OC/req.1.json")"; fi
oc_calls; feed 1 9 '[]'
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --decision d1 --event COMMENT_ADDED --event DECISION_CHANGED); code=$?
if [ "$code" = 3 ] && jq -e '.variables.after == null' "$OC/req.1.json" >/dev/null; then ok
else bad "orca-wait-changes: after a smaller list, the larger one starts afresh (exit $code)" "$out; $(cat "$OC/req.1.json")"; fi
seed 5 ws1 --decision d1 --decision d2; printf '5 0\nnot json\n' > "$WORK/orca.cursor"; feed 1 7 '[]'
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --decision d1); code=$?
if [ "$code" = 3 ] && jq -e '.variables.after == null' "$OC/req.1.json" >/dev/null; then ok
else bad "orca-wait-changes: a cursor file it can't read starts afresh (exit $code)" "$out; $(cat "$OC/req.1.json")"; fi

# hasMore reads on at once and reports every event.
seed 5 ws1 --decision d1 --decision d2; feed 1 8 "[$(ev 6 COMMENT_ADDED d1),$(ev 8 DECISION_CHANGED d1)]" true; feed 2 9 "[$(ev 9 DECISION_CHANGED d2)]"
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --decision d1 --decision d2); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 3 at 9$' "hasMore reads on before it reports"
if [ "$(printf '%s\n' "$out" | grep -c '^event ')" = 3 ] && jq -e '.variables.after == "8"' "$OC/req.2.json" >/dev/null; then ok
else bad "orca-wait-changes: every page's events are printed, the next page after the last cursor" "$out"; fi

# --ignore-author-label skips those comments and the changed event each one
# recorded just before it, at the same time, and waits on past them.
LOOPC="$(dev 11 DECISION_CHANGED d1 05),$(dev 12 COMMENT_ADDED d1 05 '[loop]')"
oc_reset; feed 1 10 '[]'; feed 2 12 "[$LOOPC]"; feed 3 14 "[$(dev 13 DECISION_CHANGED d1 09),$(dev 14 COMMENT_ADDED d1 09)]"
out=$(orcaw "$WORK" ws1 --decision d1 --ignore-author-label '[loop]'); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 2 at 14$' "the loop's own comment doesn't end the wait; the next one does"
if ! printf '%s\n' "$out" | grep -qE '^event 1[12] ' && printf '%s\n' "$out" | grep -q '^event 14 COMMENT_ADDED' \
  && jq -e '.variables.after == "12"' "$OC/req.3.json" >/dev/null && [ "$(saved_cursor)" = 14 ]; then ok
else bad "orca-wait-changes: the skipped events aren't printed, and the next read is after them" "$out"; fi
oc_reset; feed 1 10 '[]'; feed 2 12 "[$(dev 11 DECISION_CHANGED d1 04),$(dev 12 COMMENT_ADDED d1 05 '[loop]')]"
out=$(orcaw "$WORK" ws1 --decision d1 --ignore-author-label '[loop]'); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 12$' "a change the comment didn't record still ends the wait"
ocheck "$code" 0 "$out" '^event 11 DECISION_CHANGED ' "it prints the change, not the comment"
oc_reset; feed 1 10 '[]'; feed 2 13 "[$(dev 11 DECISION_CHANGED d2 05),$(dev 12 DECISION_CHANGED d1 05),$(dev 13 COMMENT_ADDED d1 05 '[human]')]"
out=$(orcaw "$WORK" ws1 --decision d1 --decision d2 --ignore-author-label '[loop]'); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 3 at 13$' "another author's comment ends the wait"
# A comment whose data is JSON but not an object has no author label to
# match: it is printed, never dropped.
for data in '"x"' '[1]' '1'; do
  oc_reset; feed 1 10 '[]'
  feed 2 11 "[$(dev 11 COMMENT_ADDED d1 05 | jq -c --arg d "$data" '.data = $d')]"
  out=$(orcaw "$WORK" ws1 --decision d1 --ignore-author-label '[loop]'); code=$?
  ocheck "$code" 0 "$out" '^event 11 COMMENT_ADDED ' "a comment with data $data is printed"
done
oc_reset; feed 1 10 '[]'; feed 2 12 "[$LOOPC]"
out=$(orcaw "$WORK" ws1 --decision d1); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 2 at 12$' "without --ignore-author-label, the loop's comment ends the wait"
seed 10 ws1 --decision d1; feed 1 12 "[$LOOPC]"
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 --decision d1 --ignore-author-label '[loop]'); code=$?
ocheck "$code" 3 "$out" '^orca ws1 no change after 0m at 12$' "only skipped comments: the time runs out"
if [ "$(saved_cursor)" = 12 ]; then ok; else bad "orca-wait-changes: the skipped comments' cursor is saved" "$(cat "$WORK/orca.cursor")"; fi
oc_reset; feed 1 10 '[]'; feed 2 12 "[$LOOPC]" false true
out=$(orcaw "$WORK" ws1 --decision d1 --ignore-author-label '[loop]'); code=$?
ocheck "$code" 1 "$out" '^orca ws1 missed events at 12$' "missed events still exit 1 with only skipped comments"

# --ignore-write skips the changed event the caller's own write recorded, found
# by its item and the updatedAt the write's reply gave (issue 187).
# udev <cursor> <EVENT> <decision> <seconds> <updatedAt>: a decision changed at
# 01:00:<seconds>, its data carrying its updatedAt.
udev() {
  jq -cn --arg c "$1" --arg e "$2" --arg d "$3" --arg s "$4" --arg u "$5" \
    '{cursor: $c, event: $e, occurredAt: "2026-12-19T01:00:\($s).000Z", taskId: null, projectId: null, decisionId: $d,
      data: ({id: $d, status: "OPEN", updatedAt: $u} | tojson)}'
}
# tev <cursor> <EVENT> <task> <seconds> [updatedAt] [author label]: an event
# about a task in project p1; a TASK_CHANGED's data carries the task's
# updatedAt, a comment's its author label.
tev() {
  jq -cn --arg c "$1" --arg e "$2" --arg t "$3" --arg s "$4" --arg u "${5:-}" --arg l "${6:-}" \
    '{cursor: $c, event: $e, occurredAt: "2026-12-19T01:00:\($s).000Z", taskId: $t,
      projectId: (if $e == "TASK_CHANGED" then "p1" else null end), decisionId: null,
      data: (if $e == "COMMENT_ADDED" then {id: "x\($c)", taskId: $t, authorLabel: (if $l == "" then null else $l end)}
        else {id: $t, projectId: "p1", status: "TODO", updatedAt: $u} end | tojson)}'
}
T1=2026-12-19T01:00:06.123Z
T2=2026-12-19T01:00:20.456Z
DREC=(--decision d1 --event DECISION_CHANGED --event COMMENT_ADDED --ignore-author-label '[loop]')
# 1. The reopen after an Asked back: note: the note is skipped by its label,
# the reopen by its updatedAt, and the decider's answer after it ends the wait.
seed 10 ws1 "${DREC[@]}"
feed 1 13 "[$(dev 11 DECISION_CHANGED d1 05),$(dev 12 COMMENT_ADDED d1 05 '[loop]'),$(udev 13 DECISION_CHANGED d1 06 "$T1")]"
feed 2 14 "[$(udev 14 DECISION_CHANGED d1 20 "$T2")]"
out=$(orcaw "$WORK" ws1 "${DREC[@]}" --ignore-write "d1@$T1"); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 14$' "the loop's reopen doesn't end the wait; the answer after it does"
if printf '%s\n' "$out" | grep -q '^event 14 DECISION_CHANGED' && ! printf '%s\n' "$out" | grep -qE '^event 1[123] ' \
  && jq -e '.variables.after == "13"' "$OC/req.2.json" >/dev/null; then ok
else bad "orca-wait-changes: the reopen is skipped and the next read is after it" "$out"; fi
# Without --ignore-write the reopen still ends the wait, as before.
seed 10 ws1 "${DREC[@]}"; feed 1 13 "[$(udev 13 DECISION_CHANGED d1 06 "$T1")]"
out=$(orcaw "$WORK" ws1 "${DREC[@]}"); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 13$' "without --ignore-write, the loop's reopen ends the wait"
# 2. An edit of the background (update_decision): skipped; a later comment by
# the decider records a DECISION_CHANGED that moves nothing, so it carries the
# loop's updatedAt and is skipped, and the comment itself ends the wait.
seed 10 ws1 "${DREC[@]}"
feed 1 11 "[$(udev 11 DECISION_CHANGED d1 06 "$T1")]"
feed 2 13 "[$(udev 12 DECISION_CHANGED d1 20 "$T1"),$(dev 13 COMMENT_ADDED d1 20 '[human]')]"
out=$(orcaw "$WORK" ws1 "${DREC[@]}" --ignore-write "d1@$T1"); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 13$' "the loop's edit doesn't end the wait; the decider's comment does"
ocheck "$code" 0 "$out" '^event 13 COMMENT_ADDED ' "it prints the comment"
# The same updatedAt on another decision, or on a task, is someone else's write.
seed 10 ws1 --decision d1 --decision d2; feed 1 11 "[$(udev 11 DECISION_CHANGED d2 06 "$T1")]"
out=$(orcaw "$WORK" ws1 --decision d1 --decision d2 --ignore-write "d1@$T1"); code=$?
ocheck "$code" 0 "$out" '^event 11 DECISION_CHANGED .* decision d2$' "--ignore-write skips only its own item's change"
seed 10 ws1 --task t1; feed 1 12 "[$(tev 11 TASK_CHANGED t2 06 "$T1"),$(tev 12 COMMENT_ADDED t1 06 | jq -c --arg u "$T1" '.data |= (fromjson | .updatedAt = $u | tojson)')]"
out=$(orcaw "$WORK" ws1 --task t1 --ignore-write "t1@$T1"); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 2 at 12$' "another task's change, and a comment, are never skipped by --ignore-write"
# Only skipped writes: the time runs out, and the cursor is saved past them.
seed 10 ws1 "${DREC[@]}"; feed 1 11 "[$(udev 11 DECISION_CHANGED d1 06 "$T1")]"
out=$(OW_TIMEOUT=0 orcaw "$WORK" ws1 "${DREC[@]}" --ignore-write "d1@$T1" --ignore-write "d1@$T2"); code=$?
ocheck "$code" 3 "$out" '^orca ws1 no change after 0m at 11$' "only the loop's own writes: the time runs out"
if [ "$(saved_cursor)" = 11 ]; then ok; else bad "orca-wait-changes: the skipped writes' cursor is saved" "$(cat "$WORK/orca.cursor")"; fi
# 3. A follow-up on a decision task: the [loop] comment, with the TASK_CHANGED
# it records, is skipped by its label now that the wait watches COMMENT_ADDED,
# and setting the task back to TODO by its updatedAt. The decider's next
# change ends the wait.
DTASK=(--task t1 --event TASK_CHANGED --event COMMENT_ADDED --ignore-author-label '[loop]')
seed 10 ws1 "${DTASK[@]}"
feed 1 13 "[$(tev 11 TASK_CHANGED t1 05 2026-12-19T00:59:00.000Z),$(tev 12 COMMENT_ADDED t1 05 '' '[loop]'),$(tev 13 TASK_CHANGED t1 06 "$T1")]"
feed 2 14 "[$(tev 14 TASK_CHANGED t1 20 "$T2")]"
out=$(orcaw "$WORK" ws1 "${DTASK[@]}" --ignore-write "t1@$T1"); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 14$' "the loop's follow-up on a decision task doesn't end the wait; the decider's change does"
if printf '%s\n' "$out" | grep -q '^event 14 TASK_CHANGED' && ! printf '%s\n' "$out" | grep -qE '^event 1[123] '; then ok
else bad "orca-wait-changes: the follow-up's comment and status change aren't printed" "$out"; fi
# Watching TASK_CHANGED alone, the guide's old command, the loop's comment
# still ended the wait: its TASK_CHANGED came without the comment to pair it.
seed 10 ws1 --task t1 --event TASK_CHANGED; feed 1 11 "[$(tev 11 TASK_CHANGED t1 05 2026-12-19T00:59:00.000Z)]"
out=$(orcaw "$WORK" ws1 --task t1 --event TASK_CHANGED --ignore-author-label '[loop]'); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 11$' "with TASK_CHANGED alone, the comment's change can't be paired"
# A data that isn't JSON, or has no updatedAt, is printed.
for data in 'not json' '{"id":"d1"}'; do
  seed 10 ws1 --decision d1; feed 1 11 "[$(udev 11 DECISION_CHANGED d1 06 "$T1" | jq -c --arg d "$data" '.data = $d')]"
  out=$(orcaw "$WORK" ws1 --decision d1 --ignore-write "d1@$T1"); code=$?
  ocheck "$code" 0 "$out" '^event 11 DECISION_CHANGED ' "a change with data '$data' is printed"
done

# A wait that ends between two reads saves no cursor past events it read and
# didn't print, so a stopped wait loses nothing.
seed 5 ws1 --decision d1; feed 1 8 "[$(ev 6 DECISION_CHANGED d1)]" true; touch "$OC/fail.2" "$OC/fail.3" "$OC/fail.4"
out=$(orcaw "$WORK" ws1 --decision d1); code=$?
if [ "$code" = 2 ] && [ "$(saved_cursor)" = 5 ]; then ok
else bad "orca-wait-changes: the cursor stays before events read and not printed (exit $code)" "$out; $(cat "$WORK/orca.cursor")"; fi

# Missed events: the items need reading again.
seed 5 ws1 --decision d1; feed 1 40 "[$(ev 39 DECISION_CHANGED d1)]" false true
out=$(orcaw "$WORK" ws1 --decision d1); code=$?
ocheck "$code" 1 "$out" '^orca ws1 missed events at 40$' "missed events exit 1 even with a change"

# A saved cursor Orca refuses starts again from the current one, and says so.
seed 99 ws1 --decision d1
echo '{"errors":[{"message":"after isn'"'"'t a cursor from this workspace'"'"'s change feed","extensions":{"code":"BAD_USER_INPUT"}}],"data":null}' > "$OC/resp.1"; feed 2 3 '[]'
out=$(orcaw "$WORK" ws1 --decision d1); code=$?
ocheck "$code" 1 "$out" '^orca ws1 cursor reset at 3$' "a refused cursor is replaced and the items read again"
if [ "$(saved_cursor)" = 3 ] && jq -e '.variables.after == null' "$OC/req.2.json" >/dev/null; then ok; else bad "orca-wait-changes: the reset reads without a cursor and saves the new one" "$(cat "$WORK/orca.cursor")"; fi

# Orca refusing the sign-in, or an ID, ends the wait at once.
oc_reset; echo '{"errors":[{"message":"Not authenticated","extensions":{"code":"UNAUTHENTICATED"}}],"data":null}' > "$OC/resp.1"
out=$(orcaw "$WORK" ws1 --decision d1); code=$?
ocheck "$code" 2 "$out" "couldn't read the change feed of workspace ws1: HTTP 200: Not authenticated" "a refused sign-in exits 2"
if [ "$(cat "$OC/n")" = 1 ]; then ok; else bad "orca-wait-changes: a refused sign-in isn't tried again" "$(cat "$OC/n")"; fi
oc_reset; echo '{"errors":[{"message":"No task ORCA-4 in this workspace","extensions":{"code":"BAD_USER_INPUT"}}],"data":null}' > "$OC/resp.1"
out=$(orcaw "$WORK" ws1 --task ORCA-4); code=$?
if [ "$code" = 2 ] && [ "$(cat "$OC/n")" = 1 ]; then ok; else bad "orca-wait-changes: an ID Orca refuses exits 2 at once, with no cursor to reset (exit $code)" "$out"; fi

# A failed read is tried again; three in a row end the wait.
oc_reset; touch "$OC/fail.1"; echo 'Bad Gateway' > "$OC/resp.2"; echo 502 > "$OC/code.2"; feed 3 4 '[]'; feed 4 6 "[$(ev 5 TASK_CHANGED)]"
out=$(orcaw "$WORK" ws1 --project p1); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 6$' "two failed reads are tried again"
oc_reset; touch "$OC/fail.1" "$OC/fail.2" "$OC/fail.3"; feed 1 1 '[]'
out=$(orcaw "$WORK" ws1 --project p1); code=$?
ocheck "$code" 2 "$out" "couldn't read the change feed of workspace ws1: curl: \(7\)" "three failed reads exit 2"

# In a loop run, the cursor lives in the run folder and the end is logged.
oc_reset; rm -f "$RUN/orca-changes.cursor"; feed 1 20 '[]'; feed 2 21 "[$(ev 21 DECISION_CHANGED d1)]"
out=$(AGENT_LOOP_ORCA_CURSOR='' orcaw "$REPO" ws1 --decision d1); code=$?
ocheck "$code" 0 "$out" '^orca ws1 changed 1 at 21$' "a change ends the wait in a run"
if [ "$(saved_cursor "$RUN/orca-changes.cursor")" = 21 ] && tail -n 1 "$RUN/events.jsonl" | jq -e '.event == "orca_wait" and .result == "orca ws1 changed 1 at 21"' >/dev/null; then ok
else bad "orca-wait-changes: the run folder holds the cursor and the event log the end" "$(ls "$RUN"; tail -n 1 "$RUN/events.jsonl")"; fi
hook 0 "running the Orca wait in a run" "$(bash_in "$OW ws1 --decision d1 --event DECISION_CHANGED --event COMMENT_ADDED --ignore-author-label '[loop]'")"

# Usage errors.
for args in "" "--decision d1" "ws1" "ws1 --decision" "ws1 --decision d1 --event decision_changed" "ws1 --bogus x" \
  "ws1 --decision d1 --ignore-write d1" "ws1 --decision d1 --ignore-write @2026-12-19T01:00:06.123Z" \
  "ws1 --decision d1 --ignore-write d1@" "ws1 --decision d1 --ignore-write d1@a@b" "ws1 --decision d1 --ignore-write d1@yesterday"; do
  # shellcheck disable=SC2086 # split on purpose
  out=$(orcaw "$WORK" $args); code=$?
  if [ "$code" = 64 ]; then ok; else bad "orca-wait-changes: '$args' is a usage error (exit $code)" "$out"; fi
done
out=$(cd "$WORK" && PATH="$OC/bin:$PATH" ORCA_TOKEN=t AGENT_LOOP_ORCA_INTERVAL=1m "$OW" ws1 --decision d1 2>&1); code=$?
if [ "$code" = 64 ]; then ok; else bad "orca-wait-changes: a non-numeric interval is refused (exit $code)" "$out"; fi
out=$(cd "$WORK" && PATH="$OC/bin:$PATH" env -u ORCA_TOKEN "$OW" ws1 --decision d1 2>&1); code=$?
if [ "$code" = 2 ] && printf '%s' "$out" | grep -q ORCA_TOKEN; then ok; else bad "orca-wait-changes: no token exits 2 (exit $code)" "$out"; fi
oc_reset; out=$(cd "$WORK" && PATH="$OC/bin:$PATH" ORCA_TOKEN='a"b' "$OW" ws1 --decision d1 2>&1); code=$?
if [ "$code" = 2 ] && [ ! -f "$OC/n" ]; then ok; else bad "orca-wait-changes: a token that would break curl's config is refused before any read (exit $code)" "$out"; fi
unset AGENT_LOOP_ORCA_CURSOR

# --- context-report: the parent hears when it passes the context limit ---------

CT=$WORK/transcript.jsonl
usage_line() {
  jq -cn --argjson n "$1" --argjson side "${2:-false}" \
    '{type:"assistant", isSidechain:$side, message:{usage:{input_tokens:0, cache_creation_input_tokens:1000, cache_read_input_tokens:($n - 1000)}}}'
}
report() {
  jq -cn --arg d "${1:-$REPO}" --arg t "$CT" --arg a "${2:-}" \
    '{hook_event_name:"PostToolUse", tool_name:"Bash", cwd:$d, session_id:"s1", transcript_path:$t} + (if $a != "" then {agent_id:$a} else {} end)' \
    | env -u AGENT_LOOP_RUN_DIR "$HARNESS/context-report.sh" 2>&1
}
says() { # <description> <size k, or "" for silence> [cwd] [agent_id]
  local out code
  out=$(report "${3:-}" "${4:-}"); code=$?
  if [ -z "$2" ]; then
    if [ "$code" = 0 ] && [ -z "$out" ]; then ok; else bad "context-report: $1 (exit $code)" "$out"; fi
  elif [ "$code" = 0 ] && printf '%s' "$out" | jq -e --arg s "is $2 tokens" '.hookSpecificOutput.additionalContext | contains($s)' >/dev/null 2>&1; then ok
  else bad "context-report: $1 (exit $code)" "$out"; fi
}

usage_line 240000 > "$CT"
says "under the default limit" ""
usage_line 260000 > "$CT"
says "a subagent is not told" "" "$REPO" agent-1
says "no loop run" "" "$WORK/plain"
says "past the default limit" 260k
says "not again at the same size" ""
usage_line 280000 > "$CT"
says "again 25k later" 280k
rm -f "$RUN/work/context-s1"
{ usage_line 100000; usage_line 900000 true; echo 'not json'; } > "$CT"
says "a sidechain entry and a broken line are ignored" ""
cp "$RUN/GOAL.md" "$WORK/goal.bak"
printf -- '- Parent context limit: 100k tokens [answered]\n' >> "$RUN/GOAL.md"
usage_line 140000 > "$CT"
says "a limit under 150k is read as 150k" ""
usage_line 160000 > "$CT"
says "the goal's own limit" 160k
cp "$WORK/goal.bak" "$RUN/GOAL.md"
rm -f "$CT" "$RUN/work/context-s1"
says "no transcript" ""

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
