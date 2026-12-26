## Before and after

Before: `G=gh; $G pr merge 3 --auto`, `$(echo gh) secret set FOO -b x` and `$(echo gh) api -X PUT repos/o/r/contents/a.txt ... -f branch=main` exit 0 for `author`: the hook found gh only as a literal word, so none of gh's checks ran.

After: each is refused with gh's own reason (auto-merge, secrets, write to main), plus a line saying the built word was read as gh. Closes #216.

## How

A command word the shell builds that may make gh is checked again as gh. "May be gh" means the word's fixed end, after its last expansion, is empty, `h`, `gh` or `/gh` (`$G`, `$(echo gh)`, backticks, `${G:-gh}`, `"$D/gh"`, `{gh,}`, `g?`). This covers the scan's words, segments from `$( )`, eval and trap strings, functions, and heredocs fed to a shell. Where the same command sets the variable (`G='gh pr'`), its value is used. A second built word after a built gh (`$G $A ...`) is refused, since it can be any gh command. `${X@P}` and `PS4` with `set -x` count as running built text beside a contents write (`PS4=$'${ \x65val "$Y"; }'; set -x; <write>` got through on main).

A path to a file that can't be gh no longer counts as a built command word beside a contents write (`"$ROOT/x.sh"`, `./scripts/*.sh`), unless an expansion in it splits at spaces. A heredoc to `cat` counts as data only when nothing pipes it or writes a file and no word names a shell. agent-loop 0.15.71.

## Screenshots and recordings

Nothing a person sees changes.

## Evidence

- **Each form in the issue is refused:** `plugins/agent-loop/harness/tests/run.sh`, "Issue 216" block, Full suite on 3f77857: 2072 passed, 0 failed.
- **Ordinary commands pass:** `timeout 600 npm test >"$LOG" 2>&1`, `nohup npm run dev > "$LOG" 2>&1 &`, `sudo cp "$a" "$b"`, `shellcheck $FILES`, `make $T`, `docker run $IMG`, `trap 'cleanup $D' EXIT`, `exec >"$LOG" 2>&1`, `type $X` and a `cat <<EOF > notes.txt` with `$HOME` in it, alone and beside a contents write (`hook 0`).
- **Quoted forms pass too:** `"$EDITOR" file`, `"$PYTHON" script.py`, `"$SHELL" -c ...`, `"$H/review-verdict.sh" "$PR"`, `for f in tests/*.sh; do "$f"; done` and `"$(echo gh)" pr view 3` (`hook 0` cases in the same block). Unquoted forms pass too when neither the word nor a value the command gives it names a guarded gh group (`$PYTHON -m pytest`, `$MAKE -j4`, `"${cmd[@]}"`, text-only heredocs), and quoted command words with built arguments pass (`"$PYTHON" x.py "$f"`): "PR 221 review, round 3" block.
- `git ls-files -z '*.sh' evals/lib/gh | xargs -0 shellcheck -x` with ShellCheck 0.11 (CI's): no output. `evals/run.sh`: all suites passed. `scripts/validate.sh` and `check-versions.sh` agree.

## Not verified

- Not run under bash 3.2.
- Built gh words that still get past the hook are follow-ups, per decision 0054: #234, #235, #236 and #237. Over-refusals still left: #238.
- Hook time for the 300-line unquoted heredoc case at the top of the stack: about 28 s on a loaded host, under the 40 s limit.
- Over-refusals kept on purpose: `$EDITOR notes.md; <write>` (`$EDITOR` could hold `eval`, a rule main already has), `"$P" "$f"` (could be gh plus any subcommand) and `"$NPM" run $S` (`run` is a guarded gh group, #238).

## Review round 1

Fixed in ae97bbf, all 4 blocking findings:
- A built word that may be gh and splits (unquoted expansion, `"$@"`, `"${a[@]}"`, brace, pattern) is refused unless the command sets its value as plain text, since it may carry gh's command group and subcommand (`G=$(echo gh secret); $G set ...`, arrays, `G+=`, `read G`).
- Built words are read as gh after wrappers (env, nohup, timeout, xargs, exec, sudo, nice and others) and first in a shell's `-c` string. gh after xargs with less than a command group and subcommand is refused, literal or built (literal `xargs gh secret` passed on main).
- `$@` may be gh.
- A heredoc is data only for a plain `cat` that neither pipes nor writes a file, in a command that names no shell.

## Review round 2

The owner chose to narrow this PR rather than close each new route (8b881bc):
- Fixed: after a wrapper, only the wrapped command's own word is a command word, and a redirect target never is, so `timeout`, `nohup` and `sudo` with quoted arguments or `"$LOG"` redirects pass again.
- Removed: 4538d06's rule that refused a built word that splits as an argument of almost any command. It refused `shellcheck $FILES`, `make $T` and similar. Its cases are #237.
- Moved to follow-ups: values bash changes after the command sets them (#234), a heredoc written to a file by an enclosing redirect (#235), `xargs -I% gh %` (#236, also on main).

## Review round 3

Fixed in 7589350:
- A built command word that splits is read as gh with its next words and with any guarded gh group its own text or value names, instead of being refused outright, so `$PYTHON -m pytest` and similar pass.
- Only the word right after a built gh word counts as its command group, so `"$PYTHON" x.py "$f"` passes.
- The token guidance also names Dependabot secrets, Codespaces secrets and Environments.

## Rules, decisions and follow-ups

- Decision 0054: the hard stops read a gh command word the shell builds best-effort, and the guard for secrets and admin settings is the token's permissions.
- The agent-loop README setup, LOOP.md intake and GOAL.template.md now ask for a token with "Secrets" and "Environments" at most Read, "Dependabot secrets" and "Codespaces secrets" no access, and "Administration" no access or Read. The guidance didn't ask for that before; a classic `repo` token or an admin's token can still set secrets or change settings.
- README rule 1 and LOOP.md's hard-stop list describe the narrowed check.
- Follow-ups: #234, #235, #236, #237, #238.

## Merge order

One linear stack (rebased, no merge commits). Merge from the bottom: #221 > #222 > #223 > #224. Targets main, so merging it closes issue #216.


---
_Generated by [Claude Code](https://claude.ai/code)_
