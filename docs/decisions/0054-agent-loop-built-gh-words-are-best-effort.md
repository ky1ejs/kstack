# 0054: the hard stops read a gh command word the shell builds best-effort

Date: 2026-12-24

## Context

Issue 216 found that `harness/hard-stops.sh` saw `gh` only as a literal word, so a command word the shell builds hid the call from every `gh` check. Four forms got through for `author`: `$(echo gh) api -X PUT .../contents/a.txt ... -f branch=main`, `G=gh; $G api ...` to main, `G=gh; $G pr merge 3 --auto` and `$(echo gh) secret set FOO -b x`. The last one lands only if the token can write secrets.

PR 221 refuses those four. Each cold review round then found more ways for the shell to build a `gh` word that reaches `gh secret set`, and each fix refused ordinary commands too:

- Round 1 found four: a built word that splits (`G=$(echo gh secret); $G set FOO`), a built word after a wrapper (`env`, `nohup`, `timeout`, `xargs`, `exec -a`, `sudo`) or first in a `bash -c` string, `$@`, and heredocs that run (`$S <<'EOF'`, `tee x.sh <<'EOF'`, `awk '{system($0)}' <<'EOF'`). The fixes are tested.
- A later commit refused a built word that splits as an argument of any command but a short list that never runs one (`parallel $G set ::: FOO`, `ssh host $G set FOO`). It also refused `shellcheck $FILES`, `make $T`, `docker run $IMG`, `python3 x.py $A` and `trap 'cleanup $D' EXIT`.
- Round 2 found the wrapper fix reading every later word as a command word, so `timeout 600 npm test >"$LOG" 2>&1`, `nohup npm run dev > "$LOG" 2>&1 &` and `sudo cp "$a" "$b"` were refused, though main passes them. It also found three more ways around the check: a value bash changes after the command sets it (`IFS`, a nameref, `eval`, `${H:=...}`, an element assignment, `source`, a pattern), a `cat` heredoc written to a file by an enclosing group, subshell, function call or `exec` descriptor, and `xargs -I% gh % set`.

`hard-stops.sh` is a text matcher, not a sandbox (`AGENTS.md`). It can't follow every way bash builds a word without refusing commands the loop runs all the time.

## Choice

- The hard stops refuse the forms issue 216 lists and the variants round 1 pinned with tests: a built command word that may be `gh` (`$G`, `$(echo gh)`, backticks, `${G:-gh}`, `"$D/gh"`, `{gh,}`, `g?`, `$@`), with a value the command sets to a `gh` command read in its place. Such a word that splits and whose value the command doesn't set as plain text is read as `gh` with its next words, and with each guarded `gh` command group that its own text or a value the command gives it names (`G=$(echo gh secret); $G set FOO`, `a=(gh secret); "${a[@]}" set FOO`), so one that names none passes (`$PYTHON -m pytest`). Read as `gh`, the word right after it is `gh`'s command group: a built word there is refused, unless it stands in double quotes and its fixed end holds a `/` or `.`, so it names a file (`"$NODE" "$SCRIPT_DIR/build.js"`). So is a built subcommand after a guarded group (`$G pr $X`), while `"$PYTHON" x.py "$f"` passes. Such a word is read the same way as the command a wrapper runs or first in a `bash -c` string. A `$( )` or backticks that build a command word inside a `bash -c`, `eval` or `trap` string are refused, since the hook can't read the words they make or the words after them. A `${X@P}` prompt string, or a `PS4` that isn't plain text, beside a contents write is refused too. The lines of a heredoc a shell runs are read as commands, a `cat` heredoc's only where it counts as code (below). A built word anywhere else is read as `gh` only for the command group its next words name, and only when its command may run its arguments (a wrapper, a shell, a built command word, `find`, `parallel`, `ssh`, `su`, `script`, `flock`, `git`) or the command shows `gh` for the word: `find . -exec $G secret set {} +` and `G=gh; strace $G secret set FOO` are refused, `echo $X pr merge 3` passes.
- A built command word is not read as `gh` when the command starts with plain statements (assignments, `cd`, `set`, each ended by `;` or a newline) that set its variable to a plain word that isn't `gh`, or, right after them, loops over such words and paths with an extension, nothing else there could set it, and the command names no shell, and runs no file by its path and no command word from a variable it doesn't set that way (`P=x; cat <<'E' | bash`, `./x.sh`), since that may read text where the variable isn't set: `P=python3; "$P" "$f"` and `for f in tests/*.sh; do "$f" "$TMP"; done` pass. An assignment in a `( )`, a pipe, a function, an `if` or an `&&` or `||` list may never take effect, so it doesn't count, and neither does one to a name bash sets by itself (`REPLY`, `OPTARG`, `_`).
- After a wrapper, the command word is the first word that isn't the wrapper's own option, option value, leading operand or NAME=value word. A redirect's target is never a command word. `command -v` and `-V` run none.
- An argument the shell builds isn't read as a command line. A `cat` heredoc counts as code when that `cat` pipes, when it writes a file in a command that also names a shell, `.`, `source`, `eval` or `xargs`, or runs a file by a path as its command word (`./x.sh`, not after a wrapper), when a shell reads it through a process substitution (`. <(cat <<'EOF' ...)`, `bash < <(cat <<'EOF' ...)`), when the command may run another `cat` (`PATH=...`, a `cat` function), or when its `$(cat ...)` is the string right after a shell's `-c`, alone or last in a cluster (`-ec`, not `-ce`), or an argument of `eval` with no `;`, `&` or `|` in the ones before it. In a command that holds a process substitution anywhere, a `$(cat ...)` not given to `gh`, `git commit` or `git tag` counts as code too. The built-word checks and the rule for `gh` after `xargs` skip the text any other `cat` heredoc prints, even one a shell then runs ("Known gaps"), so a PR body, PR comment or commit message from `"$(cat <<'EOF' ...)"` that quotes such a command passes.
- Every other way the shell can build a `gh` word is a non-blocking follow-up, not a blocker for the PR that finds it. That covers an argument a command runs as a command line, a value bash changes after the command sets it, a heredoc written to a file by an enclosing redirect, and an `xargs` placeholder in gh's words.
- The guard for secrets and repo administration settings is the token's permissions: "Secrets", "Dependabot secrets", "Codespaces secrets" and "Environments" (environment secrets) at most Read, and "Administration" no access or Read, on a fine-grained token or a GitHub App. The agent-loop README's setup and `LOOP.md`'s intake say so. Intake can read a classic token's scopes and says when one can write secrets or settings.

## Reason

- **The repo host's rules guard main, and the token guards secrets and settings.** A built `gh` word that writes to main, merges or enables auto-merge still meets the ruleset on main. A secret write or a settings change has no host rule in its way, so only the token stops it there.
- **Each extra rule cost the loop ordinary commands.** Refusing an argument that may run as a command meant refusing nearly every command with an unquoted variable. The loop runs commands like `timeout 600 npm test >"$LOG" 2>&1` many times a run, and a refusal stops it to ask the human.
- **A text matcher can't keep up with bash here.** Round 2's seven value changes and four file paths each need their own rule, and each new rule can refuse more ordinary commands. They go to issues, where each can be weighed against what it refuses.

## Trade-offs

- **The token guard holds only where the token is set up that way.** The setup guidance asks for it, but nothing enforces it. A classic token's `repo` scope can set secrets, and a classic token of a repo admin or owner can change settings and rulesets. With one of those, the hard stops are the only check on those writes, and this record makes them best-effort.
- Some built `gh` words still get past the hook, such as `G=$(echo gh secret); parallel $G set ::: FOO` and `{ cat <<'EOF' ... } > x.sh; ./x.sh`. "Known gaps" lists them.
- A built command word followed by a second built word is still refused without `gh` in it (`"$P" "$f"` with `P` set earlier, or `cd x && P=python3 && "$P" "$f"`), unless the second is a quoted path, and so is one followed by a guarded `gh` command group and a built word (`"$NPM" run $S`, `"$DOCKER" run $IMG`). The refusal says to write the command word out, or to start the command by setting its variable to a plain word.
- A literal `gh` command on a line of a message body (`gh pr merge 3 --auto` in `--body "$(cat <<'EOF' ...)"`) is still read as a command, as on main, and so is one in a `--body-file -` heredoc.
- A built command word that splits passes when neither its text nor a value the command shows for it names a guarded `gh` command group, even where its value comes from outside the command: `G=gh; read G; $G set FOO`, `eval '$X set FOO'` or `$X set FOO` with `X` set earlier. So does one among the arguments of a command not listed above, when nothing in the command shows `gh` for it: `strace $G secret set FOO` with `G` set earlier, or read from a heredoc.

## Known gaps

Each example passes the hook for an author (checked 2026-12-26). `...` in a heredoc stands for `G=gh; $G secret set FOO -b x` on its own line and the closing `EOF`; with a literal `gh secret set FOO -b x` there instead, the heredoc examples are refused. The last three hide something other than a built `gh` word.

- **A value bash changes after the command sets it** (`eval`, `IFS`, a nameref, `${H:=...}`, an element assignment, `source`, a pattern): `G=gh; eval G=\'gh secret\'; $G set FOO -b x`
- **A `cat` heredoc sent on by what encloses it** (a group, subshell or function with a redirect or a pipe, or a descriptor `exec` opened): `{ cat <<'EOF' ... } > x.sh; ./x.sh`, `{ cat <<'EOF' ... } | bash`
- **A `cat` heredoc a shell gets as a here-string, through a variable or as a `trap` string:** `bash <<<"$(cat <<'EOF' ...)"`, `S="$(cat <<'EOF' ...)"; bash -c "$S"`
- **A `cat` heredoc run through a wrapper, an `eval` argument after one that holds a `;`, or a `-c` that isn't last in its cluster:** `cat > x.sh <<'EOF' ...` then `timeout 60 ./x.sh`, `eval 'set -e;' "$(cat <<'EOF' ...)"`, `bash -ce "$(cat <<'EOF' ...)"`
- **A `cat` heredoc after `PATH` is set by `read`, `printf -v`, `mapfile` or `for`**, so that `cat` may be another program: `read -r PATH <<<"/tmp/e:$PATH"; cat <<'EOF' ...`
- **An argument another command runs as a command line** (`parallel`, `ssh`, `su -c`, `script -c`, `git bisect run`): `G=$(echo gh secret); ssh host $G set FOO`
- **An `xargs` placeholder in gh's words:** `echo secret | xargs -I% gh % set FOO -b x`
- **A command group's name split by quotes or a `$( )`, or given by an element assignment or a positional parameter:** `G=$(echo gh sec''ret); $G set FOO -b x`, `set -- "gh secret"; $1 set FOO -b x`
- **An unquoted word with a quoted copy elsewhere in the command**, which is read as a quoted path: `G=gh; A="secret set FOO -b"; echo "$A/x.js"; $G $A/x.js`
- **An odd number of backticks in a `cat` heredoc**, which mispairs the ones after it: a commit message from `"$(cat <<'EOF' ...)"` with one backtick in it, then ``bash -c 'G=gh; $G secret set FOO -b `echo x`'``
- **`HOME` set by `read`, `printf -v` or `for` inside a `trap` string**, which picks the folders gh reads its aliases and extensions from: `trap 'read HOME' DEBUG; gh w`
- **Arithmetic on text the shell builds beside a contents write** (`let`, `$(( ))`, `declare -i`, `[[ -eq ]]`), since it can run a `$( )`: `let "$X"; gh api -X PUT .../contents/a.txt ...`
- **gh's config path carried through another name** (a copy, `read` or `for`): `f=~/.config/gh/config.yml; g=$f; printf a >> "$g"`

## What would reopen it

- A way to read the token's secrets and administration permissions at intake for fine-grained tokens and GitHub Apps, so the loop can refuse to start without the guard.
- A built `gh` word that reaches main or a merge past the repo host's rules.
- A parser that reads commands as bash does, so the follow-ups can be closed without refusing ordinary commands.
