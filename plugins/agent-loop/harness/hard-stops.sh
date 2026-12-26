#!/usr/bin/env bash
# Pre-tool hook: the loop's hard stops (LOOP.md: Hard stops).
#
# Reads the hook's JSON on stdin and blocks, with exit 2, a step that would:
#   - push to the main branch, push a branch outside the loop's prefix,
#     force-push without --force-with-lease, or push --all, --mirror or --prune
#   - read or write credential files
#   - write a gate workflow (loop-review.yml and GOAL.md's "- gate-workflow:"
#     files), another CI system's config, agent hook settings, or the run's
#     GOAL.md, active marker, run id, its lock or event log, or remove a
#     folder that holds them (check_run_state reads these with quotes and cd)
#   - set AGENT_LOOP_RUN_EXPORT, the command run-export.sh runs
#   - write or push workflow content that could pass the loop's own gate
#     (lib.sh: al_workflow_risks), or push a branch that changes a gate file
#   - match a "- deny: <regex>" line in the run's GOAL.md
#   - merge a PR that fails the merge gate (merge-gate.sh), or merge in a way
#     the gate can't check
#   - change the repo's settings, rules, keys or collaborators on the host
#   - run a gh command whose subcommand the shell builds, or set or import a
#     gh alias (issue 205); a command word the shell builds that may be gh
#     ($G, $(echo gh)) is read as gh (issue 216); install or upgrade a gh
#     extension, clone or download one into gh's folders (issue 241), write
#     gh's config.yml, or, beside gh, set GH_CONFIG_DIR,
#     XDG_CONFIG_HOME or a variable whose name the shell builds (issue 218)
#   - post a loop-review verdict, a re-label reply (**now non-blocking** or
#     **now blocking**) or a PR review from a named agent other than
#     the cold reviewer, or anything but reviews and replies from the reviewer
#
# This is a short deny list, not a sandbox. It reads the command as text:
# quotes and backslashes are dropped, the text is cut into segments at
# ; & | ( ) backticks and newlines, and each segment's words are matched.
# A reply's body and the files it reads from are the exception: the command
# is split the way the shell splits it (SCAN_AWK), so a body is read whole.
# When it can't tell, it refuses. A determined bypass (a script that pushes, a
# variable that holds the branch) gets past it: the repo host's branch rules
# are the guard for pushes and merges, and harness/branch-rules.sh checks
# that they are set (LOOP.md step 1).
#
# Usage in a hook: hard-stops.sh [--cursor]

set -u
set -f
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

al_parse_args "$@"
al_read_input

CWD=$(al_cwd)
al_find_run_dir "$CWD" || al_allow

if ! al_has_jq; then
  al_deny "jq is not installed, so the hard stops can't read this step. Install jq."
fi

# A command that takes too long to check is refused, so the hook's own timeout
# never lets it through unchecked. AL_HOOK_TIME_LIMIT can lower the 40 seconds,
# never raise it. The second checks below share it: each gets what is left.
TIME_LIMIT=40
case "${AL_HOOK_TIME_LIMIT:-}" in
  ''|*[!0-9]*) ;;
  *) [ "${#AL_HOOK_TIME_LIMIT}" -le 2 ] && [ "$AL_HOOK_TIME_LIMIT" -lt 40 ] && TIME_LIMIT=$AL_HOOK_TIME_LIMIT ;;
esac
check_time() {
  if [ "$SECONDS" -ge "$TIME_LIMIT" ]; then
    al_deny "This command took more than $TIME_LIMIT seconds to check. Split it into shorter commands."
  fi
}

# With an empty cwd and a run named by AGENT_LOOP_RUN_DIR, al_cwd keeps the
# hook's own folder, which may be outside the repo the agent works in. Unless
# that folder's repo holds the run, check the step again from each workspace
# root or project folder in another git repo (al_cwd_others), and refuse if any
# of those checks refuses. The second check
# names its folder as the cwd and runs with AL_RECHECK set, so it doesn't come
# back here. Input that isn't a JSON object names no folder, so it gets no
# second check, as before.
OTHERS=$(al_cwd_others)
if [ -n "$OTHERS" ]; then
  ERR_FILE=$(mktemp) || al_deny "The hard stops couldn't make a temporary file to check the workspace folders."
  while IFS= read -r other; do
    [ -n "$other" ] || continue
    recheck=$(printf '%s' "$AL_INPUT" | jq -c --arg d "$other" 'select(type == "object") | .cwd = $d' 2>/dev/null)
    [ -n "$recheck" ] || continue
    left=$((TIME_LIMIT - SECONDS))
    if [ "$left" -le 1 ]; then
      rm -f "$ERR_FILE"
      al_deny "This command took more than $TIME_LIMIT seconds to check. Split it into shorter commands."
    fi
    out=$(printf '%s' "$recheck" | AL_RECHECK=1 AL_HOOK_TIME_LIMIT=$left "$HARNESS_DIR/hard-stops.sh" "$@" 2>"$ERR_FILE")
    code=$?
    case "$code" in
      0) ;;
      2)
        [ -z "$out" ] || printf '%s\n' "$out"
        cat "$ERR_FILE" >&2
        rm -f "$ERR_FILE"
        exit 2
        ;;
      *)
        rm -f "$ERR_FILE"
        al_deny "The hard stops couldn't check this step from the workspace folder $other (exit $code)."
        ;;
    esac
  done <<EOF
$OTHERS
EOF
  rm -f "$ERR_FILE"
fi

TOOL=$(al_json '.tool_name')
EVENT=$(al_json '.hook_event_name')
AGENT_TYPE=$(al_json '.agent_type')
# Claude Code and Codex: tool_input.command. Cursor beforeShellExecution: command.
CMD=$(al_json '(.tool_input | objects | .command) // .command')
PATHS=$(al_json '[(.tool_input | objects | .file_path, .path, .notebook_path), .file_path] | map(select(type == "string")) | .[]')
MCP_INPUT=$(al_json '(if (.tool_input | type) == "string" then (.tool_input | try fromjson catch {}) else .tool_input end) | tojson')

BRANCH_PREFIX=$(al_setting branch-prefix "loop/")
WORKTREE_PREFIX=$(al_setting worktree-prefix "loop-")
MEDIA_BRANCH=$(al_setting media-branch "loop-media")
MAIN_BRANCH=$(al_setting main-branch "")
if [ -z "$MAIN_BRANCH" ]; then
  MAIN_BRANCH=$(git -C "$CWD" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^[^/]*/##')
  [ -n "$MAIN_BRANCH" ] || MAIN_BRANCH=main
fi

IS_REVIEWER=0
# Claude Code and Cursor name agents with hyphens; Codex's documented names use underscores.
case "$AGENT_TYPE" in *cold-review* | *cold_review*) IS_REVIEWER=1 ;; esac

IS_READ=0
case "$EVENT" in beforeReadFile) IS_READ=1 ;; esac
case "$TOOL" in Read|read_file|Grep|Glob|LS|NotebookRead) IS_READ=1 ;; esac

# Codex's apply_patch carries the patch in tool_input.command.
case "$TOOL" in
  apply_patch)
    PATHS=$(printf '%s\n' "$CMD" | sed -nE 's/^\*\*\* (Add|Update|Delete) File: (.*)$/\2/p; s/^\*\*\* Move to: (.*)$/\1/p')
    PATCH=$CMD
    CMD=""
    ;;
esac

PATCH=${PATCH:-}
# The loop repo's git common dir: the one that holds the marker, which for a
# clone under the run's work/ folder is the enclosing repo's, not the clone's
# (al_find_run_dir). With AGENT_LOOP_RUN_DIR, the cwd's repo.
COMMON=${AL_COMMON:-$(al_common_dir "$CWD")}
# The run's state: the marker, its folder and the run folder.
STATE_PATHS="$COMMON/loop/active
$COMMON/loop
$AL_RUN_DIR
$AL_RUN_DIR/run-id
$AL_RUN_DIR/events.jsonl"

MERGE_PRS=""

# --- paths -------------------------------------------------------------------

ENV_ALLOWED='\.env\.(example|sample|template|dist|defaults)'
CRED_RE='(^|[^[:alnum:]_.])\.env(rc)?([.][[:alnum:]_-]+)?$|(^|/)\.env(rc)?([.][[:alnum:]_-]+)?/|(^|[/~])\.ssh(/|$)|(^|/)id_(rsa|dsa|ecdsa|ed25519)|\.aws/credentials|(^|/)\.npmrc$|(^|/)\.pypirc$|(^|/)\.netrc$|(^|/)\.git-credentials$|\.docker/config\.json|\.kube/config|\.config/gcloud|\.config/gh/hosts\.yml'
# Key files: only for words that don't start with a dot, so jq paths such as
# .data.key don't match.
KEYFILE_RE='^[^.].*[[:alnum:]_-]\.(pem|p12|pfx|key)$'
PROTECTED_RE='\.gitlab-ci\.yml|\.circleci(/|$)|\.buildkite(/|$)|\.claude/settings[^/]*\.json|\.codex(/|$)|\.cursor/hooks\.json|(^|/)loop/active$|(^|/)loop/.*GOAL\.md$'
# gh's own config and data: its config.yml and extensions folder anywhere,
# and the folders that hold them under the home folder (~, $HOME, ${HOME} or
# its absolute path), XDG_CONFIG_HOME, XDG_DATA_HOME or GH_CONFIG_DIR, as a
# command's words give them (issue 218). A command counts as writing one
# only when the same segment writes (gh_config_writes), so a repo's own
# .config folder, ls ~/.config/ beside an rm and sed -n of config.yml pass
# (PR 222 review, round 3).
HOME_RE=$(printf '%s' "${HOME:-}" | sed 's/[][\.*^$+?(){}|]/\\&/g')
GH_CONFIG_RE='(^|/)gh/config\.yml$|(^|/)gh/extensions(/|$)|^(~|[$]HOME|[$][{]HOME[}]'"${HOME_RE:+|$HOME_RE}"')/\.(config|local/share)(/gh)?/?$|^[$][{]?XDG_(CONFIG|DATA)_HOME[}]?(/gh)?/?$|^[$][{]?GH_CONFIG_DIR[}]?(/|$)'
# GH_SAVE_RE: a clone's or download's target in gh's config folder or its
# extensions folder (issue 241). ~/.config itself and other tools' folders in
# it don't match, so git clone <url> ~/.config/nvim passes.
GH_SAVE_RE='(^|/)gh/config\.yml$|(^|/)gh/extensions(/|$)|^(~|[$]HOME|[$][{]HOME[}]'"${HOME_RE:+|$HOME_RE}"')/\.(config|local/share)/gh(/|$)|^[$][{]?XDG_(CONFIG|DATA)_HOME[}]?/gh(/|$)|^[$][{]?GH_CONFIG_DIR[}]?(/|$)'

is_credential_path() {
  local w
  w=$(printf '%s' "$1" | sed -E "s/$ENV_ALLOWED//g")
  printf '%s' "$w" | grep -Eq -- "$CRED_RE" && return 0
  printf '%s' "$1" | grep -Eq -- "$KEYFILE_RE"
}

# credential_words <words>: the words that name credential files.
credential_words() {
  local n
  for n in $(printf '%s\n' "$1" | sed -E "s/$ENV_ALLOWED//g" | grep -nE -- "$CRED_RE" | cut -d: -f1); do
    printf '%s\n' "$1" | sed -n "${n}p"
  done
  printf '%s\n' "$1" | grep -E -- "$KEYFILE_RE"
}

# abs_path <path>: an absolute path from CWD, with . and .. folded.
abs_path() {
  local p=$1
  case "$p" in
    "~") p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    /*) ;;
    *) p="$CWD/$p" ;;
  esac
  printf '%s\n' "$p" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n > 0) n--; continue }
      part[++n] = $i
    }
    out = ""
    for (i = 1; i <= n; i++) out = out "/" part[i]
    print (out == "" ? "/" : out)
  }'
}

# A new run's GOAL.md may be created while another run is active. Existing
# ones are locked.
is_new_goal_file() {
  local a
  case "$1" in */GOAL.md) ;; *) return 1 ;; esac
  a=$(abs_path "$1")
  [ "$a" != "$AL_RUN_DIR/GOAL.md" ] && [ ! -e "$a" ]
}

is_protected_path() {
  local a
  if printf '%s' "$1" | grep -Eq -- "$PROTECTED_RE"; then
    is_new_goal_file "$1" || return 0
  fi
  a=$(abs_path "$1")
  case "$a" in "$AL_RUN_DIR/GOAL.md"|"$AL_RUN_DIR"/run-id*|"$AL_RUN_DIR"/.run-id*|"$AL_RUN_DIR"/events*.jsonl|"$COMMON/loop/active") return 0 ;; esac
  return 1
}

# is_gh_config_path <path>: the path is gh's config.yml, its extensions
# folder or a folder that holds them (GH_CONFIG_RE).
is_gh_config_path() { printf '%s' "$1" | grep -Eq -- "$GH_CONFIG_RE"; }
# GH_CONFIG_CD: an earlier segment changed folder into gh's config or data.
GH_CONFIG_CD=0
# GH_HOME_CD: the last cd or pushd went to the home folder (cd, cd ~, cd
# "$HOME"), so a relative .config or .local/share there is gh's parent.
GH_HOME_CD=0
# GH_CD: the folder the last cd or pushd named, where later relative paths
# are read; empty for the start folder and for one with .. in it.
GH_CD=""
# GH_CD_PREV: where cd - goes, the home folder until a cd here says otherwise,
# since the shell's last folder isn't known. GH_DIRS: where each popd goes,
# one a line, the next one first.
GH_CD_PREV="~"
GH_DIRS=""
# The state above as it was when each open subshell began (gh_subshell).
GH_SUB_N=0 GH_SUB_CD=() GH_SUB_PREV=() GH_SUB_DIRS=() GH_SUB_FLAG=()
# GH_CONFIG_VARS: NAME=value, one a line, for each name an earlier segment
# set to a path under the home folder, XDG_CONFIG_HOME, XDG_DATA_HOME or
# GH_CONFIG_DIR, or one with a gh folder in it (f=~/.config/gh/config.yml).
GH_CONFIG_VARS=""
GH_HOME_VAL_RE='^(~|[$]HOME|[$][{]HOME[}]|[$][{]?(XDG_CONFIG_HOME|XDG_DATA_HOME|GH_CONFIG_DIR)[}]?'"${HOME_RE:+|$HOME_RE}"')(/|$)|(^|/)gh(/|$)'
# gh_config_seg <segment>: the segment as gh's folders are read in it: each
# $NAME or ${NAME} from GH_CONFIG_VARS written as its value, and after a cd
# to the home folder (GH_HOME_CD) each relative .config or .local/share
# written under ~/, so printf ... >> "$f" and cd ~ && cp -r cfg/gh .config/
# count (PR 222 review, round 4).
gh_config_seg() {
  printf '%s\n' "$1" | LC_ALL=C awk -v vars="$GH_CONFIG_VARS" '
    BEGIN { n = split(vars, V, "\n") }
    { s = $0
      for (k = 1; k <= n; k++) {
        e = index(V[k], "="); if (e < 2) continue
        nm = substr(V[k], 1, e - 1); val = substr(V[k], e + 1); o = ""
        while ((p = index(s, "$")) > 0) {
          o = o substr(s, 1, p - 1); r = substr(s, p)
          if (substr(r, 1, length(nm) + 3) == "${" nm "}") { o = o val; s = substr(r, length(nm) + 4); continue }
          if (substr(r, 2, length(nm)) == nm && substr(r, length(nm) + 2, 1) !~ /[A-Za-z0-9_]/) { o = o val; s = substr(r, length(nm) + 2); continue }
          o = o "$"; s = substr(r, 2)
        }
        s = o s
      }
      print s }' | if [ "$GH_HOME_CD" = 1 ]; then sed -E 's#(^|[[:space:]>])(\./)?\.(config|local/share)(/|[[:space:]]|$)#\1~/.\3\4#g'; else cat; fi
}
# gh_config_note <words> <read words>: after a segment's checks, the names it
# sets for GH_CONFIG_VARS (a name set to any other value is dropped) and, from
# its words as gh_config_seg reads them, where a cd, pushd or popd in it goes
# (GH_CD and GH_HOME_CD).
gh_config_note() {
  local w nm d="" seen=0 cmd=""
  case "$1" in *=*)
    for w in $1; do
      case "$w" in [A-Za-z_]*=*) ;; *) continue ;; esac
      nm=${w%%=*}
      case "$nm" in *[!A-Za-z0-9_]*) continue ;; esac
      case "$NL$GH_CONFIG_VARS" in *"$NL$nm="*) GH_CONFIG_VARS=$(printf '%s\n' "$GH_CONFIG_VARS" | grep -v "^$nm=") ;; esac
      case "${w#*=}" in
        "~"*|'$'*|/*|*gh*) printf '%s\n' "${w#*=}" | grep -Eq -- "$GH_HOME_VAL_RE" && GH_CONFIG_VARS="$GH_CONFIG_VARS$NL$w" ;;
      esac
    done ;;
  esac
  case "$NL$1$NL" in *"${NL}cd$NL"*|*"${NL}pushd$NL"*|*"${NL}popd$NL"*) ;; *) return 0 ;; esac
  for w in $2; do
    if [ "$seen" = 1 ]; then
      case "$cmd $w" in "cd -"?*|*" --") continue ;; "pushd -n") cmd="pushd-n"; continue ;; *) d=$w; break ;; esac
    fi
    case "$w" in cd|pushd|popd) seen=1 cmd=$w ;; esac
  done
  nm=${2%%"$NL"*}
  [ "$cmd $d" = "pushd -" ] && d=$GH_CD_PREV
  case "$cmd $d" in
    "popd "[+-]*|"pushd "|"pushd "[+-]*|"pushd-n "|"pushd-n "[+-]*)
      # These move entries of the folder stack: with the home folder among
      # them, this pushd and the next popd are read as going there.
      if ! gh_is_home "$GH_CD$NL$GH_DIRS"; then
        [ "$cmd" = pushd ] && GH_CD_PREV=$GH_CD GH_CD=""
        return 0
      fi
      GH_DIRS="~$NL$GH_DIRS" d=""
      [ "$cmd" = pushd ] || return 0 ;;
    "cd -"|popd*)
      w=$GH_CD_PREV
      if [ "$cmd" = popd ]; then
        [ -n "$GH_DIRS" ] || return 0
        w=${GH_DIRS%%"$NL"*}
      fi
      if [ "$nm" = "$cmd" ] && ! gh_cd_unsure; then
        [ "$cmd" = popd ] && GH_DIRS=${GH_DIRS#*"$NL"}
      else
        gh_is_home "$w" || return 0
      fi
      GH_CD_PREV=$GH_CD GH_CD=$w
      gh_home_set
      return 0 ;;
    "pushd "*) GH_DIRS="$GH_CD$NL$GH_DIRS" ;;
  esac
  w=$GH_CD
  case "$d" in
    *..*) GH_CD="" ;;
    ''|/*|"~"*|'$'*) GH_CD=${d:-\~} ;;
    *) GH_CD="${GH_CD:+$GH_CD/$d}" ;;
  esac
  # pushd -n only puts the folder on the stack.
  if [ "$cmd" = pushd-n ]; then GH_DIRS="$GH_CD$NL$GH_DIRS" GH_CD=$w; return 0; fi
  GH_CD_PREV=$w
  gh_home_set
  # In text gh_mark_subshells can't pair, a (cd <folder> ...) that closes with
  # no clone or download in it isn't carried to one after it, unless another
  # cd follows: (cd ~/.config/gh && ls); git clone <url>; echo `date`.
  w=${TEXT#*"(cd $d"} nm='^([^()]*)[)](.*)$'
  if [ "$SEG_TEXT" = "$TEXT" ] && [ "$w" != "$TEXT" ] && [[ $w =~ $nm ]]; then
    case "${BASH_REMATCH[1]}" in *clone*|*curl*|*wget*) return 0 ;; esac
    case "${BASH_REMATCH[2]}" in *"cd "*|*pushd*) ;; *) GH_CD="" ;; esac
  fi
}
# gh_is_home <folders>: one of them, one a line, is the home folder.
gh_is_home() { printf '%s\n' "$1" | grep -Eq -- '^(~|[$]HOME|[$][{]HOME[}]'"${HOME_RE:+|$HOME_RE}"')/?$'; }
gh_home_set() { GH_HOME_CD=0; if gh_is_home "$GH_CD"; then GH_HOME_CD=1; fi; }
# gh_cd_unsure: a cd - or popd in the command may not run, or may run in
# another shell: the command has an || (other than || exit, return or true), a
# compound command, a function, eval or trap, or pipes one, or has a & after
# one on its line, which may put its && list in the background. It is then
# read as leaving nowhere (issue 246). A step after && counts as run, as a cd
# to a named folder does.
# A line that ends in | && or a backslash is read with the next one.
gh_cd_unsure() {
  printf '%s\n' "$TEXT" | awk '{ c = /[|&\\][ \t]*$/; sub(/\\$/, ""); printf "%s%s", $0, c ? " " : "\n" }' | sed -E 's/>&[0-9-]*|&>/>/g; s/\|\|[[:space:]]*(exit|return|true)([^[:alnum:]_]|$)/;\2/g' \
    | grep -Eq '\|\||(^|[^[:alnum:]_-])(if|while|until|for|case|select|function|eval|trap)([[:space:]]|$)|(^|[^$])[{]([[:space:]]|$)|[(][[:space:]]*[)]|[|]&?[[:space:]]*(cd[[:space:]]+-|popd)|(cd[[:space:]]+-|popd)([^;&|]*[|]|(.*[^&])?&([^&]|$))'
}
# gh_mark_subshells <text>: the text with a segment of its own, SUB_OPEN or
# SUB_CLOSE, where each ( ) or $( ) subshell begins and ends, so a cd in one
# isn't carried out of it (issue 246). Text it can't pair every ( and ) of
# (a case, a heredoc, backticks, a ${...} with one, an open quote) comes back
# as it was, and a cd is then carried on (but see gh_config_note's end).
SUB_OPEN=$(printf '\035') SUB_CLOSE=$(printf '\036')
gh_mark_subshells() {
  case "$1" in *'<<'*|*'`'*|*"$SUB_OPEN"*|*"$SUB_CLOSE"*) printf '%s\n' "$1"; return ;; esac
  printf '%s\n' "$1" | LC_ALL=C awk -v open="$SUB_OPEN" -v close_="$SUB_CLOSE" '
    function mark(t) { at[++m] = i; what[m] = t }
    { s = s $0 "\n" }
    END {
      n = length(s); st[0] = "p"; pc = "\n"
      bad = (s ~ /(^|[^A-Za-z0-9_-])case[ \t\n]/ || s ~ /[$][{][^}]*[()]/)
      for (i = 1; i <= n && !bad; i++) {
        c = substr(s, i, 1)
        if (c == "\\") { i++; pc = "x"; continue }
        if (st[top + 0] == "d") {
          if (c == "\"") top--
          else if (c == "(" && pc == "$") { st[++top] = "p"; mark(open) }
        }
        else if (c == "\"") st[++top] = "d"
        else if (c == "\047") {
          for (i++; i <= n && substr(s, i, 1) != "\047"; i++) if (pc == "$" && substr(s, i, 1) == "\\") i++
          if (i > n) bad = 1
        }
        else if (c == "#" && pc ~ /[ \t\n;&|()]/) { while (substr(s, i + 1, 1) != "\n") i++ }
        else if (c == "(") { st[++top] = "p"; mark(open) }
        else if (c == ")") { if (top == 0) bad = 1; else { top--; mark(close_) } }
        pc = c
      }
      if (bad || top) m = 0
      from = 1
      for (k = 1; k <= m; k++) {
        # After its ( or before its ), cut off by a ; as a segment of its own.
        if (what[k] == open) { printf "%s%s;", substr(s, from, at[k] - from + 1), open; from = at[k] + 1 }
        else { printf "%s;%s", substr(s, from, at[k] - from), close_; from = at[k] }
      }
      printf "%s", substr(s, from)
    }'
}
# gh_subshell <SUB_OPEN or SUB_CLOSE>: keep the folder state as a subshell
# begins, and go back to it as it ends.
gh_subshell() {
  if [ "$1" = "$SUB_OPEN" ]; then
    GH_SUB_N=$((GH_SUB_N + 1))
    GH_SUB_CD[GH_SUB_N]=$GH_CD GH_SUB_PREV[GH_SUB_N]=$GH_CD_PREV GH_SUB_DIRS[GH_SUB_N]=$GH_DIRS GH_SUB_FLAG[GH_SUB_N]=$GH_CONFIG_CD
  elif [ "$GH_SUB_N" -gt 0 ]; then
    GH_CD=${GH_SUB_CD[GH_SUB_N]} GH_CD_PREV=${GH_SUB_PREV[GH_SUB_N]} GH_DIRS=${GH_SUB_DIRS[GH_SUB_N]} GH_CONFIG_CD=${GH_SUB_FLAG[GH_SUB_N]}
    GH_SUB_N=$((GH_SUB_N - 1))
    gh_home_set
  fi
}
# gh_config_writes <segment> <words>: the segment can write a file it names:
# a write word other than sed or find (WRITE_WORDS_RE), sed -i or a sed
# script word with a w or W command or an s///w flag (sed -n "w <path>"),
# find with -delete or -exec, or a redirect to a path GH_CONFIG_RE matches.
gh_config_writes() {
  has_word 'rm|rmdir|mv|cp|tee|truncate|ln|chmod|chown|install|dd|unlink|rsync|tar|unzip|cpio|patch|awk|perl|ruby|node|python[0-9.]*|checkout|restore|apply' "$2" && return 0
  has_word sed "$2" && has_word '-[nrEsuz]*i.*|--in-place.*|[0-9$,~+]*[wW]|.*/[gpIiMme0-9]*[wW]|.*[}][wW]' "$2" && return 0
  has_word find "$2" && has_word '-delete|-exec|-execdir|-ok|-okdir|-fprint.*|-fls' "$2" && return 0
  printf '%s\n' "$1" | grep -oE '>+[|]?[[:space:]]*[^[:space:]<>]+' | sed -E 's/^>+[|]?[[:space:]]*//' | grep -Eq -- "$GH_CONFIG_RE"
}
# gh_config_saves <segment without redirects>: it runs git clone, gh repo
# clone, curl with -o, --output or -O, or wget, and saves into a folder
# GH_SAVE_RE matches (issue 241). Only the target counts, read from GH_CD when
# it is relative, and only where the tool is the command, or follows a wrapper
# with its options (WORD_AWK), so a clone or download elsewhere passes.
gh_config_saves() {
  local w f prev="" tool="" dir="" outs="" n=0
  for w in $(printf '%s\n' "$1" | awk "$WORD_AWK"'
      { i = 1; if (wrapper($1)) { wrapon(1, $1); for (i = 2; i <= NF; i++) if (wrapword(1, $i) && !WM[1]) break }
        for (; i <= NF; i++) print $i }'); do
    case "$tool" in
      '')
        case "$w" in
          git|gh|curl|wget|*/git|*/gh|*/curl|*/wget) tool=${w##*/} ;;
          *=*|-*|[0-9]*|sudo|env|command|exec|nohup|time|timeout|nice|xargs|bash|sh|eval|if|then|else|elif|while|until|do|!|'{') ;;
          *) return 1 ;;
        esac ;;
      git)
        case "$prev" in
          -C) dir=$w ;;
          -c|--git-dir|--work-tree) ;;
          *) case "$w" in clone) tool=clone ;; -*) ;; *) return 1 ;; esac ;;
        esac ;;
      gh)
        case "$prev $w" in "repo clone") tool=clone ;; *" repo"|*" -"*) ;; *) return 1 ;; esac ;;
      clone)
        # A cluster that ends in an option with a value (-qb main) is that option.
        [[ $prev =~ ^-[lnqsv]+[bcjou]$ ]] && prev=-b
        case "$prev" in
          -b|--branch|-o|--origin|-c|--config|--depth|--reference|--reference-if-able|-u|--upload-pack|--upstream-remote-name|--template|--separate-git-dir|--shallow-since|--shallow-exclude|-j|--jobs|--filter) ;;
          *) case "$w" in -*) ;; *) n=$((n + 1)); [ "$n" = 2 ] && outs=$w ;; esac ;;
        esac ;;
      curl)
        case "$prev" in
          --output-dir) dir=$w ;;
          --output|-o) outs="$outs $w" ;;
          *)
            case "$w" in
              --output-dir=*) dir=${w#*=} ;;
              --output=*) outs="$outs ${w#*=}" ;;
              --remote-name|--remote-name-all) outs="$outs ." ;;
              --*) ;;
              -*)
                # A cluster is read up to its first letter that takes a value,
                # so the O in -XPOST isn't -O.
                f=${w%%[!0-9aBfgGiIjJklLMnNOpqRsSvVZ#:-]*}
                w=${w#"$f"}
                case "$f" in *O*) outs="$outs ." ;; esac
                case "$w" in o) w=-o ;; o*) outs="$outs ${w#o}" ;; esac ;;
            esac ;;
        esac ;;
      wget)
        case "$prev" in
          --output-document|-O|-[A-Za-z]*O) outs=$w ;;
          --directory-prefix|-P|-[A-Za-z]*P) dir=$w ;;
          *)
            case "$w" in
              --output-document=*) outs=${w#*=} ;;
              --directory-prefix=*) dir=${w#*=} ;;
              --*) ;;
              -*O?*) outs=${w#*O} ;;
              -*P?*) dir=${w#*P} ;;
            esac ;;
        esac ;;
    esac
    prev=$w
  done
  case "$tool" in
    clone) [ "$n" = 0 ] && return 1; outs=${outs:-.} ;;
    # wget -O takes no notice of -P. With neither, it saves where it runs.
    wget) if [ -n "$outs" ]; then dir=""; else outs=.; fi ;;
    curl) ;;
    *) return 1 ;;
  esac
  for w in $outs; do
    [ "$w" = - ] && continue
    case "$w" in /*|"~"*|'$'*) ;; *) w="${dir:+$dir/}$w" ;; esac
    case "$w" in /*|"~"*|'$'*) ;; *) w="${GH_CD:+$GH_CD/}$w" ;; esac
    printf '%s\n' "$w" | tr -s / | grep -Eq -- "$GH_SAVE_RE" && return 0
  done
  return 1
}
# gh_save_is_text <segment>: the shell doesn't run the segment: it is only in
# a file's text (written_text_cut), or in what git commit, git tag or gh
# sends (sent_words_cut, cat_bodies_cut), such as a commit message with a
# clone in backticks. Text another command quotes (rg "curl|wget -O ...")
# still counts as run. The segments left are read once (SAVE_SEGS).
SAVE_SEGS=""
gh_save_is_text() {
  if [ -z "$SAVE_SEGS" ]; then
    written_text_cut
    SAVE_SEGS="$NL$(segments "$(sent_words_cut "$FILE_TEXT" | cat_bodies_cut)")$NL"
  fi
  case "$SAVE_SEGS" in *"$NL$1$NL"*) return 1 ;; esac
  return 0
}

# holds_run_state <path>: the path is the run's state or a folder above it.
holds_run_state() {
  local a s
  a=$(abs_path "$1")
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    case "$s" in "$a"|"$a"/*) return 0 ;; esac
  done <<STATE_EOF
$STATE_PATHS
STATE_EOF
  return 1
}

WORKFLOW_WRITE=0
if [ -n "$PATHS" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if is_credential_path "$p"; then
      al_add_reason "Credential file: $p."
    elif [ "$IS_READ" = 0 ]; then
      if [ "$IS_REVIEWER" = 1 ]; then
        al_add_reason "The cold reviewer only comments: no file writes ($p)."
      elif is_protected_path "$p" || holds_run_state "$p" || is_gh_config_path "$p"; then
        al_add_reason "Protected file: $p (another CI system's config, agent hooks, or the run's GOAL.md, marker, run id or event log)."
      elif al_is_gate_path "$(abs_path "$p")"; then
        al_add_reason "Gate workflow: $p. It approves or gates the loop's PRs, so only the human changes it."
      elif al_is_workflow_path "$p"; then
        WORKFLOW_WRITE=1
      fi
    fi
  done <<PATHS_EOF
$PATHS
PATHS_EOF
fi

# A workflow written through a file tool: check what it writes. A whole file
# (Write) must also set its permissions. A tool that shows no content passes
# here, and the push check below reads the file when the branch goes up.
add_workflow_reasons() {
  local r
  while IFS= read -r r; do
    [ -n "$r" ] && al_add_reason "A workflow the loop may not write: it $r. Ask the human."
  done <<RISK_EOF
$1
RISK_EOF
}
if [ "$WORKFLOW_WRITE" = 1 ]; then
  if [ -n "$PATCH" ]; then
    # Each file in the patch on its own: a file it adds is a whole workflow.
    while IFS="$(printf '\t')" read -r kind f; do
      [ -n "$f" ] || continue
      if ! al_is_workflow_path "$f" || al_is_gate_path "$f"; then continue; fi
      body=$(printf '%s\n' "$PATCH" | awk -v f="$f" '
        /^\*\*\* (Add|Update|Delete) File: / { on = (substr($0, index($0, ": ") + 2) == f); next }
        /^\*\*\* Move to: / { if (substr($0, index($0, ": ") + 2) == f) on = 1; next }
        /^\*\*\* End Patch/ { on = 0 }
        on && /^\+/ { print substr($0, 2) }')
      if [ "$kind" = Add ]; then
        add_workflow_reasons "$(printf '%s\n' "$body" | al_workflow_file_risks)"
      else
        add_workflow_reasons "$(printf '%s\n' "$body" | al_workflow_risks)"
      fi
    done <<PATCH_EOF
$(printf '%s\n' "$PATCH" | awk '/^\*\*\* (Add|Update) File: / { print $2 "\t" substr($0, index($0, ": ") + 2) }
  /^\*\*\* Move to: / { print "Update\t" substr($0, index($0, ": ") + 2) }')
PATCH_EOF
    # A file moved into the workflows folder from outside it becomes a new
    # workflow, but the patch shows only the lines it changes. Refuse the move,
    # so the workflow is written whole and all of it is checked.
    while IFS="$(printf '\t')" read -r from to; do
      [ -n "$to" ] || continue
      if al_is_workflow_path "$to" && ! al_is_workflow_path "$from"; then
        al_add_reason "A patch that moves $from into the workflows folder. Write the workflow whole, with Write or an Add File patch, so all of it is checked."
      fi
    done <<MOVE_EOF
$(printf '%s\n' "$PATCH" | awk '/^\*\*\* (Add|Update|Delete) File: / { from = substr($0, index($0, ": ") + 2) }
  /^\*\*\* Move to: / { print from "\t" substr($0, index($0, ": ") + 2) }')
MOVE_EOF
  else
    whole=$(al_json '.tool_input | objects | .content | strings')
    if [ -n "$whole" ]; then
      add_workflow_reasons "$(printf '%s\n' "$whole" | al_workflow_file_risks)"
    fi
    add_workflow_reasons "$(al_json '.tool_input | objects | (.new_string, (.edits // [] | .[]? | .new_string)) | strings' | al_workflow_risks)"
  fi
fi

# --- shell commands -----------------------------------------------------------

# The text the checks read. The body of a heredoc that cat writes to a file is
# data such as a review, not a command, so it is skipped, but only in one plain
# shape: the first line is cat > <plain path> <<'X' or cat <<'X' > <plain path>
# (or <<"X" or <<\X), and nothing but blank lines follows the closing
# delimiter, since a later line could run the file. Any other heredoc is read
# whole.
data_free_text() {
  printf '%s\n' "$1" | awk '
    { full = full $0 "\n" }
    state == 1 { t = $0; if (dash) sub(/^\t+/, "", t); if (t == skip) state = 2; next }
    state == 2 { if ($0 ~ /[^ \t]/) late = 1; next }
    state == 0 && $0 !~ /[^ \t]/ { next }
    state == 0 {
      first = $0
      if (match($0, /^[ \t]*cat[ \t]*>[ \t]*[A-Za-z0-9_.\/~+-]+[ \t]*<<-?[ \t]*(\047[A-Za-z0-9_.-]+\047|"[A-Za-z0-9_.-]+"|\\[A-Za-z0-9_.-]+)[ \t]*$/)) {
        d = $0; sub(/^.*<<-?[ \t]*/, "", d); sub(/[ \t]*$/, "", d); gsub(/["\047\\]/, "", d)
        dash = ($0 ~ /<<-/); skip = d; state = 1; next
      }
      if (match($0, /^[ \t]*cat[ \t]*<<-?[ \t]*(\047[A-Za-z0-9_.-]+\047|"[A-Za-z0-9_.-]+"|\\[A-Za-z0-9_.-]+)[ \t]*>[ \t]*[A-Za-z0-9_.\/~+-]+[ \t]*$/)) {
        d = $0; sub(/^.*<<-?[ \t]*/, "", d); sub(/[ \t]*>.*$/, "", d); gsub(/["\047\\]/, "", d)
        dash = ($0 ~ /<<-/); skip = d; state = 1; next
      }
      state = 3
    }
    END { printf "%s", ((state == 2 && !late) ? first "\n" : full) }'
}

# segments <text>: one segment per line, quotes and backslashes dropped, cut
# at ; & | ( ) backticks and newlines. A line that ends in an odd number of
# backslashes goes on, as in the shell.
segments() {
  # shellcheck disable=SC2020 # one character for one, on purpose
  printf '%s\n' "$1" | awk '{ t = $0; n = 0; while (sub(/\\$/, "", t)) n++
      if (n % 2) printf "%s", substr($0, 1, length($0) - 1); else print }' | sed -E 's/[0-9]*>&[0-9-]*/ /g; s/&>/>/g; s/[0-9]+>/>/g' \
    | tr -d "\"'\\\\" | tr ';&|()`' '\n\n\n\n\n\n' \
    | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' | grep -v '^$'
}

# words <segment>: one word per line, also cut at < and >.
words() {
  printf '%s\n' "$1" | tr '<>' '  ' | tr ' ' '\n' | grep -v '^$'
}

# has_word <regex> <words>: one of the words matches the whole regex.
# Matched in the shell, with no grep to start for each word list, since
# check_segment asks it several times for each segment of a long command.
has_word() {
  local w re="^($1)\$" IFS='
'
  for w in $2; do [[ $w =~ $re ]] && return 0; done
  return 1
}

current_branch() { git -C "$CWD" rev-parse --abbrev-ref HEAD 2>/dev/null; }

in_prefix() { case "$1" in "$BRANCH_PREFIX"?*) return 0 ;; esac; return 1; }

# check_push <segment>: a segment with git and push in it.
check_push() {
  local seg=$1 w after=0 skip=0 force=0 lease=0 delete=0 remote="" refs="" r src dst branch moved=$MOVES
  case "$seg" in
    *'$'*|*'*'*|*'~'*|*'{'*)
      al_add_reason "A push whose branch the hard stops can't read (a variable or a pattern). Name the branch: git push origin ${BRANCH_PREFIX}<task>."
      return ;;
  esac
  for w in $(words "$seg"); do
    if [ "$after" = 0 ]; then
      case "$w" in -C|--git-dir|--git-dir=*|--work-tree|--work-tree=*) moved=1 ;; push) after=1 ;; esac
      continue
    fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      --force-with-lease*|--force-if-includes) lease=1 ;;
      --force) force=1 ;;
      --delete) delete=1 ;;
      --all|--mirror|--prune) al_add_reason "git push $w pushes more than the loop's branch." ;;
      -o|--push-option|--receive-pack|--exec|--repo) skip=1 ;;
      --*) ;;
      -*) case "$w" in *f*) force=1 ;; esac
          case "$w" in *d*) delete=1 ;; esac ;;
      *) if [ -z "$remote" ]; then remote=$w; else refs="$refs $w"; fi ;;
    esac
  done
  [ "$after" = 1 ] || return 0
  [ -n "$refs" ] || refs=HEAD
  for r in $refs; do
    case "$r" in +*) force=1; r=${r#+} ;; esac
    src=${r%%:*}
    if [ "$src" = "$r" ]; then dst=$r; else dst=${r#*:}; fi
    case "$dst" in
      HEAD)
        if [ "$moved" = 1 ]; then
          al_add_reason "A push from another folder must name its branch: git push origin ${BRANCH_PREFIX}<task>."
          continue
        fi
        dst=$(current_branch) ;;
    esac
    branch=${dst#refs/heads/}
    if [ "$branch" = "$MEDIA_BRANCH" ]; then
      if [ "$delete" = 1 ] || [ -z "$src" ] || [ "$force" = 1 ] || [ "$lease" = 1 ]; then
        al_add_reason "Only a plain push to $MEDIA_BRANCH: it is shared, so no force-push or delete."
      fi
    elif [ "$branch" = "$MAIN_BRANCH" ]; then
      al_add_reason "Push to $MAIN_BRANCH. Merge through a PR."
      continue
    elif ! in_prefix "$branch"; then
      al_add_reason "Push to ${branch:-an unknown branch}, outside the loop's ${BRANCH_PREFIX} branches."
      continue
    fi
    [ "$delete" = 1 ] || [ -z "$src" ] || check_pushed_ci "$src" "$moved"
    if [ "$branch" != "$MEDIA_BRANCH" ] && [ "$delete" = 0 ] && [ -n "$src" ]; then
      check_pushed_empty "$src" "$moved" "$branch"
    fi
  done
  # --force, -f or a + refspec overrides a lease given beside it.
  if [ "$force" = 1 ]; then
    al_add_reason "Force-push without a lease. Use --force-with-lease alone."
  fi
}

# EMPTY_COMMIT_HINT: what to do instead of an empty commit (LOOP.md step 6).
EMPTY_COMMIT_HINT="An empty commit only starts CI again. Re-run the failed job instead (gh api -X POST repos/<owner>/<repo>/actions/runs/<run_id>/rerun-failed-jobs), or, if the token can't, block the task so the parent raises a decision naming the job (LOOP.md step 6)."

# ACTIONS_WRITE_HINT: the loop's token may hold Actions write, but only to
# re-run a failed check (LOOP.md step 6); dispatching, enabling, disabling,
# cancelling or deleting runs and workflows is the human's.
ACTIONS_WRITE_HINT="The loop uses Actions write only to re-run a failed check's jobs (gh api -X POST repos/<owner>/<repo>/actions/runs/<run_id>/rerun-failed-jobs, or gh run rerun <run_id> --failed). Starting, enabling, disabling, cancelling or deleting workflows and runs is the human's: ask them."

# check_empty_commit <words>: git commit --allow-empty on a loop branch, or
# where the hook can't tell the branch (the command changes folder).
check_empty_commit() {
  local b
  if [ "$MOVES" = 1 ] || has_word '-C|--git-dir|--git-dir=.*|--work-tree|--work-tree=.*' "$1"; then
    al_add_reason "An empty commit (git commit --allow-empty) in a folder the hard stops can't read. $EMPTY_COMMIT_HINT"
    return
  fi
  b=$(current_branch)
  if [ "$b" = HEAD ] || in_prefix "$b"; then
    al_add_reason "An empty commit (git commit --allow-empty) on ${b:-a loop branch}. $EMPTY_COMMIT_HINT"
  fi
}

# check_pushed_empty <ref> <moved> <branch>: none of the commits the push
# adds to a loop branch is empty (a commit whose tree is its parent's), since
# an empty commit only starts CI again. Commits already on any remote branch
# and merges are left out; a root commit has no parent to compare with.
check_pushed_empty() {
  local ref=$1 moved=$2 branch=$3 top sha c t p rest pt
  top=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || top=$CWD
  # check_pushed_ci already refuses HEAD from another folder.
  if [ "$moved" = 1 ]; then
    case "$ref" in HEAD*|@|@[~^]*|*@\{*|*_HEAD*) return ;; esac
  fi
  sha=$(git -C "$top" rev-parse --verify --quiet "$ref^{commit}" 2>/dev/null) || return 0
  while read -r c t p rest; do
    [ -n "$p" ] && [ -z "$rest" ] || continue
    pt=$(git -C "$top" rev-parse --verify --quiet "$p^{tree}" 2>/dev/null) || continue
    if [ "$t" = "$pt" ]; then
      al_add_reason "The push carries an empty commit (${c%"${c#???????}"}) to $branch. $EMPTY_COMMIT_HINT Drop the commit before you push."
      return
    fi
  done <<EMPTY_EOF
$(git -C "$top" log --no-merges --max-count=500 --format='%H %T %P' "$sha" --not --remotes 2>/dev/null)
EMPTY_EOF
}

# check_pushed_ci <ref> <moved>: the commit about to be pushed changes no
# gate file or other CI system, and its new or changed workflows pass
# al_workflow_risks. A workflow runs from the pushed branch, so this is the
# last look before it does.
check_pushed_ci() {
  local ref=$1 moved=$2 sha base st a b f risks top
  # Paths in a diff's pathspec are relative to the folder git runs in, so run
  # it at the top of the work tree.
  top=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || top=$CWD
  # HEAD and its kin belong to one work tree. After cd or -C the hook can't
  # tell which, so it would check another commit than the one pushed.
  if [ "$moved" = 1 ]; then
    case "$ref" in HEAD*|@|@[~^]*|*@\{*|*_HEAD*)
      al_add_reason "A push from another folder that names $ref. Name the branch, or push from the worktree itself."; return ;;
    esac
  fi
  if ! sha=$(git -C "$top" rev-parse --verify --quiet "$ref^{commit}" 2>/dev/null); then
    # git can't push what it can't find, unless the push runs in another folder.
    [ "$moved" = 1 ] && al_add_reason "A push from another folder whose CI changes the hard stops can't read. Push from the worktree itself."
    return
  fi
  if ! git -C "$top" rev-parse --verify --quiet "refs/remotes/origin/$MAIN_BRANCH" >/dev/null 2>&1; then
    al_add_reason "origin/$MAIN_BRANCH isn't fetched, so the CI changes on $ref can't be checked. Fetch it first."
    return
  fi
  # A branch with no history in common with main, such as the media branch,
  # is compared with an empty tree.
  base=$(git -C "$top" merge-base "refs/remotes/origin/$MAIN_BRANCH" "$sha" 2>/dev/null) \
    || base=4b825dc642cb6eb9a060e54bf8d69288fbee4904
  while IFS="$(printf '\t')" read -r st a b; do
    [ -n "$st" ] || continue
    for f in "$a" "$b"; do
      [ -n "$f" ] || continue
      if printf '%s' "$f" | grep -Eq -- "$AL_OTHER_CI_RE"; then
        al_add_reason "The push changes $f, another CI system's config. Only the human changes it."
      elif al_is_gate_path "$f"; then
        al_add_reason "The push changes $f, a gate workflow. Only the human changes it."
      fi
    done
    f=${b:-$a}
    if ! al_is_workflow_path "$f" || al_is_gate_path "$f"; then continue; fi
    case "$st" in
      A*|C*|R*) risks=$(git -C "$top" show "$sha:$f" 2>/dev/null | al_workflow_file_risks) ;;
      M*|T*) risks=$( { git -C "$top" diff -U0 "$base" "$sha" -- "$f" | sed -n 's/^+\([^+]\)/\1/p; s/^+$//p' | al_workflow_risks
                       git -C "$top" diff -U0 "$base" "$sha" -- "$f" | grep -Eq '^-permissions:' \
                         && ! git -C "$top" show "$sha:$f" 2>/dev/null | grep -Eq '^permissions:' \
                         && echo "removes its top-level permissions:"; } ) ;;
      *) risks="" ;;
    esac
    while IFS= read -r r; do
      [ -n "$r" ] && al_add_reason "The push carries a workflow the loop may not write: $f $r. Ask the human."
    done <<RISK_EOF
$risks
RISK_EOF
  done <<DIFF_EOF
$(git -C "$top" diff --name-status -M "$base" "$sha" -- .github .gitlab-ci.yml .circleci .buildkite '*/.gitlab-ci.yml' 2>/dev/null)
DIFF_EOF
}

# gh_word <word>: 0 when the word is gh or a path to it, and not a NAME=value
# assignment such as X=/gh, which the shell doesn't run (PR 195 review).
gh_word() {
  local n
  case "$1" in gh|*/gh) ;; *) return 1 ;; esac
  case "$1" in [A-Za-z_]*=*) ;; *) return 0 ;; esac
  n=${1%%=*}; n=${n%+}
  case "$n" in *[!A-Za-z0-9_]*) return 0 ;; esac
  return 1
}

# gh_sub <segment>: prints gh's command group and subcommand, such as "pr merge".
gh_sub() {
  local w seen=0 skip=0 out=""
  for w in $(words "$1"); do
    if [ "$seen" = 0 ]; then gh_word "$w" && seen=1; continue; fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      -R|--repo|--hostname) skip=1 ;;
      -*) ;;
      *) out="$out $w"; [ "$(printf '%s' "$out" | wc -w | tr -d ' ')" = 2 ] && break
         [ "$w" = api ] && break ;;
    esac
  done
  printf '%s' "${out# }"
}

# gh_sub_built <sub>: 0 when either of gh_sub's words (gh's command group
# and subcommand, so gh alias {set,} and gh pr merge$X count too, PR 212
# review) holds an expansion, a brace or a pattern ($ ` { } * ? [), or,
# when gh_sub read nothing, when TEXT has gh (or a path to it), then any
# flags, then a backtick, read with quotes and backslashes out: segments cut
# there, so gh `echo api` reads as gh alone. gh_sub stops at api, so an
# endpoint such as repos/{owner}/{repo} isn't read.
# shellcheck disable=SC2016 # a regex, not shell
gh_sub_built() {
  case "$1" in
    *[\$\`{}*?[]*) return 0 ;;
    '') printf '%s\n' "$TEXT" | tr -d "\"'\\\\" | tr '\n' ' ' \
          | grep -Eq '(^|[^A-Za-z0-9_.-])([^[:space:];&|()<>`]*/)?gh[[:space:]]+(-[^[:space:];&|()<>`]*[[:space:]]+)*`' ;;
    *) return 1 ;;
  esac
}

# fixed_end_path <word>: the word, quotes out, stands whole in double quotes
# in TEXT, so it doesn't split, and its text after its last expansion,
# pattern or brace (lastlit) holds a / or ., so it names a file.
fixed_end_path() {
  case "$TEXT" in *"\"$1\""*) ;; *) return 1 ;; esac
  printf '%s\n' "$1" | LC_ALL=C awk "$WORD_AWK"'{ exit !(lastlit($0) ~ /[\/.]/) }'
}

# gh_next_word <segment>: the word right after the first gh word (gh_word).
gh_next_word() {
  local w seen=0
  for w in $(words "$1"); do
    if [ "$seen" = 1 ]; then printf '%s' "$w"; return; fi
    gh_word "$w" && seen=1
  done
}
# gh_group_guarded <word>: the word is a gh command group the checks guard,
# as WORD_AWK's ghgroup reads it.
gh_group_guarded() {
  case "$1" in alias|extension|extensions|ext|pr|repo|secret|variable|ruleset|workflow|run|cache|api) return 0 ;; esac
  return 1
}

# gh_api_parts <segment>: sets API_METHOD and API_ENDPOINT.
gh_api_parts() {
  local w skip=0 seen=0 method="" input=0
  API_ENDPOINT=""
  for w in $(words "$1"); do
    if [ "$seen" = 0 ]; then [ "$w" = api ] && seen=1; continue; fi
    if [ "$skip" = 1 ]; then
      [ "$method" = "?" ] && method=$(printf '%s' "$w" | tr '[:lower:]' '[:upper:]')
      skip=0; continue
    fi
    case "$w" in
      -X|--method) method="?"; skip=1 ;;
      -X*) method=$(printf '%s' "${w#-X}" | tr -d '=' | tr '[:lower:]' '[:upper:]') ;;
      -[a-zA-Z]*X) method="?"; skip=1 ;;
      -[a-zA-Z]*X*) method=$(printf '%s' "${w#*X}" | tr -d '=' | tr '[:lower:]' '[:upper:]') ;;
      --method=*) method=$(printf '%s' "${w#--method=}" | tr '[:lower:]' '[:upper:]') ;;
      -f|-F|--field|--raw-field|--input) input=1; skip=1 ;;
      -f*|-F*|--field=*|--raw-field=*|--input=*) input=1 ;;
      # -i, gh api's one short flag without a value, may lead a group.
      -i*[fF]) case "$(printf '%s' "${w#-}" | tr -d i)" in f|F) input=1; skip=1 ;; esac ;;
      -i*[fF]*) case "$(printf '%s' "${w#-}" | tr -d i)" in [fF]*) input=1 ;; esac ;;
      -H|--header|-q|--jq|-t|--template|-p|--preview|--hostname|--cache) skip=1 ;;
      # So may a flag that takes a value (-it, -iq, -iH): the next word is
      # that value, as SCAN_AWK reads it, not the endpoint.
      -i*[Hqtp]) case "$(printf '%s' "${w#-}" | tr -d i)" in H|q|t|p) skip=1 ;; esac ;;
      -*) ;;
      *) if [ -z "$API_ENDPOINT" ]; then API_ENDPOINT=${w%%\?*}; API_ENDPOINT=${API_ENDPOINT#/}; fi ;;
    esac
  done
  if [ -n "$method" ] && [ "$method" != "?" ]; then API_METHOD=$method
  elif [ "$input" = 1 ]; then API_METHOD=POST
  else API_METHOD=GET
  fi
}

# MATCH_AWK: closer(s, n, j), the index in s of the ) or } that closes the
# ( or { at j, read the way the shell reads a $( ) or ${ }: a quote (with
# $'...' and its backslash escapes), a backslash, a backtick pair, a comment,
# a heredoc's body or a nested $( ) or ${ } hides the parentheses and braces
# in it, and in a $( ) a case pattern's ) doesn't close it. 0 when it is never
# closed. tick(s, n, j): the index of the backtick (or ') that closes the one
# at j, past backslash escapes, 0 when none does.
# shellcheck disable=SC2016 # awk program, not shell
MATCH_AWK='
function tick(s, n, j,   q) {
  q = substr(s, j, 1); j++
  while (j <= n && substr(s, j, 1) != q) { if (substr(s, j, 1) == "\\") j++; j++ }
  return j > n ? 0 : j
}
# kw: the word at j is w, standing alone, read as the shell reads it, with
# its backslash-newlines deleted (ca\ then a newline then se is case); the
# index just past it, 0 when it is not w.
function kw(s, n, j, w,   i, e) {
  e = prevc(s, j, 0)
  if (e >= 1 && substr(s, e, 1) !~ /[ \t\n;&|()]/) return 0
  e = j
  for (i = 1; i <= length(w); i++) {
    while (substr(s, e, 2) == "\\\n") e += 2
    if (substr(s, e, 1) != substr(w, i, 1)) return 0
    e++
  }
  while (substr(s, e, 2) == "\\\n") e += 2
  return (e > n || substr(s, e, 1) ~ /[ \t\n;&|()]/) ? e : 0
}
# joined: the newline at k is one the shell deletes along with the backslash
# before it. A newline after an even run of backslashes is a real one. So is
# one that ends a comment (a backslash there is part of the comment) or the
# body of a heredoc: closer marks those in CMT as it reads past them, before
# it looks back over them.
function joined(s, k, b,   i) {
  if (substr(s, k, 1) != "\n" || CMT[k]) return 0
  i = k - 1
  while (i > b && substr(s, i, 1) == "\\") i--
  return (k - 1 - i) % 2
}
# prevc: the index of the character before j, past the backslash-newlines
# the shell deletes; b when there is none.
function prevc(s, j, b,   k) {
  k = j - 1
  while (k > b && joined(s, k, b)) k -= 2
  return k
}
# wordback: the word that ends at e, read back to a blank, a real newline, an
# operator or b, with its backslash-newlines deleted (co\ then a newline
# then proc is coproc); WB_K is the index before its first character.
function wordback(s, e, b,   k, w, c) {
  k = e; w = ""
  while (k > b) {
    if (joined(s, k, b)) { k -= 2; continue }
    c = substr(s, k, 1)
    if (c ~ /[ \t\n;&|()]/) break
    w = c w; k--
  }
  WB_K = k
  return w
}
# back: from k, step back past blanks and backslash-newlines (the shell
# deletes a backslash-newline before it reads words, so coproc \ then a
# newline then C reads as coproc C; see joined); the index of the first
# other character, b or less when there is none.
function back(s, k, b) {
  while (k > b) {
    if (substr(s, k, 1) ~ /[ \t]/) { k--; continue }
    if (!joined(s, k, b)) break
    k -= 2
  }
  return k
}
# cmdpos: the word at j starts a command (b is the opening parenthesis);
# after the ) of a case pattern too, when cs is set. So does a word after
# then, do, else or elif, and after a keyword that takes a command (if,
# while, until, {, !, time, time -p, coproc, and coproc NAME) when that
# keyword itself starts a command, and a function body: the word after f(),
# f ( ) or function f, with or without its (), when f is the name of a
# function being defined.
function cmdpos(s, j, b, cs,   k, e, c, w) {
  k = back(s, j - 1, b)
  if (k <= b) return 1
  c = substr(s, k, 1)
  if (c ~ /[;&|(\n]/ || (c == ")" && cs)) return 1
  if (c == ")") {
    k = back(s, k - 1, b)
    if (k <= b || substr(s, k, 1) != "(") return 0
    if (wordback(s, back(s, k - 1, b), b) == "") return 0
    k = WB_K
    return cmdpos(s, k + 1, b, cs) || fname(s, k + 1, b, cs)
  }
  w = wordback(s, k, b); k = WB_K
  if (fname(s, k + 1, b, cs)) return 1
  if (w == "-p") {
    if (wordback(s, back(s, k, b), b) != "time") return 0
    k = WB_K; w = "time"
  }
  # then, do, else and elif count wherever they stand, since the shell reads
  # them as keywords straight after a compound command too: (...) then,
  # { ...; } then, [[ ... ]] then, ((...)) then, for ((...)) do and for x do.
  if (w ~ /^(then|do|else|elif)$/) return 1
  if (w ~ /^(if|while|until|[{]|!|time|coproc)$/) return cmdpos(s, k + 1, b, cs)
  # coproc NAME compound-command: bash reads the word after coproc and one
  # more word as a keyword, so in coproc C { or coproc C case the { or case
  # starts a command when coproc does.
  e = back(s, k, b)
  if (e == k || e <= b) return 0
  return wordback(s, e, b) == "coproc" && cmdpos(s, WB_K + 1, b, cs)
}
# fname: the word at j follows the keyword function, and that keyword starts
# a command, so the word is the name of a function being defined.
function fname(s, j, b, cs,   k) {
  k = back(s, j - 1, b)
  if (k == j - 1 || k <= b) return 0
  return wordback(s, k, b) == "function" && cmdpos(s, WB_K + 1, b, cs)
}
function closer(s, n, j,   op, cl, depth, dq, ch, k, b, ar, nh, hl, hd, cs, cm, cd, ps, w, e, line) {
  op = substr(s, j, 1); cl = (op == "(") ? ")" : "}"; depth = 0; dq = 0; b = j
  # $(( )) is arithmetic: a << there is a shift, and there is no case.
  ar = (op == "(" && substr(s, j + 1, 1) == "(")
  nh = 0; cs = 0; ps = 0
  while (j <= n) {
    ch = substr(s, j, 1)
    if (ch == "\\") { j += 2; continue }
    if (ch == "`") { j = tick(s, n, j); if (!j) return 0; j++; continue }
    if (ch == "$" && (substr(s, j + 1, 1) == "(" || substr(s, j + 1, 1) == "{")) {
      j = closer(s, n, j + 1); if (!j) return 0; j++; continue
    }
    if (dq) { if (ch == "\"") dq = 0; j++; continue }
    if (ch == "\"") { dq = 1; j++; continue }
    if (ch == "$" && substr(s, j + 1, 1) == "\047") { j = tick(s, n, j + 1); if (!j) return 0; j++; continue }
    if (ch == "\047") {
      k = index(substr(s, j + 1), "\047"); if (!k) return 0
      j += k + 1; continue
    }
    # A # opens a comment at the start of a word: after a blank, an
    # operator or the ( itself, past any backslash-newline (echo a\ then a
    # newline then #b is echo a#b).
    if (ch == "#" && op == "(" && substr(s, prevc(s, j, b), 1) ~ /[ \t\n;&|(]/) {
      k = index(substr(s, j), "\n"); if (!k) return 0
      j += k - 1; CMT[j] = 1; continue
    }
    if (op == "(" && !ar) {
      # A heredoc: note its delimiter, and at the end of the line skip its
      # body, up to the delimiter alone on a line.
      if (ch == "<" && substr(s, j + 1, 1) == "<") {
        if (substr(s, j + 2, 1) == "<") { j += 3; continue }
        j += 2; nh++; hd[nh] = 0
        if (substr(s, j, 1) == "-") { hd[nh] = 1; j++ }
        while (substr(s, j, 1) == " " || substr(s, j, 1) == "\t") j++
        w = ""
        while (j <= n) {
          ch = substr(s, j, 1)
          if (ch ~ /[ \t\n;&|<>()]/) break
          # A backslash-newline is deleted, so <<E then a backslash-newline
          # then OF reads as <<EOF (issue 217).
          if (ch == "\\" && substr(s, j + 1, 1) == "\n") { j += 2; continue }
          if (ch == "\\") { w = w substr(s, j + 1, 1); j += 2; continue }
          if (ch == "\047" || ch == "\"") {
            k = index(substr(s, j + 1), ch); if (!k) return 0
            w = w substr(s, j + 1, k - 1); j += k + 1; continue
          }
          w = w ch; j++
        }
        hl[nh] = w; continue
      }
      if (ch == "\n" && nh) {
        j++
        for (k = 1; k <= nh; k++) {
          do {
            if (j > n) return 0
            e = index(substr(s, j), "\n")
            line = e ? substr(s, j, e - 1) : substr(s, j)
            j = e ? j + e : n + 1
            if (hd[k]) sub(/^\t+/, "", line)
          } while (line != hl[k])
        }
        CMT[j - 1] = 1; nh = 0; continue
      }
      # case: from in, each pattern up to its ) (after an optional (), then
      # its commands up to ;; ;& or ;;&, until esac.
      if (cs && cm[cs] == "p" && ps) {
        if (ch == " " || ch == "\t" || ch == "\n") { j++; continue }
        if ((k = kw(s, n, j, "esac"))) { cs--; j = k; continue }
        ps = 0
        if (ch == "(") { j++; continue }
      }
      if (cs && cm[cs] == "p" && ch == ")" && depth == cd[cs]) { cm[cs] = "b"; j++; continue }
      if (cs && cm[cs] == "b") {
        if (ch == ";" && (substr(s, j + 1, 1) == ";" || substr(s, j + 1, 1) == "&")) {
          j += 2; if (substr(s, j, 1) == "&") j++
          cm[cs] = "p"; ps = 1; continue
        }
        if ((k = kw(s, n, j, "esac")) && cmdpos(s, j, b, cs)) { cs--; j = k; continue }
      }
      if (cs && cm[cs] == "w" && (k = kw(s, n, j, "in"))) { cm[cs] = "p"; ps = 1; j = k; continue }
      if ((k = kw(s, n, j, "case")) && cmdpos(s, j, b, cs)) { cs++; cm[cs] = "w"; cd[cs] = depth; j = k; continue }
    }
    if (ch == op) depth++
    else if (ch == cl) { depth--; if (depth == 0) return j }
    j++
  }
  return 0
}'

# --- reading a command as the shell splits it ---------------------------------
#
# segments() drops quotes, so it can't tell where a quoted body ends. The reply
# checks below read the command with scan_text instead, which splits words the
# way the shell does: single and double quotes, backslashes, $(...), backticks
# and heredocs. Commands are numbered from 0, split at ; & | ( ) and newlines.
# It prints one line per item, fields cut by tabs, words escaped (see esc):
#   W <cmd> <flags> :<word>       a word
#   R <cmd> <flags> :<path>       the target of >, >|, &>, >&file or <> (A: of >>)
#   T <cmd> <start> <end>         that target's place in the text (after each
#                                 R or A line)
#   L <cmd>                       the command reads a file through < or <(...)
#   H <cmd>                       the command has a heredoc or a here-string
#   X <cmd>                       one of them the shell expands: an unquoted
#                                 heredoc with $, a backtick or \ in its body,
#                                 or a here-string with an expansion
#   S <cmd> <flags> :<word>       a here-string's word
#   B <cmd> <start> <end>         a heredoc's body (its lines before the
#                                 delimiter) or a here-string's word
#   Y <cmd> :<body>               a heredoc's body, after that command's
#                                 B line (after a later command's words when
#                                 the command pipes into it)
#   Q <cmd> <start> <end>         a word with quotes in it (W lines only)
#   P <cmd>                       the command pipes into the next one
#   U <cmd>                       a word holds a brace expansion ({a,b},
#                                 {1..3}) outside quotes and backslashes, or
#                                 a heredoc body holds one anywhere
#   F <cmd> <kind> <start> <end> <flags> :<key> :<value>
#                                 a gh field: kind f (-f/--raw-field), F
#                                 (-F/--field) or I (--input <path>, no key);
#                                 start and end are the word's place in the text
#   E <cmd> <start> <end> <lead> <glob> <kind> :<word>
#                                 a W or F word the shell may change (its
#                                 first flag is 1); kind is w for a W word,
#                                 else the F kind. lead is 1 when a W word may
#                                 start with - (it opens with an expansion, a
#                                 glob or a brace outside quotes, or with a -);
#                                 glob is 1 when it holds an unquoted *,
#                                 ? or [...] (or, after a $, text that looks
#                                 like one)
#   N <cmd> <start> <end> <n> <changes> :<word>
#                                 the nth word gh api takes as its endpoint:
#                                 not a flag, a flag's value or a field (gh
#                                 takes one, so a second is a flag hidden in
#                                 an expansion, or an error); changes is 1
#                                 when it holds an unquoted glob or brace
#                                 expansion ({owner}, {repo}, {branch} aside)
#   M <cmd> :<method>             the value gh api's -X or --method gives
#   ERR                           a quote or $( ) is never closed
# flags is two digits: the first is 1 when the word has $, a backtick or an
# unquoted * ? [ { (the shell may change it), the second is 1 when it had quotes.
# Heredoc bodies are skipped: they are stdin, not words.
# gh api's one short flag without a value, -i, may lead a group: -iF k=v is -F.
# After gh api, the word after a flag that takes a value (-t, -H, --jq...) is
# that value, even one that reads as a flag: in -t -f x, -f is the template.
# shellcheck disable=SC2016 # awk program, not shell
SCAN_AWK=$MATCH_AWK'
function esc(v,   o, k, ch) {
  o = ""
  for (k = 1; k <= length(v); k++) {
    ch = substr(v, k, 1)
    if (ch == "\\") o = o "\\\\"
    else if (ch == "\n") o = o "\\n"
    else if (ch == "\t") o = o "\\t"
    else o = o ch
  }
  return o
}
# lead: the word may start with - once the shell has changed it: it opens,
# outside quotes, with an expansion, a glob or a brace ({-X,PUT}, [-]-input,
# ?-input), or its text opens with a -. Empty quotes before it add nothing
# to W_uq, so they do not hide the opening.
function lead(   c) {
  c = substr(W_uq, 1, 1)
  return c == "$" || c == "`" || c == "*" || c == "?" || c == "[" || c == "{" || substr(W_val, 1, 1) == "-"
}
# changes: the word holds, outside quotes, a glob or a brace expansion (the
# {owner}, {repo} and {branch} of gh api aside), which the shell may make into
# another word or more words.
function changes(   u) {
  u = W_uq; gsub(/[{](owner|repo|branch)[}]/, "x", u)
  return (u ~ GLOB || u ~ BRACE) ? 1 : 0
}
function newcmd() { idx++; prev = ""; expect = ""; gst = 0; vflag = 0; vm = 0; npos = 0 }
# subst: copy a $..., $(...), ${...} or `...` at i into the word.
function subst(   ch, j) {
  ch = substr(s, i, 1)
  if (ch == "`") {
    j = tick(s, n, i)
    if (!j) return 0
    W_val = W_val substr(s, i, j - i + 1); i = j + 1; return 1
  }
  ch = substr(s, i + 1, 1)
  if (ch == "(" || ch == "{") {
    j = closer(s, n, i + 1)
    if (!j) return 0
    W_val = W_val substr(s, i, j - i + 1); i = j + 1; return 1
  }
  W_val = W_val "$"; i++; return 1
}
# dig: the value of up to max digits of set (01234567 or 0123456789abcdef)
# at i and before lim, read past; ND is how many there were. With low set,
# only the low byte is kept as each digit is read, as the int bash reads it
# into keeps it when it wraps, so a long run of digits stays exact.
function dig(set, max, lim, low,   v, d) {
  v = 0; ND = 0
  while (ND < max && i < lim) {
    d = index(set, tolower(substr(s, i, 1)))
    if (!d) break
    v = v * length(set) + d - 1; ND++; i++
    if (low) v %= 256
  }
  return v
}
# ansic: the rest of a $'...' quote from i, just past its opening, added to
# the word with its escapes decoded as bash does: \a \b \e \E \f \n \r \t
# \v, \\ \047 \" \?, \xHH and \x{H...}, octal \NNN, \uHHHH, \UHHHHHHHH and
# \cX; any other keeps its backslash. A NUL ends the text the quote adds.
# A character past 255 stands as one byte that names nothing, and a \U of
# 0x80000000 or more adds nothing. As in bash,
# the end of the quote is found first, pairing each backslash with the
# character after it, and only then is the text decoded. So in \c followed
# by a backslash and an apostrophe, the apostrophe is paired and does not
# end the quote, though \c then takes the backslash as its argument and
# leaves the apostrophe as text. 0 when the quote is never closed.
function ansic(   c, v, o, k, nul, e) {
  e = tick(s, n, i - 1)
  if (!e) return 0
  nul = 0
  while (i < e) {
    c = substr(s, i, 1); i++
    if (c != "\\") { if (!nul) { W_val = W_val c; W_uq = W_uq "q" } continue }
    c = substr(s, i, 1); i++
    v = -1; o = ""
    if (c == "x") {
      if (substr(s, i, 1) == "{") {
        # Any number of digits, the low byte kept; none is a NUL.
        i++; v = dig("0123456789abcdef", e, e, 1)
        if (i < e && substr(s, i, 1) == "}") i++
      } else {
        v = dig("0123456789abcdef", 2, e)
        if (!ND) { v = -1; o = "\\x" }
      }
    }
    else if (c == "u" || c == "U") {
      v = dig("0123456789abcdef", c == "u" ? 4 : 8, e)
      if (!ND) { v = -1; o = "\\" c }
      # bash adds nothing for a value of 0x80000000 or more.
      else if (v >= 2147483648) v = -1
    }
    else if (c ~ /[0-7]/) { i--; v = dig("01234567", 3, e) % 256 }
    else if (c == "c") {
      if (i >= e) o = "\\c"
      else {
        c = substr(s, i, 1); i++
        # bash reads \c\\ as one control character.
        if (c == "\\" && i < e && substr(s, i, 1) == "\\") i++
        # bash takes the low five bits of the byte (its upper case, which
        # keeps them), so @, a space, and the bytes 0x80, 0xA0, 0xC0 and 0xE0
        # (the first byte of some UTF-8 characters) are a NUL. Before 0x01 or
        # 0x7F, which bash quotes inside with a 0x01, \c takes that 0x01 and
        # the byte stays as text.
        if (c == "?") v = 127
        else if (c == "\001" || c == "\177") { v = 1; i-- }
        else {
          if (BYTES == "") for (k = 1; k < 256; k++) BYTES = BYTES sprintf("%c", k)
          k = index(BYTES, c); v = k ? k % 32 : 1
        }
      }
    }
    else if (c == "a") v = 7
    else if (c == "b") v = 8
    else if (c == "e" || c == "E") v = 27
    else if (c == "f") v = 12
    else if (c == "n") v = 10
    else if (c == "r") v = 13
    else if (c == "t") v = 9
    else if (c == "v") v = 11
    else if (c == "\\" || c == "\047" || c == "\"" || c == "?") o = c
    else o = "\\" c
    if (v == 0) nul = 1
    else if (v > 0) o = sprintf("%c", v < 256 ? v : 255)
    if (nul) continue
    W_val = W_val o
    for (k = 1; k <= length(o); k++) W_uq = W_uq "q"
  }
  i = e + 1
  return 1
}
# readword: read the word at i into W_val, W_start, W_end, W_exp, W_quoted.
function readword(   ch, nx, q, m) {
  W_start = i; W_val = ""; W_uq = ""; W_exp = 0; W_quoted = 0; q = 0
  while (i <= n) {
    ch = substr(s, i, 1)
    if (q == 0) {
      if (ch == " " || ch == "\t" || ch == "\n" || ch == ";" || ch == "&" || ch == "|" || ch == "(" || ch == ")" || ch == "<" || ch == ">") break
      if (ch == "\\") {
        nx = substr(s, i + 1, 1)
        if (nx == "\n") { i += 2; continue }
        W_quoted = 1; W_val = W_val nx; W_uq = W_uq "q"; i += 2; continue
      }
      if (ch == "\047") { q = 1; W_quoted = 1; i++; continue }
      if (ch == "\"") { q = 2; W_quoted = 1; i++; continue }
      # $'...': a quote with backslash escapes, decoded as bash does.
      if (ch == "$" && substr(s, i + 1, 1) == "\047") {
        W_quoted = 1; i += 2
        if (!ansic()) return 0
        continue
      }
      if (ch == "$" || ch == "`") { W_exp = 1; m = length(W_val); if (!subst()) return 0; W_uq = W_uq substr(W_val, m + 1); continue }
      if (ch == "*" || ch == "?" || ch == "[" || ch == "{") W_exp = 1
      W_val = W_val ch; W_uq = W_uq ch; i++; continue
    }
    if (q == 1) { if (ch == "\047") q = 0; else { W_val = W_val ch; W_uq = W_uq "q" } i++; continue }
    if (ch == "\"") { q = 0; i++; continue }
    if (ch == "\\") {
      nx = substr(s, i + 1, 1)
      if (nx == "\n") { i += 2; continue }
      if (nx == "$" || nx == "`" || nx == "\"" || nx == "\\") { W_val = W_val nx; W_uq = W_uq "q"; i += 2; continue }
      W_val = W_val ch; W_uq = W_uq "q"; i++; continue
    }
    if (ch == "$" || ch == "`") { W_exp = 1; m = length(W_val); if (!subst()) return 0; W_uq = W_uq substr(W_val, m + 1); continue }
    W_val = W_val ch; W_uq = W_uq "q"; i++
  }
  if (q != 0) return 0
  W_end = i - 1
  return 1
}
# skip_heredocs: from i, the start of the line after <<, skip each body.
function skip_heredocs(   k, j, line, b, e) {
  for (k = 1; k <= nh; k++) {
    b = i; e = n
    while (i <= n) {
      j = index(substr(s, i), "\n")
      e = i - 1
      if (j == 0) { line = substr(s, i); i = n + 1 } else { line = substr(s, i, j - 1); i += j }
      if (hdash[k]) sub(/^\t+/, "", line)
      if (line == hdel[k]) break
      e = i - 1
      if (!hq[k] && !hx[k] && line ~ /[$`\\]/) { print "X\t" hidx[k]; hx[k] = 1 }
      if (line ~ BRACE) print "U\t" hidx[k]
    }
    if (e >= b) { print "B\t" hidx[k] "\t" b "\t" e; print "Y\t" hidx[k] "\t:" esc(substr(s, b, e - b + 1)) }
  }
  nh = 0
}
{ s = s $0 "\n" }
END {
  # A brace expansion; ${x,} changes case and is not one.
  BRACE = "(^|[^$])[{][^{}]*(,|[.][.])[^{}]*[}]"
  # A pattern bash may expand into file names: * or ?, or a [...] class.
  GLOB = "[*?]|[[].*[]]"
  n = length(s); i = 1; idx = 0; prev = ""; expect = ""; nh = 0
  while (i <= n) {
    c = substr(s, i, 1)
    if (c == " " || c == "\t") { i++; continue }
    if (c == "\\" && substr(s, i + 1, 1) == "\n") { i += 2; continue }
    if (c == "\n") { i++; if (nh > 0) skip_heredocs(); newcmd(); continue }
    if (c == "#") { j = index(substr(s, i), "\n"); i = (j == 0) ? n + 1 : i + j - 1; continue }
    if (c == "&" && substr(s, i + 1, 1) == ">") {
      i += 2; expect = "R"
      if (substr(s, i, 1) == ">") { i++; expect = "A" }
      continue
    }
    if (c == ";" || c == "&" || c == "(" || c == ")") {
      if ((c == "&" || c == ";") && substr(s, i + 1, 1) == c) i++
      i++; newcmd(); continue
    }
    if (c == "|") {
      if (substr(s, i + 1, 1) == "|") { i += 2; newcmd(); continue }
      if (substr(s, i + 1, 1) == "&") i++
      print "P\t" idx; i++; newcmd(); continue
    }
    if (c == ">") {
      i++; d = substr(s, i, 1); expect = "R"
      if (d == ">") { i++; expect = "A" }
      else if (d == "|") i++
      else if (d == "&") { i++; expect = "G" }
      continue
    }
    if (c == "<") {
      if (substr(s, i + 1, 1) == "<") {
        print "H\t" idx
        if (substr(s, i + 2, 1) == "<") { i += 3; expect = "S"; continue }
        i += 2; dash = 0
        if (substr(s, i, 1) == "-") { dash = 1; i++ }
        while (substr(s, i, 1) == " " || substr(s, i, 1) == "\t") i++
        if (!readword()) { print "ERR"; exit }
        nh++; hdel[nh] = W_val; hdash[nh] = dash; hq[nh] = W_quoted; hidx[nh] = idx; hx[nh] = 0
        continue
      }
      print "L\t" idx
      i++; d = substr(s, i, 1)
      if (d == "(") continue
      if (d == ">") { i++; expect = "R"; continue }
      if (d == "&") i++
      expect = "D"; continue
    }
    if (!readword()) { print "ERR"; exit }
    if (W_end < W_start) continue
    if (W_uq ~ BRACE) print "U\t" idx
    # The 2 in 2>file is a descriptor, not a word.
    if (!W_quoted && W_val ~ /^[0-9]+$/ && (substr(s, i, 1) == ">" || substr(s, i, 1) == "<")) continue
    fl = W_exp "" W_quoted
    if (expect == "R" || expect == "A") { print expect "\t" idx "\t" fl "\t:" esc(W_val); print "T\t" idx "\t" W_start "\t" W_end; expect = ""; continue }
    if (expect == "S") {
      print "S\t" idx "\t" fl "\t:" esc(W_val)
      print "B\t" idx "\t" W_start "\t" W_end
      if (W_exp) print "X\t" idx
      expect = ""; continue
    }
    if (expect == "D") { expect = ""; continue }
    # >&word: a descriptor (2, -) or, like &>, a file.
    if (expect == "G") { expect = ""; if (W_val !~ /^([0-9]+|-)$/) { print "R\t" idx "\t" fl "\t:" esc(W_val); print "T\t" idx "\t" W_start "\t" W_end } continue }
    g = W_val
    if (g ~ /^-i+[fF]/) sub(/^-i+/, "-", g)
    if (vflag) {
      vflag = 0; prev = ""
      if (vm) print "M\t" idx "\t:" esc(W_val)
      vm = 0
      print "W\t" idx "\t" fl "\t:" esc(W_val)
      if (W_quoted) print "Q\t" idx "\t" W_start "\t" W_end
      if (W_exp) print "E\t" idx "\t" W_start "\t" W_end "\t" lead() "\t" (W_uq ~ GLOB) "\tw\t:" esc(W_val)
      continue
    }
    kind = ""; rest = g
    if (prev == "-f" || prev == "--raw-field") kind = "f"
    else if (prev == "-F" || prev == "--field") kind = "F"
    else if (prev == "--input") kind = "I"
    else if (g ~ /^--raw-field=/) { kind = "f"; rest = substr(g, 13) }
    else if (g ~ /^--field=/) { kind = "F"; rest = substr(g, 9) }
    else if (g ~ /^--input=/) { kind = "I"; rest = substr(g, 9) }
    else if (g ~ /^-[fF]./) { kind = (substr(g, 2, 1) == "f") ? "f" : "F"; rest = substr(g, 3); sub(/^=/, "", rest) }
    if (kind == "I") {
      print "F\t" idx "\tI\t" W_start "\t" W_end "\t" fl "\t:\t:" esc(rest); prev = ""
      if (W_exp) print "E\t" idx "\t" W_start "\t" W_end "\t0\t" (W_uq ~ GLOB) "\tI\t:" esc(W_val)
      continue
    }
    if (kind != "" && index(rest, "=") > 0) {
      j = index(rest, "=")
      print "F\t" idx "\t" kind "\t" W_start "\t" W_end "\t" fl "\t:" esc(substr(rest, 1, j - 1)) "\t:" esc(substr(rest, j + 1))
      if (W_exp) print "E\t" idx "\t" W_start "\t" W_end "\t0\t" (W_uq ~ GLOB) "\t" kind "\t:" esc(W_val)
      prev = ""; continue
    }
    print "W\t" idx "\t" fl "\t:" esc(W_val)
    if (W_quoted) print "Q\t" idx "\t" W_start "\t" W_end
    if (W_exp) print "E\t" idx "\t" W_start "\t" W_end "\t" lead() "\t" (W_uq ~ GLOB) "\tw\t:" esc(W_val)
    # gst: 1 after gh, 2 after gh api. A field flag whose value has no = still
    # takes this word as its value.
    if (gst == 2 && kind != "" && rest == g) { prev = ""; continue }
    if (gst == 2 && g !~ /^-/) { npos++; print "N\t" idx "\t" W_start "\t" W_end "\t" npos "\t" changes() "\t:" esc(W_val) }
    else if (gst == 1 && W_val == "api") gst = 2
    else if (gst == 0 && (W_val == "gh" || W_val ~ /\/gh$/)) gst = 1
    if (gst == 2 && g ~ /^-i*X./) { mv = g; sub(/^-i*X=?/, "", mv); print "M\t" idx "\t:" esc(mv) }
    else if (gst == 2 && g ~ /^--method=/) print "M\t" idx "\t:" esc(substr(g, 10))
    if (gst == 2 && g ~ /^(-i*[HqtpX]|--(header|jq|template|preview|method|hostname|cache))$/) { vflag = 1; vm = (g ~ /^(-i*X|--method)$/) }
    prev = g
  }
}'
TAB=$(printf '\t')
# SCAN_UNESC: unesc(v), a scan word as the shell sees it, on one line: what
# esc wrote as \\ back to a backslash, a newline or tab as a space.
# shellcheck disable=SC2016 # awk program, not shell
SCAN_UNESC='
function unesc(v,   o, k, c) {
  o = ""
  for (k = 1; k <= length(v); k++) {
    c = substr(v, k, 1)
    if (c == "\\") { k++; c = substr(v, k, 1); if (c == "n" || c == "t") c = " " }
    o = o c
  }
  return o
}'
SCAN=""
SCANNED=0
# scan_text: SCAN holds TEXT read by SCAN_AWK. 1 when a quote is never closed.
scan_text() {
  if [ "$SCANNED" = 0 ]; then
    SCAN=$(printf '%s\n' "$TEXT" | LC_ALL=C awk "$SCAN_AWK")
    SCANNED=1
  fi
  ! printf '%s\n' "$SCAN" | grep -qx ERR
}
# scan_lines <awk condition>: the SCAN lines that match, fields $1, $2, ...
scan_lines() { printf '%s\n' "$SCAN" | LC_ALL=C awk -F "$TAB" "$1"; }
scan_has() { [ -n "$(scan_lines "\$1 == \"$1\" && \$2 == \"$2\"")" ]; }
# unesc <:escaped>: the word as the shell sees it.
unesc() { printf '%b' "${1#:}"; }
# text_without <start> <end>: TEXT with those characters cut, in the same
# units SCAN_AWK counted them in.
text_without() {
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v a="$1" -v b="$2" '{ s = s $0 "\n" } END { printf "%s", substr(s, 1, a - 1) " " substr(s, b + 1) }'
}

# cut_spans <spans>: TEXT with each span ("<start> <end>" a line, in order,
# in SCAN_AWK's units) cut to a space.
cut_spans() {
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v spans="$1" '{ s = s $0 "\n" } END {
      n = split(spans, p, /[ \n]+/); o = ""; at = 1
      for (k = 1; k < n; k += 2) {
        if (p[k] < at) continue
        o = o substr(s, at, p[k] - at) " "; at = p[k + 1] + 1
      }
      printf "%s", o substr(s, at) }'
}

# FILE_TEXT, FILE_SEGS: TEXT with the body of each heredoc to cat or tee cut
# (written_text_cut), and its segments; FILE_SEGS stays empty when nothing is
# cut. Such a body is text for a file, not commands (issue 229: a review
# summary that quotes git checkout, or names .github/workflows beside the
# loop-review marker).
FILE_TEXT="" FILE_SEGS="" FILE_TEXT_SET=0
# written_text_cut: sets both, once. A body with a $( ), ${ or backtick the
# shell runs is kept, and so is every body unless stores_only passes.
# shellcheck disable=SC2016 # awk program, not shell
written_text_cut() {
  local cut
  [ "$FILE_TEXT_SET" = 0 ] || return 0
  FILE_TEXT_SET=1 FILE_TEXT=$TEXT
  case "$TEXT" in *'<<'*) ;; *) return 0 ;; esac
  scan_text || return 0
  cut=$(cut_spans "$(scan_lines '
      $1 == "W" && !($2 in w) && substr($4, 2) !~ /^[A-Za-z_][A-Za-z0-9_]*=/ { w[$2] = substr($4, 2) }
      $1 == "X" { x[$2] = 1 }
      $1 == "B" { b = $3 " " ($4 - 1) }
      $1 == "Y" && (w[$2] == "cat" || w[$2] == "tee") && !(($2 in x) && $3 ~ /[$][({]|`/) { print b }')")
  [ "$cut" != "$TEXT" ] && stores_only "$cut" || return 0
  FILE_TEXT=$cut FILE_SEGS="$NL$(segments "$cut")$NL"
}
# stores_only <text>: no command in the text, TEXT with data cut, could run
# that data: each is on a short list that only reads, prints or stores files,
# so a shell, an interpreter, a file run by its path or anything else fails
# it (cat > x.sh <<'EOF' ... EOF, then bash x.sh). So does what makes git or
# gh run a file: a write to a hooks folder or git's config (the user's, the
# repo's or a submodule's), or a GIT_*, editor or browser variable
# (GIT_EXTERNAL_DIFF, GH_EDITOR). So do gh config and gh alias, which set what
# gh runs, and gh codespace, which runs its words in the codespace. So does a
# cat that may not be the cat binary (cat_may_run), and an unquoted heredoc
# line that ends in a backslash, since the shell joins the next line to it,
# the delimiter too, and the scan doesn't.
# shellcheck disable=SC2016 # awk programs, not shell
stores_only() {
  [ -z "$(scan_lines '$1 == "X" { x[$2] = 1 } $1 == "Y" && ($2 in x) && $3 ~ /\\\\\\n/')" ] || return 1
  # The delimiter each heredoc ends with is left as a segment of its own, and
  # so are the options or the redirect after a $( ).
  segments "$1" | awk -v ok="$READ_ONLY_CMDS mkdir mktemp touch cd tee set gh " '
    /(^| )gh (config|alias|codespace|cs) / || /(^|[^A-Za-z0-9_])(GIT_[A-Z_]*|([A-Z]+_)?(EDITOR|BROWSER)|VISUAL)=/ || /(^(tee|cd) (.*[ \/])?|[=>] ?([^ ]*\/)?)(\.?(git)?hooks(\/| |$)|\.husky|\.git(\/config|\/modules| |$)|\.gitconfig|\.config\/git( |$)|git\/config( |$))/ { bad = 1; exit }
    { sub(/^([A-Za-z_][A-Za-z0-9_]*=[^ ]*( |$))+/, "") }
    $0 == "" { next }
    $0 in delim { delete delim[$0]; next }
    !index(ok, " " $1 " ") && !/^-|^>+ ?[^ ]+$/ && !/^git (-C [^ ]+ )?(add|commit|status|diff|log|show|rev-parse)( |$)/ { bad = 1; exit }
    { gsub(/<<</, " "); while (match($0, /<<-? ?[^ <>]+/)) { d = substr($0, RSTART, RLENGTH); sub(/^<<-? ?/, "", d); delim[d] = 1; $0 = substr($0, RSTART + RLENGTH) } }
    END { exit bad }' || return 1
  ! cat_may_run "$1"
}
# only_written <segment>: the segment is only in a body written_text_cut cut,
# so the shell never runs it.
only_written() {
  written_text_cut
  [ -n "$FILE_SEGS" ] || return 1
  case "$FILE_SEGS" in *"$NL$1$NL"*) return 1 ;; esac
  return 0
}
# only_data <segment>: the same, for what gh_args_cut run cuts: also the
# quoted words of gh, echo, printf, grep and jq (gh api ... -f body="$(cat
# <<'EOF' ... EOF)", grep 'git checkout main' README.md). A segment that lost
# only some of its words counts, so this is for git commands, whose own words
# are never cut.
RUN_SEGS="" RUN_SEGS_SET=0
only_data() {
  local cut
  if [ "$RUN_SEGS_SET" = 0 ]; then
    RUN_SEGS_SET=1
    if scan_text; then
      cut=$(gh_args_cut run)
      [ "$cut" != "$TEXT" ] && stores_only "$cut" && RUN_SEGS="$NL$(segments "$cut")$NL"
    fi
  fi
  [ -n "$RUN_SEGS" ] || return 1
  case "$RUN_SEGS" in *"$NL$1$NL"*) return 1 ;; esac
  return 0
}

# gh_data_text: the text uses_history reads. In a plain command (plain_cmd),
# what gh only sends is data, never run, so it is cut: the -f, -F and
# --input values, quoted words and heredoc or here-string of each command
# whose first word is gh, and the quoted words and heredoc of an echo,
# printf or cat (cmd_inline_words) piped into one. A reply whose body says
# "history -s" or names histchars then passes. The same goes for a command
# that is plain but for -f values whose substitutions the hook accepts
# (no_file_from_expansions), such as -f body="Fixed in $(git rev-parse
# HEAD)": those are cut too, but each $(...), ${...} or backtick in them is
# kept, since the shell runs it. A heredoc body's last newline is kept, so
# its delimiter line still reads as one. Otherwise it is REST.
# shellcheck disable=SC2016 # awk conditions, not shell
gh_data_text() {
  local k spans="" plain=1
  scan_text || { printf '%s\n' "$REST"; return; }
  if ! plain_cmd; then
    no_file_from_expansions || { printf '%s\n' "$REST"; return; }
    plain=0
  fi
  for k in $(scan_lines '$1 == "W" && !($2 in seen) { seen[$2] = 1; if ($4 == ":gh") print $2 }'); do
    spans="$spans$(scan_lines "\$2 == \"$k\" && (\$1 == \"F\" || \$1 == \"B\" || \$1 == \"Q\") { print (\$1 == \"F\") ? \$4 \" \" \$5 : \$3 \" \" (\$4 - (\$1 == \"B\")) }")
"
    if [ "$k" -gt 0 ] && scan_has P "$((k - 1))" && cmd_inline_words "$((k - 1))"; then
      spans="$spans$(scan_lines "\$2 == \"$((k - 1))\" && (\$1 == \"B\" || \$1 == \"Q\") { print \$3, \$4 - (\$1 == \"B\") }")
"
    fi
  done
  spans=$(printf '%s' "$spans" | grep . | sort -n -k1,1)
  if [ "$plain" = 1 ]; then cut_spans "$spans"; return; fi
  fvals_cut "$spans" "$(scan_lines '$1 == "F" && $3 == "f" { print $4 }')" || printf '%s\n' "$REST"
}

# opens_with_relabel: true when the text on stdin opens, after any space, with
# a re-label marker. It uses the same jq test as relabel in cold-review's
# lib/cold-reviews.jq, so the two agree on what space may come first.
# review-threads.sh reads a marker only at the start of a reply, so a reply
# that mentions one later passes.
opens_with_relabel() {
  jq -Rse 'test("^\\s*\\*\\*now (non-)?blocking\\*\\*")' >/dev/null 2>&1
}

# has_marker: true when the text on stdin carries a re-label marker anywhere.
has_marker() { grep -Fq -e '**now non-blocking**' -e '**now blocking**'; }

# braces_unquoted <text>: true when the text holds a brace expansion the shell
# runs: a word with {a,b} or {1..3} outside quotes and backslashes (U lines of
# SCAN_AWK), so jq '{id,url}' or grep -E 'a{1,3}' doesn't count. A heredoc
# body counts anywhere, since a shell may read it as commands. When a quote
# or $( ) is never closed, any brace expansion in the text counts.
braces_unquoted() {
  local scan
  scan=$(printf '%s\n' "$1" | LC_ALL=C awk "$SCAN_AWK")
  if printf '%s\n' "$scan" | grep -qx ERR; then
    segments "$1" | grep -Eq '(^|[^$])[{][^{} ]*(,|[.][.])[^{} ]*[}]'
    return
  fi
  printf '%s\n' "$scan" | grep -q '^U'
}

# uses_history <text>: true when the text turns on bash's history list or
# history expansion, or reruns a line from it. Then a later line such as
# ^old^new^, !!:s/old/new/ or fc -s old=new runs a command the hook never
# read, so a reply's body can be built after the checks. It counts: set,
# shopt or bash/sh with -o history or -o histexpand, or a flag group holding
# H; bash/sh with a flag group holding i (an interactive shell has both on);
# shopt naming history; any word naming histchars, histexpand or SHELLOPTS;
# fc or history as a command; a flag or -o name the shell expands ($ or
# a backtick); and words the shell builds: a brace expansion ({set,},
# -{H,}, {hist,}chars) outside quotes anywhere (braces_unquoted), or a
# pattern (* ? [) as a command word. A
# command word is the first in a segment, or the one after a variable
# assignment, a redirect and its target, a keyword (if, elif, while, until,
# then, do, else, !, {), a word that runs the next one (env, command, eval,
# exec, time, trap...) and its flags, or a flag group ending in c, so prose
# such as "keeps history" in a body doesn't count. A trap's string runs later,
# so its first word is a command word too. The text goes
# through segments, after >&file is written as >file, which segments
# would read as a plain word.
# shellcheck disable=SC2016 # awk program, not shell
uses_history() {
  braces_unquoted "$1" && return 0
  segments "$(printf '%s\n' "$1" | sed -E 's/>&([[:space:]]*[^0-9[:space:]-])/>\1/g')" | LC_ALL=C awk '
    {
      gsub(/[<>]+/, " < "); n = split($0, w, " "); mode = ""; arg = 0; cmd = 1; wrap = 0; tgt = 0
      for (k = 1; k <= n; k++) {
        x = w[k]
        if (x ~ /histchars|histexpand|SHELLOPTS/) found = 1
        # A redirect and its target leave the command word where it was.
        if (x == "<") { tgt = 1; continue }
        if (tgt) { tgt = 0; continue }
        c = cmd; cmd = (x ~ /^-[A-Za-z]*c$/)
        if (c) {
          if (x == "fc" || x == "history") found = 1
          if (x ~ /^[A-Za-z_][A-Za-z0-9_]*(\[[^=]*\])?[+]?=/ || (wrap && x ~ /^-/)) { cmd = 1; continue }
          if (x ~ /^((.*\/)?(env|command|builtin|eval|exec|time|sudo|nohup|xargs|coproc|trap)|if|elif|while|until|then|do|else|!|[{])$/) { cmd = 1; wrap = 1; continue }
          if (x ~ /[*?]/ || (x ~ /[[]/ && x != "[" && x != "[[")) found = 1
          wrap = 0
        }
        if (mode != "") {
          if (arg) { if (arg == 1 && (x == "history" || x ~ /[$`]/)) found = 1; arg = 0; continue }
          if (x ~ /^[-+]/ && x ~ /[$`]/) { found = 1; continue }
          if (x ~ /^-[A-Za-z]+$/) {
            if (mode != "shopt" && x ~ /H/) found = 1
            if (mode != "set" && mode != "shopt" && x ~ /i/) found = 1
            if (x ~ /o$/) arg = 1; else if (x ~ /O$/) arg = 2
            continue
          }
          if (x ~ /^[+][A-Za-z]+$/) { if (x ~ /[oO]$/) arg = 2; continue }
          if (x == "--rcfile" || x == "--init-file") { arg = 2; continue }
          if (x ~ /^--./) continue
          if (mode == "shopt" && x == "history") { found = 1; continue }
          mode = ""
        }
        if (x ~ /^(set|shopt|(.*\/)?(ba)?sh)$/) { mode = x; sub(/.*\//, "", mode); arg = 0 }
      }
    }
    END { exit !found }'
}

# marker_in_cmd: true when the command carries a re-label marker anywhere:
# in its text, or in its words as the shell reads them, each command's words
# joined by a space as echo joins them ('**now'' blocking**', echo '**now'
# 'blocking**'). Used where the reply's body can't be read before it runs.
# shellcheck disable=SC2016 # awk program, not shell
marker_in_cmd() {
  printf '%s\n' "$CMD" | has_marker && return 0
  scan_text || true
  printf '%b' "$(scan_lines '$1 == "W" || $1 == "S" { o[$2] = o[$2] " " substr($4, 2) } END { for (k in o) print o[k] }')" | has_marker
}

# cmd_inline <cmd>: the command's output is its words as marker_in_cmd reads
# them, and nothing else in the text can change what it runs
# (only_writes_and_gh).
cmd_inline() { only_writes_and_gh && cmd_inline_words "$1"; }

# cmd_inline_words <cmd>: the command alone is one of these: echo (or echo -n)
# with no backslash, since some shells' echo reads escapes; printf with one
# argument and no \ or %, which would turn into other text; or a bare cat fed
# by a heredoc or here-string the shell doesn't expand. Nothing the shell
# expands, in any case.
cmd_inline_words() {
  local k=$1 t c fl w v first="" ffl="" args=0
  scan_has L "$k" && return 1
  scan_has X "$k" && return 1
  while IFS=$TAB read -r t c fl w; do
    [ -n "$t" ] || continue
    v=$(unesc "$w")
    if [ -z "$ffl" ]; then first=$v; ffl=$fl; continue; fi
    case "$fl" in 1?) return 1 ;; esac
    case "$v" in *\\*) return 1 ;; esac
    case "$first:$args:$v" in
      echo:0:-n) continue ;;
      echo:0:-*|printf:0:-*) return 1 ;;
      printf:*:*%*) return 1 ;;
    esac
    args=$((args + 1))
  done <<WORDS_EOF
$(scan_lines "\$1 == \"W\" && \$2 == \"$k\"")
WORDS_EOF
  case "$ffl" in 1?) return 1 ;; esac
  case "$first" in
    echo) return 0 ;;
    printf) [ "$args" = 1 ] ;;
    cat) [ "$args" = 0 ] && scan_has H "$k" ;;
    *) return 1 ;;
  esac
}

# only_writes_and_gh: every command in the text is one cmd_inline_words
# accepts, but for one gh call. Anything else (source, eval, hash, export, a
# function) could change what echo, printf or cat run, so no stdin written in
# the command is trusted. A -f or -F word outside the gh call counts as
# anything else: cmd_inline_words reads only plain words.
ONLY_WRITES=""
# shellcheck disable=SC2016 # awk program, not shell
only_writes_and_gh() {
  local k ghs=0
  if [ -z "$ONLY_WRITES" ]; then
    ONLY_WRITES=yes
    for k in $(scan_lines '($1 == "W" || $1 == "F") && !($2 in seen) { seen[$2] = 1; print $2 }'); do
      if [ "$(unesc "$(scan_lines "\$1 == \"W\" && \$2 == \"$k\" { print \$4; exit }")")" = gh ]; then
        ghs=$((ghs + 1)); [ "$ghs" = 1 ] && continue
      elif ! scan_has F "$k" && cmd_inline_words "$k"; then continue
      fi
      ONLY_WRITES=no; break
    done
  fi
  [ "$ONLY_WRITES" = yes ]
}

# json_escapes: the command holds a JSON \u escape, which gh reads in an
# --input body as another character: \u002a is a *.
json_escapes() { printf '%s\n' "$CMD" | grep -q '\\u'; }

# names_file <flags> <word> <file name>: the word may name the file. A word
# the shell may change could name anything.
names_file() {
  case "$1" in 1?) return 0 ;; esac
  case "$2" in "$3"|*/"$3"|*[=:]"$3") return 0 ;; esac
  return 1
}

# file_rewritten <path> <cmd>: some command in this one may change the file,
# so what the hook reads now may not be what gh posts. Beside the gh call
# <cmd>, only commands that read or delete files are trusted (READ_ONLY_CMDS);
# any other (cp, sed -i, curl -o, another gh command...) counts, and so do a
# redirect into the file (or a link to it) and a $(...), backtick or <(...)
# anywhere, which runs before gh reads it. Order doesn't matter: a loop can run a later command
# first.
READ_ONLY_CMDS=" cat head tail wc ls grep jq diff test true echo printf pwd date rm rmdir unlink "
# shellcheck disable=SC2016 # awk conditions, not shell
file_rewritten() {
  printf '%s\n' "$CMD" | grep -Eq '\$\(|`|[<>]\(' && return 0
  redirect_names "$1" && return 0
  others_read_only "$2" || return 0
  return 1
}

# redirect_names <path>: a redirect in the command (> or >>) may write the
# file, by its name or through a link to it.
# shellcheck disable=SC2016 # awk conditions, not shell
redirect_names() {
  local base=${1##*/} t c fl w
  while IFS=$TAB read -r t c fl w; do
    [ -n "$t" ] || continue
    w=$(unesc "$w")
    names_file "$fl" "$w" "$base" && return 0
    # A link to the body file under another name.
    [ -e "$(abs_path "$w")" ] && [ "$(abs_path "$w")" -ef "$(abs_path "$1")" ] && return 0
  done <<NAMES_EOF
$(scan_lines '$1 == "R" || $1 == "A"')
NAMES_EOF
  return 1
}

# stdin_in_cmd <cmd>: the command's stdin is text written in the command: a
# heredoc or here-string the shell doesn't expand, or a pipe from a command
# cmd_inline accepts.
stdin_in_cmd() {
  scan_has L "$1" && return 1
  scan_has X "$1" && return 1
  scan_has H "$1" && return 0
  [ "$1" -gt 0 ] && scan_has P "$(($1 - 1))" && cmd_inline "$(($1 - 1))"
}

# path_usable <flags> <path>: a body file the hook can read as gh will: a
# regular file, at a path with no space or expansion, absolute or with no cd
# before it.
path_usable() {
  local p
  case "$1" in 1?) return 1 ;; esac
  case "$2" in ''|*[[:space:]]*) return 1 ;; esac
  # gh opens the path as written. abs_path expands ~, which the shell may not
  # have, and folds .. as text, where the system follows a link first.
  case "$2" in "~"*|..|../*|*/..|*/../*) return 1 ;; esac
  case "$2" in /*) ;; *) [ "$MOVES" = 1 ] && return 1 ;; esac
  p=$(abs_path "$2")
  [ -f "$p" ] && [ -r "$p" ] && ! per_process_path "$p"
}

# per_process_path <abs path>: the path, or a link on the way to the file it
# names, is under /dev or /proc, where a name such as /dev/fd/3 or
# /proc/self/fd/0 opens a different file in gh's process than in the hook's.
per_process_path() {
  local p=$1 d t n=0
  while :; do
    case "$p" in /dev/*|/proc/*) return 0 ;; esac
    d=$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P) || return 0
    p="$d/$(basename "$p")"
    case "$p" in /dev/*|/proc/*) return 0 ;; esac
    [ -L "$p" ] || return 1
    n=$((n + 1)); [ "$n" -le 16 ] || return 0
    t=$(readlink "$p") || return 0
    case "$t" in /*) p=$t ;; *) p="$d/$t" ;; esac
  done
}

# check_source <kind> <cmd> <start> <end> <flags> <value> <anywhere>: checks
# one body source gh will read (see reply_relabels for the codes). With
# anywhere=1 a marker anywhere in a file counts, and an inline body is left to
# marker_in_cmd. With anywhere=0 an inline body it read is cut from the text
# the whole-command check reads (READ_BODY). One it read but couldn't cut,
# since another command beside gh doesn't only read or delete files, is
# UNCUT_BODY, for the refusal's reason.
# plain_cmd: the command uses only syntax the scanner reads as bash does, so
# its words and the body it cut are the shell's. Outside quotes: letters,
# digits, spaces, newlines, _ . / : = @ , + % ^ - ; & | and redirects (< or >
# not before a parenthesis); single quotes; double quotes holding no $,
# backtick or backslash; a backslash that ends a line; and heredocs (<<X,
# <<'X' or <<"X", the first with no $, backtick or backslash in its body).
# Anything else ($, a backtick, a backslash, #, brackets, braces,
# globs, ~, !) could start a construct the scanner may end where the shell
# doesn't, as an arithmetic << or a # inside [[ ]] does. plain_text <text>
# tests other text the same way.
plain_cmd() { plain_text "$CMD"; }
plain_text() {
  printf '%s\n' "$1" | LC_ALL=C awk '
    { s = s $0 "\n" }
    END {
      n = length(s); i = 1; q = 0; nd = 0
      while (i <= n) {
        c = substr(s, i, 1)
        t = t c
        if (q == 1) { if (c == "\047") q = 0; i++; continue }
        if (q == 2) {
          if (c == "\"") q = 0
          else if (c == "$" || c == "`" || c == "\\") exit 1
          i++; continue
        }
        if (c == "\047") { q = 1; i++; continue }
        if (c == "\"") { q = 2; i++; continue }
        if (c == "\\" && substr(s, i + 1, 1) == "\n") { i += 2; continue }
        if (c == "\n") {
          i++
          for (k = 1; k <= nd; k++) {
            found = 0
            while (i <= n) {
              j = index(substr(s, i), "\n")
              if (j == 0) { line = substr(s, i); i = n + 1 } else { line = substr(s, i, j - 1); i += j }
              if (line == del[k]) { found = 1; break }
              if (bare[k] && line ~ /[$`\\]/) exit 1
            }
            if (!found) exit 1
          }
          nd = 0; continue
        }
        if (c == "<" && substr(s, i + 1, 1) == "<") {
          rest = substr(s, i + 2)
          if (!match(rest, /^[ \t]*(\047[A-Za-z0-9_]+\047|"[A-Za-z0-9_]+"|[A-Za-z0-9_]+)/)) exit 1
          # The delimiter is the whole word, so a quote right after it is refused.
          if (substr(rest, RLENGTH + 1, 1) !~ /^[ \t\n;&|<>]$/) exit 1
          d = substr(rest, RSTART, RLENGTH); bare[nd + 1] = (d !~ /[\047"]/)
          gsub(/[ \t\047"]/, "", d)
          del[++nd] = d; i += 2 + RLENGTH; continue
        }
        if (c == "<" || c == ">") { if (substr(s, i + 1, 1) == "(") exit 1; i++; continue }
        if (c ~ /[A-Za-z0-9 \t_.\/:=@,+%^;&|-]/) { i++; continue }
        exit 1
      }
      if (q != 0 || nd != 0) exit 1
      # An alias changes how the shell reads the lines after it.
      gsub(/[\047"\\]/, "", t)
      if (t ~ /(^|[^A-Za-z0-9_])alias([^A-Za-z0-9_]|$)/) exit 1
    }'
}

# may_read_file: a command the hook can't split may still pass gh a body
# file: with quotes and backslashes taken out it names one (an @ or --input),
# or it holds a $ or backtick: a $'...', $(...), backtick or variable (one
# printf -v or the environment set, say) can spell an @ or --input that no
# text check sees, or an unquoted glob outside a -f value: in a folder that
# holds a file named body=@x.md, -F body=* is -F body=@x.md (issue 83). A
# glob in a command that only reads files doesn't count while every command
# is gh or one that only reads files (ls *.md beside the reply). Each counts
# unless no_file_from_expansions clears it.
# shellcheck disable=SC2016 # awk condition, not shell
may_read_file() {
  local k w
  printf '%s\n' "$CMD" | tr -d "'\"\\\\" | grep -Eq -- '@|--input' && return 0
  if ! printf '%s\n' "$CMD" | grep -Eq '[$`]'; then
    scan_text || return 0
    for k in $(scan_lines '$1 == "E" && $6 == 1 && $7 != "f" && !($2 in seen) { seen[$2] = 1; print $2 }'); do
      w=$(unesc "$(scan_lines "(\$1 == \"W\" || \$1 == \"F\") && \$2 == \"$k\" { if (\$1 == \"W\" && \$3 ~ /^0/) print \$4; exit }")")
      case "$READ_ONLY_CMDS" in *" $w "*) cmds_read_or_gh && continue ;; esac
      ! no_file_from_expansions
      return
    done
    return 1
  fi
  ! no_file_from_expansions
}

# no_file_from_expansions: every $'...', $(...), backtick and other $
# expansion sits in a -f/--raw-field value of a command whose first word is
# gh, which never reads that value as a file (under eval or another wrapper
# the value is split again). Taken out, those values leave a plain command
# (gh's {owner}, {repo} and {branch} aside), so its words are bash's, and
# fvals_cut checks that the scanner ends each value where bash does and that
# bash can't split it into more words.
# shellcheck disable=SC2016 # awk condition, not shell
no_file_from_expansions() {
  local rest k
  scan_text || return 1
  for k in $(scan_lines '$1 == "F" && $3 == "f" && !($2 in seen) { seen[$2] = 1; print $2 }'); do
    [ "$(unesc "$(scan_lines "(\$1 == \"W\" || \$1 == \"F\") && \$2 == \"$k\" { if (\$1 == \"W\") print \$4; exit }")")" = gh ] || return 1
  done
  rest=$(fvals_cut "$(scan_lines '$1 == "F" && $3 == "f" { print $4, $5 }')") || return 1
  plain_text "$(printf '%s\n' "$rest" | sed -E 's/[{](owner|repo|branch)[}]/x/g')"
}

# ep_cmds <endpoint>: the scan index of each gh api command whose first
# endpoint word, read as segments() and gh_api_parts read it (a backslash
# that ends a line joins it to the next, quotes and backslashes out, cut at a
# backtick, ; & | ( ) < >, a space or a ?), is <endpoint>, the one
# check_gh_api is checking. So one call's checks look only at that call, not at
# a read beside it (#101). The match is exact: an empty endpoint matches only
# a command whose endpoint word cuts to nothing.
# shellcheck disable=SC2016 # awk conditions, not shell
ep_cmds() {
  scan_text || return 0
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v ep="$1" -v spans="$(scan_lines '$1 == "N" && $5 == 1 { print $2, $3, $4 }')" '{ s = s $0 "\n" } END {
      n = split(spans, p, /[ \n]+/)
      for (k = 1; k + 2 <= n; k += 3) {
        w = substr(s, p[k + 1], p[k + 2] - p[k + 1] + 1)
        gsub(/\\\n/, "", w)
        gsub(/["\047\\]/, "", w); sub(/[`;&|()<> \t\n?].*/, "", w); sub(/^\//, "", w)
        if (w == ep) print p[k]
      } }'
}

# endpoint_expands <endpoint>: the first endpoint word of a gh api command
# for that endpoint holds a $ or backtick, or an unquoted glob or brace
# expansion ({repos/.../replies,--input}, repl?es). A backtick splits the
# segment check_gh_api reads, so its endpoint can look written out
# (repl`echo i`es reads as .../repl). When the scan fails (a quote never
# closed, maybe on a later line that bash only reaches after this call
# runs), it can't tell, so it says yes.
# shellcheck disable=SC2016 # awk conditions, not shell
endpoint_expands() {
  local cmds
  scan_text || return 0
  cmds=" $(ep_cmds "$1" | tr '\n' ' ') "
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v cmds="$cmds" -v spans="$(scan_lines '$1 == "N" && $5 == 1 { print $2, $3, $4, $6 }')" '{ s = s $0 "\n" } END {
      n = split(spans, p, /[ \n]+/)
      for (k = 1; k + 3 <= n; k += 4)
        if (index(cmds, " " p[k] " ") && (p[k + 3] == 1 || substr(s, p[k + 1], p[k + 2] - p[k + 1] + 1) ~ /[$`]/)) exit 0
      exit 1 }'
}

# endpoint_hidden <endpoint>: a gh api call for that endpoint may not go
# where the hook reads it going, so a GET guess can't be trusted (#84): it has
# a second endpoint word while the text holds a $ or backtick, an unquoted
# glob or a brace expansion, any of which can make a word a flag (gh api $X
# <file> repos/.../replies, gh api repos/... ?-input <file>). An endpoint word
# that may change is endpoint_expands. When the scan fails, it says yes, as
# endpoint_expands does.
# shellcheck disable=SC2016 # awk conditions, not shell
endpoint_hidden() {
  local c
  scan_text || return 0
  printf '%s\n' "$TEXT" | grep -q '[$`]' || [ -n "$(scan_lines '$1 == "U" || ($1 == "E" && $6 == 1)')" ] || return 1
  for c in $(ep_cmds "$1"); do
    [ -n "$(scan_lines "\$1 == \"N\" && \$2 == \"$c\" && \$5 > 1")" ] && return 0
  done
  return 1
}

# INNER_AWK: inner(b), for fvals_cut and api_words_cut: 1 when the hook ends
# a $(...), ${...} or backtick whose text is b where bash does. b holds none
# of ( ) { } $ ` \ # < and no word case (a case pattern's ) doesn't end a
# $(...) in bash), and closes every quote it opens. One copy, so the two
# checks can't drift apart (#101).
# shellcheck disable=SC2016 # awk program, not shell
INNER_AWK='
    function inner(b,   k, ch, sq, dq) {
      if (b ~ /[(){}$`\\#<]/ || b ~ /(^|[^A-Za-z0-9_])case([^A-Za-z0-9_]|$)/) return 0
      sq = 0; dq = 0
      for (k = 1; k <= length(b); k++) {
        ch = substr(b, k, 1)
        if (ch == "\047" && !dq) sq = !sq
        else if (ch == "\"" && !sq) dq = !dq
      }
      return !sq && !dq
    }'

# fvals_cut <spans> [<starts>]: TEXT with each -f value (its start and end,
# as SCAN_AWK counted them) cut to an x. It fails when a value holds an
# unquoted glob or brace, an unquoted $name, $(...), ${...} or backtick (bash
# splits those into words), a $(...), ${...} or backtick holding a quote that
# isn't closed, any of ( ) { } $ ` \ # < or the word case (where the scanner
# may end it elsewhere; a case pattern's ) doesn't end it in bash), or a
# $'...' ending in an odd number of backslashes (\' doesn't end it in bash).
# Given <starts>, the starts of the spans that are -f values,
# it cuts each span to a space instead and keeps each $(...), ${...} or
# backtick (written $(...)) of a -f value, since the shell runs it
# (gh_data_text).
fvals_cut() {
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v spans="$1" -v starts="${2-}" -v keep="${2+1}" '
'"$INNER_AWK"'
    function fval(v,   n, i, c, q, nx, j) {
      n = length(v); i = 1; q = 0
      while (i <= n) {
        c = substr(v, i, 1)
        if (q == 1) { if (c == "\047") q = 0; i++; continue }
        if (c == "\\") { i += 2; continue }
        if (c == "\"") { q = 2 - q; i++; continue }
        if (q == 0 && c == "\047") { q = 1; i++; continue }
        if (q == 0 && c ~ /[*?[{]/) return 0
        if (c == "`") {
          j = index(substr(v, i + 1), "`")
          if (q != 2 || !j || !inner(substr(v, i + 1, j - 1))) return 0
          subs = subs " $(" substr(v, i + 1, j - 1) ") "
          i += j + 1; continue
        }
        if (c == "$") {
          nx = substr(v, i + 1, 1)
          if (nx == "(" || nx == "{") {
            j = index(substr(v, i + 2), (nx == "(") ? ")" : "}")
            if (q != 2 || !j || !inner(substr(v, i + 2, j - 1))) return 0
            subs = subs " " substr(v, i, j + 2) " "
            i += j + 2; continue
          }
          if (q == 0 && nx == "\047") {
            j = index(substr(v, i + 2), "\047")
            if (!j) return 0
            if (match(substr(v, i + 2, j - 1), /\\+$/) && RLENGTH % 2) return 0
            i += j + 2; continue
          }
          if (q == 0 && nx ~ /[A-Za-z0-9_@*#?!$-]/) return 0
        }
        i++
      }
      return q == 0
    }
    { s = s $0 "\n" }
    END {
      n = split(spans, p, /[ \n]+/); o = ""; at = 1
      split(starts, f, /[ \n]+/); for (k in f) isf[f[k]] = 1
      for (k = 1; k < n; k += 2) {
        if (keep && p[k] < at) continue
        subs = ""
        if ((!keep || (p[k] in isf)) && !fval(substr(s, p[k], p[k + 1] - p[k] + 1))) exit 1
        o = o substr(s, at, p[k] - at) (keep ? " " subs : "x"); at = p[k + 1] + 1
      }
      printf "%s", o substr(s, at)
    }'
}

# others_read_only <cmd>: every command but this one starts with a plain
# word from READ_ONLY_CMDS, so none can write a file or stand in for gh (a
# function, an alias, eval, source...).
# shellcheck disable=SC2016 # awk conditions, not shell
others_read_only() {
  local c fl w first
  while IFS=$TAB read -r c fl w; do
    [ -n "$c" ] && [ "$c" != "$1" ] || continue
    case "$fl" in 1?) return 1 ;; esac
    first=$(unesc "$w")
    case "$READ_ONLY_CMDS" in *" $first "*) ;; *) return 1 ;; esac
  done <<FIRST_EOF
$(scan_lines '$1 == "W" && !($2 in seen) { seen[$2] = 1; print $2 "\t" $3 "\t" $4 }')
FIRST_EOF
}

check_source() {
  local kind=$1 k=$2 fl=$5 val=$6 any=$7 path body is_gh
  # gh reads the body as the hook does only when the command is gh itself,
  # not a wrapper (bash -c, eval, xargs, env...) that may run something first.
  is_gh=0
  [ "$(unesc "$(scan_lines "\$1 == \"W\" && \$2 == \"$k\" { print \$4; exit }")")" = gh ] && is_gh=1
  case "$kind:$val" in
    I:*|F:@*) [ "$is_gh" = 1 ] || return 2 ;;
  esac
  case "$kind:$val" in
    I:-|F:@-) { plain_cmd && others_read_only "$k"; } || return 2 ;;
  esac
  case "$kind:$val" in
    I:-) stdin_in_cmd "$k" || return 2; json_escapes && return 4; return 1 ;;
    F:@-) stdin_in_cmd "$k" || return 2; return 1 ;;
    I:*) path=$val ;;
    F:@*) path=${val#@} ;;
    *)
      [ "$any" = 1 ] && return 1
      case "$fl" in 1?) return 1 ;; esac
      printf '%s' "$val" | opens_with_relabel && return 0
      # Unless the command is plain (plain_cmd) and every other command only
      # reads or deletes files (others_read_only), the scanner may split it
      # differently from bash: a sourced file can define an alias, and set -H
      # turns on history expansion. Then the body isn't cut, and any marker in
      # the command counts, as on main. So it does under a wrapper.
      [ "$is_gh" = 1 ] || return 1
      plain_cmd || return 1
      # Beside another command, the body still counts, but the refusal can
      # say that the same reply as a command of its own would pass.
      others_read_only "$k" || { UNCUT_BODY="$3 $4"; return 1; }
      READ_BODY="$3 $4"
      return 1 ;;
  esac
  # gh's own input redirect (255<file) can open the file a /dev/fd path names.
  scan_has L "$k" && return 2
  file_rewritten "$path" "$k" && return 3
  # Unless the command is plain, the path the scanner read, or the commands it
  # saw beside gh, may not be the shell's.
  plain_cmd || return 2
  path_usable "$fl" "$path" || return 2
  path=$(abs_path "$path")
  if [ "$kind" = I ]; then
    if [ "$any" = 1 ]; then
      body=$(jq -r '.. | strings' "$path" 2>/dev/null) || return 2
      printf '%s\n' "$body" | has_marker && return 0
    else
      body=$(jq -r '.body // empty | strings' "$path" 2>/dev/null) || return 2
      printf '%s' "$body" | opens_with_relabel && return 0
    fi
  elif [ "$any" = 1 ]; then
    has_marker <"$path" && return 0
  else
    opens_with_relabel <"$path" && return 0
  fi
  return 1
}

# reply_relabels: for a PR comment or reply posted through the API. It reads
# the whole command, since segments cut a body continued with \ off its gh.
#   0  its body opens with a re-label marker (or can't be read and the command
#      has one anywhere)
#   1  it doesn't
#   2  it names a body the hook can't read: a file at a relative path after
#      cd, a path with a space or a variable, a file that isn't there and
#      that the command doesn't write from its own text, or stdin that isn't
#      a heredoc or a pipe from echo or printf
#   3  the command also changes the body file (file_rewritten)
#   4  its JSON (--input) is written in the command with a \u escape
# The body comes from the one -f body=, -F body= or --input in the command,
# read as the shell splits it, so a body that mentions -f body= or holds a
# code span stays one body. An inline body is checked at its start, and cut
# from the text the whole-command check reads. A body file or stdin may be
# written by the same command, so for those any marker in the command counts.
# With more than one body in the command, gh may post any of them: any marker
# in the command counts, and so does one anywhere in a body file.
READ_BODY=""
UNCUT_BODY=""
# POSTS_REPLY: the command holds a reply or GraphQL write the checks above read.
POSTS_REPLY=0
# shellcheck disable=SC2016 # awk conditions, not shell
reply_relabels() {
  local src n t k kind ws we fl key val r
  if ! scan_text; then marker_in_cmd && return 0; return 2; fi
  # Unless the command is plain, the scanner may miss a body source bash
  # passes to gh, so any marker counts and a file or stdin body is unreadable.
  if ! plain_cmd; then
    marker_in_cmd && return 0
    may_read_file && return 2
  fi
  src=$(scan_lines '$1 == "F" && ($3 == "I" || $7 == ":body")')
  n=$(printf '%s\n' "$src" | grep -c .)
  if [ "$n" = 1 ]; then
    IFS=$TAB read -r t k kind ws we fl key val <<SRC_EOF
$src
SRC_EOF
    val=$(unesc "$val")
    case "$kind:$val" in
      I:*|F:@*) marker_in_cmd && return 0 ;;
      *) case "$fl" in 1?) marker_in_cmd && return 0; return 1 ;; esac ;;
    esac
    check_source "$kind" "$k" "$ws" "$we" "$fl" "$val" 0
    return
  fi
  marker_in_cmd && return 0
  while IFS=$TAB read -r t k kind ws we fl key val; do
    [ -n "$t" ] || continue
    check_source "$kind" "$k" "$ws" "$we" "$fl" "$(unesc "$val")" 1
    r=$?
    [ "$r" = 1 ] || return "$r"
  done <<SRC_EOF
$src
SRC_EOF
  return 1
}

# graphql_files_relabel: for a GraphQL write, every file or stdin it names
# (--input, -F <var>=@<file>) is checked for a marker anywhere, with the same
# codes as reply_relabels. The command text itself is marker_in_cmd's.
# shellcheck disable=SC2016 # awk conditions, not shell
graphql_files_relabel() {
  local src t k kind ws we fl key val r
  scan_text || return 2
  # Unless the command is plain, the scanner may miss a file gh reads.
  if ! plain_cmd; then may_read_file && return 2; fi
  src=$(scan_lines '$1 == "F" && ($3 == "I" || ($3 == "F" && $8 ~ /^:@/))')
  while IFS=$TAB read -r t k kind ws we fl key val; do
    [ -n "$t" ] || continue
    check_source "$kind" "$k" "$ws" "$we" "$fl" "$(unesc "$val")" 1
    r=$?
    [ "$r" = 1 ] || return "$r"
  done <<SRC_EOF
$src
SRC_EOF
  return 1
}

# graphql_reads_only: the GraphQL call is a query the hook can read, and no
# part of it says mutation, so it posts nothing and the reply checks above
# leave it alone. The query is inline (-f/-F query=), in a file (-F
# query=@<file>, --input <file>) or on stdin from a heredoc, echo, printf,
# cat <files> or jq -n with a literal filter. A file is read at its full
# path, or at a relative path from the folder the hook runs in and from the
# one absolute folder a single cd names. Beside gh, the command may hold only
# commands that read (READ_ONLY_CMDS), the cd, and commands that read gh's
# output: with a query file, only filters (GQL_PIPE_CMDS) that don't name it,
# so nothing changes the query before gh reads it. The command holds only one word that could run gh (gh_runs), so no
# wrapper (env, xargs, time...) runs a second gh call past the checks. When it
# can't tell, the call gets the reply checks.
GQL_FILES=""
GQL_PIPE_REFUSED=0
CD_DIR=""
CD_CMD=""
# shellcheck disable=SC2016 # awk conditions, not shell
graphql_reads_only() {
  local k t kind fl key val n=0
  GQL_PIPE_REFUSED=0
  { scan_text && { plain_cmd || gql_vars_plain; }; } || return 1
  printf '%s\n' "$CMD" | grep -qi mutation && return 1
  CD_DIR=""
  if [ "$MOVES" = 1 ]; then cd_target || return 1; fi
  [ "$(gh_runs)" = 1 ] || return 1
  printf '%b\n' "$(scan_lines '$1 == "W" || $1 == "S" || $1 == "F" { print substr($NF, 2) }')" | grep -qi mutation && return 1
  k=$(scan_lines '$1 == "W" && !($2 in seen) { seen[$2] = 1; if ($4 == ":gh") print $2 }')
  [ -n "$k" ] && [ "$(printf '%s\n' "$k" | grep -c .)" = 1 ] || return 1
  GQL_FILES=""
  while IFS=$TAB read -r t _ kind _ _ fl key val; do
    [ -n "$t" ] || continue
    key=$(unesc "$key"); val=$(unesc "$val")
    case "$kind:$key" in
      I:*) ;;
      [fF]:query) case "$fl" in 1?) return 1 ;; esac ;;
      *) printf '%s\n' "$key" | grep -Eq '^[A-Za-z_][A-Za-z0-9_]*$' || return 1; continue ;;
    esac
    n=$((n + 1))
    case "$kind:$val" in
      I:-|F:@-) gql_stdin_read_only "$k" "$kind" || return 1 ;;
      I:*) gql_file_read_only "$fl" "$val" I || return 1 ;;
      F:@*) gql_file_read_only "$fl" "${val#@}" F || return 1 ;;
    esac
  done <<SRC_EOF
$(scan_lines "\$1 == \"F\" && \$2 == \"$k\"")
SRC_EOF
  [ "$n" -gt 0 ] && gql_others_safe "$k"
}

# gh_runs: how many words of the command could run gh, with quotes and
# backslashes taken out and the text split at spaces and shell syntax (only
# letters, digits and _ . / : @ % + ^ - stay inside a word). The folder of
# the one cd (CD_DIR, from cd_target) runs nothing, so one word equal to it is
# left out. Each other word is split again at : @ % + and ^, since a wrapper
# can make a path of the text before one (xargs -I: env :gh runs
# <input>gh), and each piece whose last path part is gh counts. So gh,
# /usr/bin/'g'h, :gh and a gh after env, xargs or time count, and a path
# through a gh folder or a --jq .data.gh doesn't. A placeholder can be any
# text (xargs -IX env Xgh, -I{} {}), so after xargs a flag that sets one
# (-I, -i, -J, --replace or a shortened --rep), or any parallel, counts as
# two: any word may become gh (issue 104).
gh_runs() {
  printf '%s\n' "$CMD" | tr -d "'\"\\\\" | tr -c 'A-Za-z0-9_./:@%+^-' '\n' |
    LC_ALL=C awk -v cd="$CD_DIR" '
      cd != "" && $0 == cd && !skip { skip = 1; next }
      xa && ($0 ~ /^-[A-Za-z0-9]*[IiJ]/ || ($0 ~ /^--r/ && index("--replace", $0) == 1)) { c += 2 }
      {
        m = split($0, q, /[:@%+^]/)
        for (j = 1; j <= m; j++) {
          n = split(q[j], p, "/")
          if (n > 0 && p[n] == "gh") c++
          if (n > 0 && p[n] == "xargs") xa = 1
          if (n > 0 && p[n] == "parallel") c += 2
        }
      }
      END { print c + 0 }'
}

# gql_vars_plain: the command is plain once each -f/-F word of a gh command
# that holds a $ and isn't the query is cut, and each such word is a written
# out key, an =, and a value that uses the shell only as "$NAME" or "${NAME}"
# inside double quotes, which bash neither splits nor runs. Such a value is a
# GraphQL variable: it can't turn the query into a mutation, and gh reads one
# given as @<file> as that variable's value only. A word that opens with a
# written-out key is never a flag, even after a flag such as -t that takes
# the -f or -F as its value.
# shellcheck disable=SC2016 # awk conditions, not shell
gql_vars_plain() {
  local spans k rest
  scan_text || return 1
  spans=$(scan_lines '$1 == "F" && ($3 == "f" || $3 == "F") && $6 ~ /^1/ && $7 != ":query" { print $2, $4, $5 }')
  [ -n "$spans" ] || return 1
  for k in $(printf '%s\n' "$spans" | awk '{ print $1 }' | sort -u); do
    [ "$(unesc "$(scan_lines "\$1 == \"W\" && \$2 == \"$k\" { print \$4; exit }")")" = gh ] || return 1
  done
  rest=$(printf '%s\n' "$TEXT" | LC_ALL=C awk -v spans="$(printf '%s\n' "$spans" | awk '{ print $2, $3 }')" '
    function simple(v,   n, i, c, q, r) {
      sub(/^(-i*[fF]=?|--field=|--raw-field=)/, "", v)
      if (!match(v, /^[A-Za-z_][A-Za-z0-9_]*=/)) return 0
      v = substr(v, RLENGTH + 1)
      n = length(v); i = 1; q = 0
      while (i <= n) {
        c = substr(v, i, 1)
        if (q == 1) { if (c == "\047") q = 0; i++; continue }
        if (q == 2) {
          if (c == "\"") { q = 0; i++; continue }
          if (c == "`" || c == "\\") return 0
          if (c == "$") {
            r = substr(v, i + 1)
            if (match(r, /^[A-Za-z_][A-Za-z0-9_]*/) || match(r, /^[{][A-Za-z_][A-Za-z0-9_]*[}]/)) { i += 1 + RLENGTH; continue }
            return 0
          }
          i++; continue
        }
        if (c == "\047") { q = 1; i++; continue }
        if (c == "\"") { q = 2; i++; continue }
        if (c ~ /[A-Za-z0-9_.\/:=@,+%^-]/) { i++; continue }
        return 0
      }
      return q == 0
    }
    { s = s $0 "\n" }
    END {
      n = split(spans, p, /[ \n]+/); o = ""; at = 1
      for (k = 1; k < n; k += 2) {
        if (!simple(substr(s, p[k], p[k + 1] - p[k] + 1))) exit 1
        o = o substr(s, at, p[k] - at) "x"; at = p[k + 1] + 1
      }
      printf "%s", o substr(s, at)
    }') || return 1
  plain_text "$rest"
}

# gql_vars_hold_shell: with each -f/-F word that isn't the query cut, the
# text holds no $ or backtick outside single quotes, so only GraphQL
# variables use the shell.
# shellcheck disable=SC2016 # awk condition, not shell
gql_vars_hold_shell() {
  scan_text || return 1
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v spans="$(scan_lines '$1 == "F" && ($3 == "f" || $3 == "F") && $7 != ":query" { print $4, $5 }')" '
    { s = s $0 "\n" }
    END {
      n = split(spans, p, /[ \n]+/); o = ""; at = 1
      for (k = 1; k < n; k += 2) { o = o substr(s, at, p[k] - at) "x"; at = p[k + 1] + 1 }
      o = o substr(s, at); q = 0
      for (k = 1; k <= length(o); k++) {
        c = substr(o, k, 1)
        if (q == 1) { if (c == "\047") q = 0; continue }
        if (c == "\\") { k++; continue }
        if (c == "\"") q = 2 - q
        else if (c == "\047" && q == 0) q = 1
        else if (c == "$" || c == "`") exit 1
      }
    }'
}

# cd_target: the command has one cd, to one absolute folder (CD_DIR), as its
# own command (CD_CMD), and no other cd, pushd or popd.
# shellcheck disable=SC2016 # awk conditions, not shell
cd_target() {
  local w
  [ "$(printf '%s\n' "$TEXT" | grep -oE '(^|[^[:alnum:]_-])(cd|pushd|popd)([[:space:]]|$)' | grep -c .)" = 1 ] || return 1
  CD_CMD=$(scan_lines '$1 == "W" && !($2 in seen) { seen[$2] = 1; if ($4 == ":cd") print $2 }')
  [ -n "$CD_CMD" ] && [ "$(printf '%s\n' "$CD_CMD" | grep -c .)" = 1 ] || return 1
  w=$(scan_lines "\$1 == \"W\" && \$2 == \"$CD_CMD\" { print \$3 \"\\t\" \$4 }")
  [ "$(printf '%s\n' "$w" | grep -c .)" = 2 ] || return 1
  w=$(printf '%s\n' "$w" | sed -n 2p)
  case "$w" in 1?*) return 1 ;; esac
  CD_DIR=$(unesc "${w#*"$TAB"}")
  case "$CD_DIR" in /*) ;; *) return 1 ;; esac
  case "$CD_DIR" in */..|*/../*) return 1 ;; esac
  return 0
}

# gql_paths <flags> <path>: the files the path may name, one per line: from
# the hook's folder and, after a cd, from CD_DIR.
gql_paths() {
  case "$1" in 1?) return 1 ;; esac
  case "$2" in ''|"~"*|..|../*|*/..|*/../*) return 1 ;; esac
  abs_path "$2"
  case "$2" in /*) return 0 ;; esac
  [ "$MOVES" = 1 ] || return 0
  abs_path "$CD_DIR/$2"
}

# gql_file_read_only <flags> <path> <kind>: every file the path may name that
# is there is a plain file holding no mutation, nor (for --input, which gh
# sends as JSON) a \u escape that could spell one. At least one is there.
gql_file_read_only() {
  local p found=0
  while IFS= read -r p; do
    [ -n "$p" ] || return 1
    [ -e "$p" ] || continue
    { [ -f "$p" ] && [ -r "$p" ] && ! per_process_path "$p"; } || return 1
    grep -qi mutation "$p" && return 1
    [ "$3" = I ] && grep -q '\\u' "$p" && return 1
    GQL_FILES="$GQL_FILES$p$TAB"
    found=1
  done <<PATHS_EOF
$(gql_paths "$1" "$2" || echo)
PATHS_EOF
  [ "$found" = 1 ]
}

# gql_stdin_read_only <cmd> <kind>: gh's stdin is text written in the command
# (a heredoc, echo or printf, or jq -n with a literal filter) or one file cat
# reads, and holds no mutation. The hook reads each piece alone, so a query
# gh reads joined from pieces (several cat files, several jq outputs) could
# spell mutation across them: that counts as not read-only.
gql_stdin_read_only() {
  local k=$1 u t fl w first="" args=0
  scan_has L "$k" && return 1
  scan_has X "$k" && return 1
  if scan_has H "$k"; then
    [ "$2" = I ] && json_escapes && return 1
    return 0
  fi
  [ "$k" -gt 0 ] && scan_has P "$((k - 1))" || return 1
  u=$((k - 1))
  [ "$u" -gt 0 ] && scan_has P "$((u - 1))" && return 1
  if cmd_inline_words "$u"; then
    [ "$2" = I ] && json_escapes && return 1
    return 0
  fi
  scan_has L "$u" && return 1
  scan_has H "$u" && return 1
  while IFS=$TAB read -r t _ fl w; do
    [ -n "$t" ] || continue
    w=$(unesc "$w")
    if [ -z "$first" ]; then first=$w; continue; fi
    case "$fl" in 1?) return 1 ;; esac
    case "$first:$w" in
      cat:-*) return 1 ;;
      cat:*) args=$((args + 1)); gql_file_read_only "$fl" "$w" "$2" || return 1 ;;
      jq:-*) printf '%s\n' "$w" | grep -Eq '^(-[ncrMj]+|--(null-input|compact-output|raw-output|monochrome-output|join-output))$' || return 1 ;;
      jq:*) args=$((args + 1)); jq_literal "$w" || return 1 ;;
      *) return 1 ;;
    esac
  done <<WORDS_EOF
$(scan_lines "\$1 == \"W\" && \$2 == \"$u\"")
WORDS_EOF
  case "$first" in
    cat) [ "$args" = 1 ] ;;
    jq) [ "$args" = 1 ] && scan_lines "\$1 == \"W\" && \$2 == \"$u\" { print \$4 }" | grep -Eq '^:(-[ncrMj]*n[ncrMj]*|--null-input)$' ;;
    *) return 1 ;;
  esac
}

# jq_literal <filter>: a jq filter that only writes out its own text, as one
# value: objects, arrays, keys, numbers, true, false, null and strings with no
# backslash. No operator, function, variable or interpolation that could build
# other text, and no , outside brackets or braces (jq -j joins outputs).
jq_literal() {
  printf '%s' "$1" | LC_ALL=C awk '
    { s = s $0 "\n" }
    END {
      n = length(s); i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\"") {
          i++
          while (i <= n && substr(s, i, 1) != "\"") { if (substr(s, i, 1) == "\\") exit 1; i++ }
          if (i > n) exit 1
          i++; continue
        }
        if (c ~ /[A-Za-z_]/) {
          w = ""
          while (i <= n && substr(s, i, 1) ~ /[A-Za-z0-9_]/) { w = w substr(s, i, 1); i++ }
          if (w == "true" || w == "false" || w == "null") continue
          # Any other name is an object key, never a call.
          rest = substr(s, i); sub(/^[ \t\n]*/, "", rest)
          if (substr(rest, 1, 1) != ":") exit 1
          continue
        }
        if (c == "{" || c == "[") d++
        if (c == "}" || c == "]") d--
        if (c == "," && d <= 0) exit 1
        if (c ~ /[0-9{}\[\]:, \t\n-]/) { i++; continue }
        exit 1
      }
    }'
}

# Commands that may read gh's output in its pipe. They run while gh starts, so
# none of them may move, link or delete a file (ln, mv, rm), or run code that
# could (an interpreter, xargs): a folder swapped on the query file's path
# names no file the hook can check. sed is left out: its e command and s///e
# run a shell command. sort and uniq pass only with the flags
# gql_pipe_args_safe allows, because sort --compress-program runs a program
# and sort -o or a second uniq operand writes a file.
GQL_PIPE_CMDS=" cat head tail wc grep jq diff echo printf true sort tr uniq cut column fmt fold nl paste rev tac "

# gql_pipe_args_safe <cmd> <first word>: the pipe command neither runs a
# program nor writes a file. For sort and uniq, every word after the first is
# written out (the shell can't change it) and is a flag from the lists below,
# a flag's value or a file to read; uniq takes at most one file. Any other
# flag, an abbreviated long flag included, fails.
gql_pipe_args_safe() {
  local fl w take=0 ops=0 rest ch val_flags short long
  case "$2" in
    sort)
      short=bcCdfghiMmnrRsuVz val_flags=kt
      long=" --reverse --numeric-sort --unique --ignore-case --general-numeric-sort --human-numeric-sort --version-sort --month-sort --dictionary-order --ignore-leading-blanks --ignore-nonprinting --stable --zero-terminated --check --merge --random-sort "
      ;;
    uniq)
      short=cdDiuz val_flags=fsw
      long=" --count --repeated --all-repeated --ignore-case --unique --zero-terminated --group "
      ;;
    *) return 0 ;;
  esac
  while IFS=$TAB read -r fl w; do
    case "$fl" in 1?) return 1 ;; esac
    w=$(unesc "$w")
    if [ "$take" = 1 ]; then take=0; continue; fi
    if [ "$take" = 2 ]; then ops=$((ops + 1)); continue; fi
    case "$w" in
      --) take=2; continue ;;
      -|[!-]*) ops=$((ops + 1)); continue ;;
      --key=* | --field-separator=* | --skip-fields=* | --skip-chars=* | --check-chars=*) continue ;;
      --check=* | --all-repeated=* | --group=*) continue ;;
      --key | --field-separator | --skip-fields | --skip-chars | --check-chars) take=1; continue ;;
      --*) case "$long" in *" $w "*) continue ;; esac; return 1 ;;
    esac
    rest=${w#-}
    while [ -n "$rest" ]; do
      ch=${rest%"${rest#?}"}; rest=${rest#?}
      case "$short" in *"$ch"*) continue ;; esac
      case "$val_flags" in *"$ch"*) [ -n "$rest" ] || take=1; rest="" ;; *) return 1 ;; esac
    done
  done <<PIPE_WORDS_EOF
$(scan_lines "\$1 == \"W\" && \$2 == \"$1\" { if (n++) print \$3 \"\t\" \$4 }")
PIPE_WORDS_EOF
  [ "$take" != 1 ] || return 1
  [ "$2" != uniq ] || [ "$ops" -le 1 ]
}

# gql_others_safe <cmd>: nothing beside gh can write a query file or change
# what echo, cat or jq send gh (a sourced file can redefine them). No redirect
# names a query file, and every other command reads only, is the cd, or reads
# gh's output (a pipe from gh). When gh reads a query file, a command that
# reads gh's output is from GQL_PIPE_CMDS and names no query file.
# shellcheck disable=SC2016 # awk conditions, not shell
gql_others_safe() {
  local k=$1 last=$1 p c fl w first rest
  while scan_has P "$last"; do last=$((last + 1)); done
  rest=$GQL_FILES
  while [ -n "$rest" ]; do
    p=${rest%%"$TAB"*}; rest=${rest#*"$TAB"}
    redirect_names "$p" && return 1
  done
  while IFS=$TAB read -r c fl w; do
    [ -n "$c" ] && [ "$c" != "$k" ] && [ "$c" != "$CD_CMD" ] || continue
    case "$fl" in 1?) return 1 ;; esac
    first=$(unesc "$w")
    if [ "$c" -gt "$k" ] && [ "$c" -le "$last" ]; then
      # With no query file (an inline query, or one on stdin from echo or a
      # heredoc), nothing a pipe command does can change the query.
      [ -n "$GQL_FILES" ] || continue
      gql_names_file "$c" && return 1
      case "$GQL_PIPE_CMDS" in *" $first "*) ;; *) GQL_PIPE_REFUSED=1; return 1 ;; esac
      gql_pipe_args_safe "$c" "$first" || { GQL_PIPE_REFUSED=1; return 1; }
      continue
    fi
    case "$READ_ONLY_CMDS" in *" $first "*) ;; *) return 1 ;; esac
  done <<FIRST_EOF
$(scan_lines '$1 == "W" && !($2 in seen) { seen[$2] = 1; print $2 "\t" $3 "\t" $4 }')
FIRST_EOF
}

# gql_names_file <cmd>: one of the command's words holds the name of a query
# file (GQL_FILES).
gql_names_file() {
  local words rest p
  words=$(printf '%b\n' "$(scan_lines "\$2 == \"$1\" && (\$1 == \"W\" || \$1 == \"F\" || \$1 == \"S\") { print substr(\$NF, 2) }")")
  rest=$GQL_FILES
  while [ -n "$rest" ]; do
    p=${rest%%"$TAB"*}; rest=${rest#*"$TAB"}
    case "$words" in *"${p##*/}"*) return 0 ;; esac
  done
  return 1
}

# relabel_reason <code>: the reason for a code from reply_relabels.
relabel_reason() {
  case $1 in
    0) al_add_reason "Only the cold reviewer re-labels a finding (**now non-blocking** or **now blocking**)." ;;
    2) al_add_reason "The hard stops can't read this reply's body. Post it inline, from a heredoc, or from a file named by its full path with no spaces." ;;
    3) al_add_reason "This command also changes the reply's body file, so the hard stops can't check what it posts. Write the file in one command and post it in the next." ;;
    4) al_add_reason "This reply's JSON is written in the command with a \\u escape, which the hard stops can't read. Write the JSON file in one command and post it in the next." ;;
  esac
}

check_gh() {
  local seg=$1 sub w prev="" n nums="" repo="" before
  RUNS_GH=1
  sub=$(gh_sub "$seg")
  CHECKED_GH="$CHECKED_GH$sub$NL"
  # A subcommand the shell builds ({api,}, $(echo api), $X, ap?, or
  # backticks, which end the segment at gh) can be any gh command, such as a
  # gh api write (issue 205).
  if gh_sub_built "$sub"; then
    # A built word that is only an argument to another command (cp "$a"
    # "$b") is read as gh only for what its next words name (issue 216).
    [ "$BUILT_GH" = 2 ] && return
    # Read as gh, the word right after the command word is gh's command
    # group, and only for a group the checks guard is its next word the
    # subcommand, so "$PYTHON" x.py "$f" and "$CC" -o out "$SRC" pass
    # (PR 221 review, round 3). A gh command group is a plain name, so a
    # built next word in double quotes whose fixed end holds a / or . names
    # a file, not a group ("$NODE" "$SCRIPT_DIR/build.js", PR 221 review,
    # round 4). Unquoted, it may split into a group and more words.
    if [ "$BUILT_GH" = 1 ]; then
      w=$(gh_next_word "$seg")
      n=${sub#"$w"}; n=${n# }
      if { gh_sub_built "$w" && ! fixed_end_path "$w"; } || { [ "$w" = "${sub%% *}" ] && [ -n "$n" ] && gh_group_guarded "$w" && gh_sub_built "$n"; }; then
        BUILT_SUB=1
        al_add_reason "A command whose command word and next word the shell both build (G=gh; A=api; \$G \$A ..., \"\$P\" \"\$f\"), or whose command word may be gh and is followed by a gh command group and a subcommand the shell builds (\$G pr \$X): the first may be gh and the rest any gh command, so the hard stops can't read what runs. Write the command word out (gh api ..., python3 \"\$f\"), or start the command by setting its variable to a plain word that isn't gh, as a statement of its own, in a command that runs no shell or script by its path (P=python3; \"\$P\" \"\$f\")."
      fi
      return
    fi
    al_add_reason "A gh command whose subcommand the shell builds (gh {api,}, gh \$(echo api), gh \$X, a pattern such as ap? or backticks), so the hard stops can't read which gh command runs. Write it out: gh api ..., gh pr ..."
    return
  fi
  # xargs adds the words it reads to gh's, so gh with less than a command
  # group and subcommand after xargs can be any gh command (echo set FOO |
  # xargs gh secret, PR 221 review). The segment pass reads every line as a
  # command, so a line of text cat prints there (a PR body from
  # "$(cat <<'EOF' that names xargs gh secret) isn't read for this
  # (cat_free_seg).
  case "$seg" in
    *xargs*)
      if [ "$SEG_PASS" != 1 ] || cat_free_seg "$seg"; then
        case "$sub" in
          api|"api "*|*" "*) ;;
          *) if words "$seg" | awk '$0 == "gh" || $0 ~ /\/gh$/ { exit } $0 ~ /^(.*\/)?xargs$/ { f = 1; exit } END { exit !f }'; then
               al_add_reason "xargs before gh adds the words it reads to gh's, so gh ${sub:-with no subcommand} there can be any gh command. Write the gh command out with its command group and subcommand (gh pr view <number>)."
               return
             fi ;;
        esac
      fi ;;
  esac
  case "$sub" in
    "alias set"|"alias import")
      al_add_reason "gh aliases are the human's: an alias runs a gh command, or with --shell a shell one, under a name the hard stops never read as that command (gh $sub)."
      ;;
    "extension install"|"extensions install"|"ext install"|"extension upgrade"|"extensions upgrade"|"ext upgrade")
      al_add_reason "gh extensions are the human's: an extension runs code under a gh command name the hard stops never read as that code (gh $sub)."
      ;;
    "pr merge")
      if [ "$IS_REVIEWER" = 1 ]; then al_add_reason "The cold reviewer only comments: no merges."; return; fi
      case " $seg " in *" --auto "*) al_add_reason "Auto-merge skips the merge gate. Merge with gh pr merge <number> once the gate passes."; return ;; esac
      for w in $(words "$seg"); do
        case "$prev" in -R|--repo) repo=$w ;; esac
        case "$w" in
          --repo=*) repo=${w#--repo=} ;;
          */pull/[0-9]*) n=${w##*/pull/}; nums="$nums ${n%%[!0-9]*}" ;;
          *[!0-9]*) ;;
          *) nums="$nums $w" ;;
        esac
        prev=$w
      done
      nums=$(printf '%s\n' "$nums" | tr ' ' '\n' | sort -u | grep -v '^$')
      if [ "$(printf '%s\n' "$nums" | grep -c .)" != 1 ]; then
        al_add_reason "A merge whose PR the hard stops can't read. Merge with gh pr merge <number>."
      else
        MERGE_PRS="$MERGE_PRS ${nums}@${repo:--}"
      fi
      ;;
    "pr review")
      if [ "$IS_REVIEWER" = 1 ]; then
        case " $seg " in *" --approve "*|*" -a "*|*" --request-changes "*|*" -r "*) al_add_reason "The cold reviewer only comments: no approvals or requested changes." ;; esac
      elif [ -n "$AGENT_TYPE" ]; then
        al_add_reason "Only the cold reviewer posts PR reviews. Reply on the review's threads instead."
      fi
      ;;
    "pr close"|"pr ready"|"pr edit"|"pr reopen")
      [ "$IS_REVIEWER" = 1 ] && al_add_reason "The cold reviewer only comments: no gh $sub."
      ;;
    "repo edit"|"repo rename"|"repo archive"|"repo delete"|"repo sync"|"secret set"|"secret delete"|"variable set"|"variable delete"|"ruleset create"|"ruleset delete")
      al_add_reason "Repo settings, rules and secrets are the human's (gh $sub)."
      ;;
    "workflow run"|"workflow enable"|"workflow disable"|"run cancel"|"run delete"|"cache delete")
      al_add_reason "$ACTIONS_WRITE_HINT (gh $sub)"
      ;;
    "run rerun")
      has_word --failed "$(words "$seg")" || al_add_reason "$ACTIONS_WRITE_HINT (gh run rerun without --failed)"
      ;;
    api|"api "*) check_api_call "$seg" ;;
  esac
}

# check_api_call <segment> [<method> <endpoint>]: check_gh_api, and when a
# call read as a GET was refused because bash may hide a write, says so.
check_api_call() {
  local before
  API_HIDDEN=0; before=$AL_REASONS
  check_gh_api "$@"
  if [ "$API_HIDDEN" = 1 ] && [ "$AL_REASONS" != "$before" ]; then
    al_add_reason "This gh api call counts as a write: an escape, substitution or variable may pass gh a method, field or --input the hard stops can't read. To read, give each flag as plain text and any variable in double quotes after the word's start (\"repos/o/r/pulls/\$PR/reviews\")."
  fi
}

# CHECKED_API: the calls check_gh_api checked, one per line, as
# "<method> <endpoint>" and the fields api_fields reads, so check_scanned_api
# skips a call the segment pass already read right.
NL='
'
CHECKED_API=$NL
# api_fields <segment>: the fields and --input of the gh api call in the
# segment, in order, as " f:key=value", " F:key=value" and " I:path", each
# value to its first space: the part of CHECKED_API's key that tells two
# calls with the same method and endpoint apart.
api_fields() {
  local w seen=0 kind="" skip=0 out=""
  for w in $(words "$1"); do
    if [ "$seen" = 0 ]; then [ "$w" = api ] && seen=1; continue; fi
    if [ -n "$kind" ]; then out="$out $kind:$w"; kind=""; continue; fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      -f|--raw-field) kind=f ;;
      -F|--field) kind=F ;;
      --input) kind=I ;;
      --raw-field=*) out="$out f:${w#--raw-field=}" ;;
      --field=*) out="$out F:${w#--field=}" ;;
      --input=*) out="$out I:${w#--input=}" ;;
      -f*) out="$out f:${w#-f}" ;;
      -F*) out="$out F:${w#-F}" ;;
      -H|--header|-q|--jq|-t|--template|-p|--preview|--hostname|--cache|-X|--method) skip=1 ;;
    esac
  done
  printf '%s' "$out"
}

# check_scanned_api: the segment pass reads gh api's words with quotes
# dropped, so a quoted header value (-H 'X: y') or one that reads as a flag
# (-H 'Y: -X GET') can stand in for the endpoint or the method (issue 104).
# Each gh api call SCAN_AWK reads gets the checks again with the endpoint and
# method gh takes: the first N word, cut at ?, and the last M value, else POST
# with a field or --input, else GET. The words check_gh_api reads for itself
# (branch=, --input) come from that call's W and F lines. A call is skipped
# only when the segment pass checked one with the same method, endpoint and
# fields (api_fields; each value to its first space, ; & | ( ) backtick,
# < or >, where the segment pass cuts it), so a call hidden by a quoted
# assignment (X='a gh pr' gh api ...) isn't skipped for a plain call to the
# same endpoint beside it (PR 211 review).
# shellcheck disable=SC2016 # awk conditions, not shell
check_scanned_api() {
  local c ep m seg key
  while IFS=$TAB read -r c ep; do
    [ -n "$c" ] || continue
    ep=$(unesc "$ep"); ep=${ep%%\?*}; ep=${ep#/}
    m=$(unesc "$(scan_lines "\$1 == \"M\" && \$2 == \"$c\" { v = \$3 } END { print v }")" | tr '[:lower:]' '[:upper:]')
    if [ -z "$m" ]; then
      if [ -n "$(scan_lines "\$1 == \"F\" && \$2 == \"$c\"")" ]; then m=POST; else m=GET; fi
    fi
    key=$(scan_lines "$SCAN_UNESC"'
      $1 == "F" && $2 == "'"$c"'" {
        v = unesc(substr($8, 2)); sub(/[[:space:];&|()`<>].*/, "", v)
        printf " %s:%s", $3, (($3 == "I") ? "" : unesc(substr($7, 2)) "=") v
      }')
    case "$CHECKED_API" in *"$NL$m $ep$key$NL"*) continue ;; esac
    seg=$(printf '%b' "$(scan_lines "\$2 == \"$c\" && \$1 == \"W\" { printf \"%s \", substr(\$4, 2) }
      \$2 == \"$c\" && \$1 == \"F\" && \$3 == \"I\" { printf \"--input %s \", substr(\$8, 2) }
      \$2 == \"$c\" && \$1 == \"F\" && \$3 != \"I\" { printf \"-%s %s=%s \", \$3, substr(\$7, 2), substr(\$8, 2) }")")
    check_api_call "$seg" "$m" "$ep"
  done <<SCANNED_EOF
$(scan_lines '$1 == "N" && $5 == 1 { print $2 "\t" $7 }')
SCANNED_EOF
}

# CHECKED_GH: the gh subcommands ("pr merge", "api") check_gh checked, one per
# line. check_scanned_gh skips a gh api call only when the segment pass
# checked one, since check_scanned_api then reads each call again.
CHECKED_GH=$NL
# check_scanned_gh: the segment pass reads gh's subcommand with quotes
# dropped, so a quoted assignment before gh (X='a gh pr' gh api ...) reads as
# gh pr gh and none of gh's checks run (issue 202). Each command SCAN_AWK reads
# with gh, or a path to it, as a word (not a NAME=value word) gets check_gh:
# its words before gh, each with its spaces, < and > made _ so a quoted
# word there can't read as gh or a subcommand (command, env, exec, time and
# xargs stay in view), then its words from gh on, quotes kept as the shell
# splits them, with its gh fields in their place. A command is checked again
# even when the segment pass checked the same subcommand (gh run rerun 5
# --failed; X='a gh pr' gh run rerun 6, PR 211 review), since reasons and
# merges are counted once; only gh api calls are left to check_scanned_api,
# which reads each with its own method and endpoint, when the segment pass
# checked one. Run whether or not the segment pass saw gh, so a word the
# shell decodes to gh ($'gh') counts too. A command with more than one gh
# word is checked from each of them, its words before that one made _ as
# above (and each gh word there given a _ after it), since a gh word can be an argument to the words before the gh that
# runs (exec -a gh gh pr merge, env -u gh gh secret set, PR 211 review).
# A command word the shell builds that may make gh (maygh: G=gh; $G pr merge
# 3 --auto, $(echo gh) secret set, issue 216) is read as gh too, through
# check_built_gh (B lines): from that word on, the word read as gh; and when
# the word is $NAME or ${NAME} and the command sets NAME to a value whose
# first word is gh (G='gh pr'; $G merge 3), with that value in its place,
# since an unquoted variable splits at spaces. So is the command word a
# wrapper runs (env, nohup, timeout, xargs, exec -a x, sudo, nice, stdbuf,
# setsid, ionice, chrt, taskset, watch, unbuffer): the first word after it
# that isn't its own option, option value or NAME=value word (wrapword), as
# the literal check reads gh there (PR 221 review); the words after that
# command word are its arguments. command -v and -V name a command and run
# none. When such a word splits into more words (unquoted, "$@", "${a[@]}",
# a brace expansion or a pattern) and its value isn't a literal the command
# sets (U lines), it may hold gh's command group and subcommand too
# (G=$(echo gh secret); $G set FOO, a=(gh secret); "${a[@]}" set FOO), so it
# is read as gh with each guarded group its text or a value the command
# gives it names (check_built_split), and $PYTHON -m pytest passes. A built
# word that may be gh anywhere else in a command (find .
# -exec $G secret set {} +, sudo cp $G secret set ...) is read as gh only for
# a command group its next words name (K lines), as the literal check reads
# every gh word (check_built_gh's argument mode), and only when the command
# may run its arguments (runsargs) or the command shows gh for the word
# (built_names_gh), so echo $X pr merge 3 passes. This is best-effort: an
# argument a command runs as a command line (parallel $G set ::: FOO with a
# value it doesn't set) isn't read, and the token's permissions guard
# secrets and repo settings (decision 0054).
# T lines give each built word the scan reads, with its next word, as
# segments read them (segkey), for built_gh_segments: a word there that the
# scan read is one this pass judged with its quotes, or the whole text of an
# eval, trap or bash -c (eval "$(ssh-agent -s)", trap -- "$X" 0), which the
# hook reads as eval on built text, not as a command word.
# shellcheck disable=SC2016 # awk program, not shell
check_scanned_gh() {
  local tag seg a b nm w s t
  while IFS=$TAB read -r tag seg a b nm w s t; do
    [ -n "$seg" ] || continue
    case "$tag" in
      T) BUILT_TOP="$BUILT_TOP$seg$NL"; continue ;;
      U) if [ "$b" = 1 ] || [ "$seg" = - ] || word_splits "$seg" "$a"; then check_built_split "${nm#:}" "${w#:}" "${s#:}" "${t#:}"; fi; continue ;;
      B) check_built_gh 1 "$seg" "${a#:}" "${b#:}"; continue ;;
      K) if [ "$a" = 1 ] || built_names_gh "${b#:}" "${nm#:}"; then check_built_gh 2 "$seg" "${b#:}" "${nm#:}"; fi; continue ;;
    esac
    case "$(gh_sub "$seg")" in
      api|"api "*) case "$CHECKED_GH" in *"${NL}api$NL"*|*"${NL}api "*) continue ;; esac ;;
    esac
    check_gh "$seg"
  done <<SCANNED_GH_EOF
$(scan_lines "$SCAN_UNESC$SCAN_CMDWORD_AWK$WORD_AWK"'
    function ghw(v) { return (v == "gh" || v ~ /\/gh$/) && v !~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/ }
    ($1 == "W" || $1 == "F") && !($2 in seen) { seen[$2] = 1; o[++n] = $2 }
    $1 == "W" {
      r = substr($4, 2); v = unesc(r); c = ++nw[$2]; wv[$2, c] = v; lw[$2] = c
      if (ghw(v)) g[$2] = g[$2] " " c
      if (v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/) assign(v)
      else if (v ~ /^[A-Za-z_][A-Za-z0-9_]*$/) bare[v] = 1
      pre = !($2 in CW)
      cw = pre && cmdword(r, "^(time|builtin|command|exec)$")
      if (pre && !cw) { if (v == "command") cv[$2] = 0; else if (($2 in cv) && v ~ /^-[A-Za-z]*[vV]/) cv[$2] = 1 }
      if (cw && cv[$2]) cw = 0
      if (cw && runsargs(v)) ra[$2] = 1
      if (WM[$2]) cw = wrapword($2, v)
      else if (cw && wrapper(v)) wrapon($2, v)
      else if (pre && !cw && v == "exec") wrapon($2, v)
      if ($3 ~ /^1/ && built(r)) top[$2] = top[$2] " " c
      if ($3 ~ /^1/ && built(r) && v !~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/) {
        kind[$2, c] = cw ? "B" : "K"
        if (maygh(r)) cand[$2] = cand[$2] " " c
      }
      next
    }
    $1 == "E" && ($2 in lw) && !(($2, lw[$2]) in es) { es[$2, lw[$2]] = $3 "\t" $4 }
    $1 == "F" && (($2 in g) || ($2 in cand)) { wv[$2, ++nw[$2]] = ($3 == "I") ? "--input " unesc(substr($8, 2)) : "-" $3 " " unesc(substr($7, 2)) "=" unesc(substr($8, 2)) }
    function before(v) { gsub(/[[:space:]<>]/, "_", v); if (ghw(v)) v = v "_"; return v }
    END {
      for (k = 1; k <= n; k++) {
        id = o[k]; m = split(g[id], gi, " ")
        for (x = 1; x <= m; x++) {
          s = ""
          for (y = 1; y <= nw[id]; y++) { v = wv[id, y]; if (y < gi[x] + 0) v = before(v); s = s " " v }
          print "G\t" substr(s, 2)
        }
        m = split(top[id], ci, " ")
        for (x = 1; x <= m; x++) print "T\t" segkey(wv[id, ci[x]], wv[id, ci[x] + 1])
        m = split(cand[id], ci, " ")
        for (x = 1; x <= m; x++) {
          c = ci[x] + 0; s = ""; t = ""
          for (y = 1; y < c; y++) s = s " " before(wv[id, y])
          for (y = c + 1; y <= nw[id]; y++) t = t " " wv[id, y]
          w = wv[id, c]; kd = kind[id, c]; nm = varname(w); wn = "\t:" untab(uname(w)) "\t:" untab(w)
          if (kd == "B") {
            print "B\t" substr(s " gh" t, 2) wn
            if (!known(nm) || splitsat(w)) print "U\t" (((id, c) in es) ? es[id, c] : "-\t-") "\t" splitsat(w) "\t:" untab(uname(w)) "\t:" untab(w) "\t:" untab(s) "\t:" untab(t)
          } else if (ghgroup(t)) print "K\t" substr(s " gh" t, 2) "\t" (ra[id] + 0) wn
          for (y = 1; nm != "" && y <= an[nm]; y++) {
            v = av[nm, y]; sub(/^[[:space:]]+/, "", v)
            if (v ~ /[$`]/ || !ghw(substr(v, 1, (match(v, /[[:space:]]/) ? RSTART - 1 : length(v))))) continue
            u = v t; sub(/^[^[:space:]]+/, "", u)
            if (kd == "B" || ghgroup(u)) print kd "\t" substr(s " " v t, 2) (kd == "K" ? "\t1" : "")
          }
        }
      }
    }')
SCANNED_GH_EOF
}

# cat_free_seg <segment>: the segment is one of TEXT's with the bodies of
# heredocs to a plain cat cut (cat_bodies_cut), so it isn't only a line cat
# prints. Those segments are read once (CAT_FREE_SEGS).
CAT_FREE_SEGS=""
cat_free_seg() {
  [ -n "$CAT_FREE_SEGS" ] || CAT_FREE_SEGS="$NL$(segments "$(printf '%s\n' "$TEXT" | cat_bodies_cut)")$NL"
  case "$CAT_FREE_SEGS" in *"$NL$1$NL"*) return 0 ;; esac
  return 1
}

# RUNS_GH: 1 once check_gh has read a gh command, or a command word that
# may be gh, in the command.
RUNS_GH=0
# gh_config_named: the command names GH_CONFIG_DIR, XDG_CONFIG_HOME,
# XDG_DATA_HOME or HOME other than to read them ($GH_CONFIG_DIR,
# ${GH_CONFIG_DIR}): GH_CONFIG_DIR=/tmp/x gh w, export XDG_CONFIG_HOME=...,
# XDG_DATA_HOME=/tmp/x gh w (gh's extensions folder), HOME=/tmp/y gh w (both
# folders), or sets one in a ${NAME:=...} (set -a; : "${GH_CONFIG_DIR:=...}").
# Read with quotes and backslashes out, so GH_CONFIG""_DIR and
# GH_CONFIG\_DIR count (PR 222 review), but not in what a gh command only
# sends or a plain cat only prints (gh_args_cut data: --body "$(cat <<'EOF'
# ...)" naming HOME), and from the scan's words with $'...' decoded (issue
# 218). HOME, common in prose, counts only where the command may set it
# (PR 222 review, round 2): HOME=, HOME+=, ( HOME = 1 ), a value that names
# it (declare -n r=HOME, n=HOME for ${!n:=...}), a word of a command that
# sets the names it is given (read, mapfile, printf, getopts, for, select,
# declare, typeset, local, readonly, export, unset, env, let, coproc, wait),
# or any mention beside a nameref (declare -n r; read r <<< HOME).
gh_config_named() {
  case "$TEXT" in
    *GH_CONFIG_DIR*|*XDG_CONFIG_HOME*|*XDG_DATA_HOME*|*HOME*|*"\$'"*) ;;
    *) printf '%s\n' "$TEXT" | tr -d "\"'\\\\\n" | grep -Eq 'GH_CONFIG_DIR|XDG_(CONFIG|DATA)_HOME|HOME' || return 1 ;;
  esac
  local t
  t=$(gh_args_cut data | tr -d "\"'\\\\"; scan_cmd_words)
  # shellcheck disable=SC2016 # a regex, not shell
  printf '%s\n' "$t" | grep -Eq '(^|[^A-Za-z0-9_${])(GH_CONFIG_DIR|XDG_CONFIG_HOME|XDG_DATA_HOME)([^A-Za-z0-9_]|$)|[{](GH_CONFIG_DIR|XDG_CONFIG_HOME|XDG_DATA_HOME|HOME):?=' && return 0
  # shellcheck disable=SC2016 # a regex, not shell
  printf '%s\n' "$t" | grep -Eq '(^|[^A-Za-z0-9_${])HOME([^A-Za-z0-9_]|$)' || return 1
  # shellcheck disable=SC2016 # a regex, not shell
  printf '%s\n' "$t" | grep -Eq '(^|[^A-Za-z0-9_${])HOME(\[[^]]*\])?[[:space:]]*([-+*/%&|^]|<<|>>)?=([^=]|$)|=HOME([^A-Za-z0-9_]|$)' && return 0
  { segments "$(gh_args_cut data)"; scan_cmd_words; } | awk "$CMDWORD_AWK"'{
      i = cmdword("^(time|builtin|command|exec|eval|nohup|nice|--)$")
      if (i > NF || $i !~ /^((.*\/)?env|read|mapfile|readarray|printf|getopts|for|select|declare|typeset|local|readonly|export|unset|let|coproc|wait)$/) next
      if ($i ~ /^(declare|typeset|local)$/) for (j = i + 1; j <= NF; j++) if ($j ~ /^-[A-Za-z]*n/) nr = 1
      for (j = i + 1; j <= NF; j++) if ($j == "HOME") f = 1
    } END { exit !(f || nr) }'
}

# BUILT_SUB: check_gh refused a command whose command word and subcommand
# the shell builds, read as gh by check_built_gh.
BUILT_GH=0
BUILT_SUB=0
# SEG_PASS: check_gh runs from the segment pass (check_segment), which reads
# every line of TEXT, text cat prints too, as a command.
SEG_PASS=0
# BUILT_TOP: the built words check_scanned_gh read, each with its next
# word, one a line, so built_gh_segments leaves them to it.
BUILT_TOP=""
# check_built_gh <mode> <segment>: check_gh on a command with a word the
# shell builds read as gh (issue 216). Mode 1: the word is the command word
# or runs as one (after env, nohup, timeout...), so a built word right after
# it, or after a guarded command group right after it, can be any gh
# command and is refused. Mode 2: the word is another
# command's argument, so only what its next words name counts. Any reason
# it gives comes with one that says why the command was read as gh.
# CHECKED_GH is left as it was, so a plain gh api call isn't skipped for
# this one. With a third and fourth argument, the variable the word starts
# with and the word (uname), nothing is read when the command shows that the
# word isn't gh (built_not_gh: P=python3; "$P" "$f").
check_built_gh() {
  local before=$AL_REASONS checked=$CHECKED_GH
  [ -n "${3:-}" ] && built_not_gh "$3" "$4" && return
  BUILT_GH=$1; BUILT_SUB=0
  check_gh "$2"
  BUILT_GH=0; CHECKED_GH=$checked
  if [ "$AL_REASONS" != "$before" ] && [ "$BUILT_SUB" = 0 ]; then
    al_add_reason "A command word the shell builds (G=gh; \$G ..., \$(echo gh) ..., \${G:-gh} ..., also after env, nohup, timeout, xargs or sudo) is read as gh, since that word may be gh. Write gh out (gh pr merge <number>, gh api ...), so the hard stops read the command that runs."
  fi
}
# built_names_gh <name> <word>: the command shows gh for a built word: gh
# stands in the word ($(echo gh), {gh,}, "$D/gh") or after its variable's
# name in one simple command (G=$(echo gh), a=(gh secret), read G <<< gh,
# for G in gh; set for $@ and $1), read with quotes and backslashes out, to
# the end of a $( ), ( ) or backticks that open there (G=$(true && command
# -v gh)) and with what += adds joined on (G=g; G+=h). A gh that runs in a
# $( ) prints a value, so X=$(gh pr view 3) alone names none. A gh in a
# heredoc that read reads isn't seen (decision 0054).
built_names_gh() {
  local nm=$1
  printf '%s\n' "$2" | tr -d "\"'\\\\" | grep -Eq '(^|[^A-Za-z0-9_])gh([^A-Za-z0-9_]|$)' && return 0
  # shellcheck disable=SC2016 # patterns, not shell
  case "$nm:$2" in :'$'[0-9]*|:'${'[0-9]*|[!A-Za-z_:]*) nm='set' ;; :*) return 1 ;; esac
  # shellcheck disable=SC2016 # awk program, not shell
  printf '%s\n' "$TEXT" | tr -d "\"'\\\\" | LC_ALL=C awk -v nm="$nm" '
    { s = s "\n" $0 }
    END {
      while (match(s, /([$][(]|[`;&|\n])[ \t\n]*gh[ \t\n]/)) s = substr(s, 1, RSTART + RLENGTH - 4) "_" substr(s, RSTART + RLENGTH - 1)
      s = s "\n"; N = length(s); L = length(nm)
      for (p = 2; p <= N - L; p++) {
        if (substr(s, p, L) != nm || substr(s, p - 1, 1) ~ /[A-Za-z0-9_$]/ || substr(s, p + L, 1) ~ /[A-Za-z0-9_]/) continue
        if (substr(s, p - 1, 1) == "{" && substr(s, p + L, 2) !~ /^:?=/) continue
        v = ""; d = t = 0
        for (q = p + L; q <= N; q++) {
          c = substr(s, q, 1)
          if (c == "(") d++; else if (c == ")" && d) d--; else if (c == "`") { d += t ? -1 : 1; t = !t }
          else if (d <= 0 && c ~ /[;&|\n]/) break
          v = v c
        }
        if (v ~ /^[+]=/) v = val substr(v, 3)
        if (v ~ /^=/) val = v
        if (v ~ /[^A-Za-z0-9_]gh([^A-Za-z0-9_]|$)/) { hit = 1; break }
      }
      exit !hit
    }'
}
# built_not_gh <name> <word>: the word is $NAME or ${NAME}, and the command
# shows that it isn't gh (set_not_gh). A name bash sets by itself never
# counts. The answer is the same for each use of NAME, so it is worked out
# once per name and kept while TEXT is the same (NOT_GH, NAME=0 or 1 lines).
NOT_GH=$NL NOT_GH_TEXT=""
built_not_gh() {
  local r=1
  case "$2" in "\$$1"|"\${$1}") ;; *) return 1 ;; esac
  case "$1" in
    ''|*[!A-Za-z0-9_]*|[0-9]*) return 1 ;;
    _|REPLY|OPT*|MAPFILE|COPROC*|BASH*|FUNCNAME|DIRSTACK|PIPESTATUS|PWD|OLDPWD|COMP*|READLINE*) return 1 ;;
  esac
  [ "$NOT_GH_TEXT" = "$TEXT" ] || NOT_GH=$NL NOT_GH_TEXT=$TEXT
  case "$NOT_GH" in *"$NL$1=0$NL"*) return 0 ;; *"$NL$1=1$NL"*) return 1 ;; esac
  set_not_gh "$1" && r=0
  NOT_GH="$NOT_GH$1=$r$NL"
  return "$r"
}
# set_not_gh <name>: the command starts with plain statements (NAME=value,
# with export or readonly or not, cd and set, each ended by ; or a newline),
# which always run in this shell, and one of them sets NAME to a plain word
# that isn't gh and doesn't run its next words (P=python3; "$P" "$f"). Or the
# first command after them loops over such words and paths with an extension
# (for f in tests/*.sh; do "$f" "$TMP"; done), and only that loop reads NAME.
# Each other mention only reads it, after it is set (issue 238). An
# assignment anywhere else may never take effect (in a ( ), a pipe, a
# function or after &&, PR 256 review), so it leaves the word as one that may
# be gh. So do read NAME, declare -n r=NAME, any code or name the hook can't
# read that could set NAME, a value that holds gh, and an IFS set for more
# than one read, since the shell splits $NAME by it. So does a command that
# also names a shell, or runs a file by its path (./x.sh) or a command word
# from a variable these statements don't set to a plain word: NAME may stand
# in text that one runs, where it isn't set.
# shellcheck disable=SC2016 # awk program, not shell
set_not_gh() {
  case "$TEXT" in *"\$'"*\\[xuUc0-7]*) return 1 ;; *"$1="*|*"for $1 in "*) ;; *) return 1 ;; esac
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v nm="$1" "$WORD_AWK"'
    function plain(v) { return v ~ /^[A-Za-z0-9_.\/+-]+$/ && v !~ /gh/ && !wrapper(v) && v !~ /^(.*\/)?(eval|source|[.]|command|builtin|trap|time|coproc)$/ }
    function bareq(v) { gsub(/["\047\\]/, "", v); return v }
    # reads(v, ok): v names NAME only to read it, and not at all unless ok.
    function reads(v, ok,   p, pre) {
      v = " " v " "
      for (p = 2; p <= length(v) - L; p++) {
        if (substr(v, p, L) != nm || substr(v, p - 1, 1) ~ /[A-Za-z0-9_]/ || substr(v, p + L, 1) ~ /[A-Za-z0-9_]/) continue
        pre = substr(v, p > 3 ? p - 3 : 1, p > 3 ? 3 : p - 1)
        if (!ok || pre !~ /[$]([{][#!]?)?$/ || substr(v, p + L, 2) ~ /^:?=/) return 0
      }
      return 1
    }
    { s = s $0 "\n" }
    END {
      L = length(nm); b = s; gsub(/\\\n/, " ", b); b = "\n" bareq(b)
      gsub(/IFS=[^ ;&|\n]*[ \t]+read[ \t]/, "read ", b)
      if (b ~ /[^A-Za-z0-9_${]IFS[^A-Za-z0-9_]/) exit 1
      if (b ~ /[^A-Za-z0-9_.-](ba|da|z|k|s)?sh([^A-Za-z0-9_.-]|$)/) exit 1
      v = "[$]([A-Za-z_][A-Za-z0-9_]*|[{][A-Za-z_][A-Za-z0-9_]*[}]|[(][^()\"\047`\\\\#<]*[)])"
      v = "([A-Za-z0-9_./+:@%,=~-]|" v "|\047[^\047]*\047|\"([^\"`\\\\$]|" v ")*\")"
      while (match(s, "^[ \t\n]*(#[^\n]*\n|((export|readonly)[ \t]+)?([A-Za-z_][A-Za-z0-9_]*=" v "*[ \t]*)+[;\n]|(cd|set)([ \t]+" v "+)+[ \t]*[;\n])")) {
        w = bareq(substr(s, 1, RLENGTH - 1)); s = substr(s, RLENGTH + 1)
        if (w ~ /^[ \t\n]*#/) continue
        sub(/^[ \t\n]*((export|readonly)[ \t]+)?/, "", w); sub(/[ \t]+$/, "", w)
        if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) pl[substr(w, 1, index(w, "=") - 1)] = plain(substr(w, index(w, "=") + 1))
        if (index(w, nm "=") == 1) { if (!plain(substr(w, L + 2))) exit 1; good = 1 }
        else if (!reads(w, good)) exit 1
      }
      pl[nm] = 1
      while (match(b, /[;&|(\n][ \t]*((do|then|else|elif|if|while|until|time|exec|nohup|sudo|env|!|[{]|[A-Za-z_][A-Za-z0-9_]*=[^ \t\n;&|()<>]*)[ \t]+)*[^ \t\n;&|()<>]+/)) {
        w = substr(b, RSTART + 1, RLENGTH - 1); b = substr(b, RSTART + RLENGTH); sub(/^.*[ \t]/, "", w)
        if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
        if (w ~ /\// || (w ~ /^[$]/ && !pl[varname(w)])) exit 1
      }
      s = bareq(s)
      if (match(s, "^[ \t\n]*for[ \t]+" nm "[ \t]+in[ \t]+[A-Za-z0-9_./*?+ \t-]+[;\n][ \t\n]*do[ \t\n]")) {
        w = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1); sub(/[;\n][ \t\n]*do[ \t\n]$/, "", w)
        n = split(w, a, " ")
        for (k = 4; k <= n; k++) if (!plain(a[k]) && a[k] !~ /\/[A-Za-z0-9_*?+-]*[.][A-Za-z0-9]+$/) exit 1
        if (!match(s, /[ \t\n;]done[^A-Za-z0-9_]/) || !reads(substr(s, 1, RSTART), 1)) exit 1
        s = substr(s, RSTART + RLENGTH); good = 0
      }
      exit !reads(s, good)
    }' || return 1
  ! evals_built && ! sources_code && ! funsub_built && ! assigns_built_name
}
# check_built_split <name> <word> <before> <after>: a built command word that
# may be gh splits into more words and has a value the command doesn't set
# as plain text (U lines), so it may hold gh's command group and subcommand
# too (G=$(echo gh secret); $G set FOO, a=(gh secret); "${a[@]}" set FOO).
# The B line read it as gh with its next words; here each gh command group
# the checks guard that the word itself or a value the command gives it
# names (built_value_runs) is read in as well, with the words after that
# group in the same text, as check_built_gh's mode 1. A word whose text and
# values name no such group is left to the B line, so $PYTHON -m pytest and
# a commit message line that starts with $EDITOR pass (PR 221 review, round
# 3). A value the command can't show, such as one read from a file or set
# before the command, isn't read: best-effort (decision 0054).
check_built_split() {
  local run before=$AL_REASONS
  while IFS= read -r run; do
    [ -n "$run" ] || continue
    check_built_gh 1 "$3 gh $run$4"
  done <<CBS_EOF
$(built_value_runs "$1" "$2")
CBS_EOF
  [ "$AL_REASONS" = "$before" ] || built_split_reason
}
# built_value_runs <name> <word>: for each gh command group the checks guard
# (gh_group_guarded) named in the word's own text or in a value the command
# gives the variable it names, that group and the words after it there, one
# a line. Values are read from TEXT: each NAME= or NAME+= at the start of a
# word, its value to the end of that word with quotes, $( ) and ( ) kept
# (G=$(echo gh secret), a=(gh secret), export X='gh secret'), and for $@
# or $*, the words of each set command (set -- gh secret).
# shellcheck disable=SC2016 # awk program, not shell
built_value_runs() {
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v nm="$1" -v w="$2" '
    function runs(text,   n, tk, k, j, r) {
      n = split(text, tk, /[^A-Za-z0-9_-]+/)
      for (k = 1; k <= n; k++) {
        if (tk[k] !~ /^(alias|extensions?|ext|pr|repo|secret|variable|ruleset|workflow|run|cache|api)$/) continue
        r = ""; for (j = k; j <= n; j++) if (tk[j] != "") r = r " " tk[j]
        if (!(r in seen)) { seen[r] = 1; print substr(r, 2) }
      }
    }
    # val(p, cmd): the text from p to the end of its word (cmd: of its
    # command), with quotes, $( ) and ( ) read as the shell nests them.
    function val(p, cmd,   o, c, d, st) {
      o = ""; d = 0
      for (; p <= L; p++) {
        c = substr(s, p, 1); st = d ? S[d] : ""
        if (st == "\047") { if (c == "\047") d--; o = o c; continue }
        if (c == "\\") { o = o c substr(s, p + 1, 1); p++; continue }
        if (st == "\"") {
          if (c == "\"") d--
          else if (c == "$" && substr(s, p + 1, 1) == "(") { S[++d] = "("; o = o c; c = "("; p++ }
          o = o c; continue
        }
        if (c == "\047" || c == "\"" || c == "(") S[++d] = c
        else if (c == ")") { if (!d) break; d-- }
        else if (!d && (c ~ /[;&|<>\n]/ || (!cmd && c ~ /[ \t]/))) break
        o = o c
      }
      return o
    }
    { s = s $0 "\n" }
    END {
      L = length(s); runs(w)
      if (nm == "") exit
      if (nm == "@" || nm == "*") { k = "set"; e = "[ \t]" } else { k = nm; e = "[+]?=" }
      for (p = 1; p <= L; p++) {
        if (substr(s, p, length(k)) != k) continue
        if (p > 1 && substr(s, p - 1, 1) !~ /[ \t\n;&|(`{\047"]/) continue
        rest = substr(s, p + length(k))
        if (!match(rest, "^" e)) continue
        runs(val(p + length(k) + RLENGTH, nm == "@" || nm == "*"))
      }
    }'
}
# built_cut_reason: the reason for a command word that a $( ) or backticks
# build inside a string the shell runs (bash -c, eval, trap), which the
# segments cut, so the words it makes can't be read.
built_cut_reason() {
  al_add_reason "A command word a \$( ) or backticks build inside a string the shell runs (bash -c '\$(echo gh) secret set ...', eval or trap): it may be gh and hold gh's command group and subcommand, and the hard stops can't read the words it makes. Write the command out."
}
# built_split_reason: the reason for a built command word that may be gh,
# splits into more words and has a value the command sets to text that
# names a gh command group.
built_split_reason() {
  al_add_reason "A command word the shell builds that may be gh and splits into more words (\$G or \$(echo gh) unquoted, \"\$@\", \"\${a[@]}\", a brace expansion or a pattern), with a value that names a gh command group (G=\$(echo gh secret); \$G set ..., a=(gh secret); \"\${a[@]}\" set ...), is read as gh with that group, since it may hold gh's command group and subcommand. Write the gh command out."
}

# built_gh_segments: each command, read as segments from the gh_args_cut
# data text (quotes out), with a word the shell builds that may make gh, as
# check_scanned_gh reads them, so a built gh inside a $( ), an eval, trap or
# bash -c string, or a heredoc fed to a shell counts too (issue 216): its
# command word (past NAME=value words, the shell's own words, and builtin,
# command, eval, exec and trap, as cmd_heads reads them, and past
# redirects), the command a wrapper runs (env, nohup and the like, as
# wrapword reads it), or the word after a shell's -c (bash -c '$X secret
# set ...', bash -c '$0 ...' gh: PR 221 review), as B lines; a value read
# from the segments' own NAME=value words only when a segment holds nothing
# else, since quotes are out (G='gh secret' reads as G=gh secret); and, for
# such a word whose value isn't read, a U line with the word, its next word,
# the segment, the word's variable name, the word, and the words before and
# after it, which check_segments_built reads with check_built_split unless
# check_scanned_gh read that word (BUILT_TOP) or the segment
# is only a gh command's data (a body line of gh pr comment <<EOF). Any
# other built word that may be gh, as K lines, with 1 when the command may
# run its arguments (runsargs, or a shell). Each line also gives its
# segment, so check_segments_built reads B and K lines, as U lines, only
# where the segment isn't text cat prints. A redirect and its target
# (>"$LOG", 2> "$ERR") are never a command word, and command -v and -V run
# none. Backticks are read as $( ), so a command word they build (bash -c
# '`echo gh` secret set ...') leaves a $ where segments cut it, as $( )
# does. A word that ends in a $ with more words after it is a $ the shell
# leaves as it is ($ npm test in a message), not a $( ) that segments cut.
# shellcheck disable=SC2016 # awk program, not shell
built_gh_segments() {
  printf '%s\n' "$TEXT" | grep -q '[$`{*?[]' || return 0
  segments "$(gh_args_cut data | ticks_as_subst)" | awk "$CMDWORD_AWK$WORD_AWK"'
    { L[++n] = $0; plain = 1
      for (k = 1; k <= NF; k++) if ($k !~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/) plain = 0
      for (k = 1; k <= NF; k++) {
        if ($k ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/) { assign($k); if (!plain) { nm = $k; sub(/[+]?=.*/, "", nm); unk[nm] = 1 } }
        else if ($k ~ /^[A-Za-z_][A-Za-z0-9_]*$/) bare[$k] = 1
      }
    }
    END {
      for (j = 1; j <= n; j++) {
        $0 = L[j]
        i = cmdword("^(time|builtin|command|eval|exec|trap|--)$")
        while (i <= NF && $i ~ /^[<>]/) i += ($i ~ /^[<>]+$/) ? 2 : 1
        sh = 0; s = ""; rd = 0; ws = 0; WM[j] = 0; cmv = 0; ra = 0
        for (y = 1; y < i; y++) {
          if ($y == "exec") { wrapon(j, "exec"); ws = y }
          if ($y == "command") cmv = -1; else if (cmv && $y ~ /^-[A-Za-z]*[vV]/) cmv = 1
        }
        if (cmv == 1) i = NF + 1
        for (k = 1; k <= NF; k++) {
          if (rd || $k ~ /^[<>]/) { rd = !rd && $k ~ /^[<>]+$/; s = s " " $k; continue }
          iscw = 0
          if (WM[j] && k > ws) iscw = wrapword(j, $k)
          else if (k == i) { iscw = 1; if (wrapper($k)) { wrapon(j, $k); ws = k } }
          if (iscw && runsargs($k)) ra = 1
          if (built($k) && maygh($k) && $k !~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/ && !($k ~ /[$]$/ && k < NF)) {
            kd = (iscw || (sh && k > 1 && $(k - 1) ~ /^-[A-Za-z]*c$/)) ? "B" : "K"
            t = ""; for (y = k + 1; y <= NF; y++) t = t " " $y
            nm = varname($k); wn = "\t:" uname($k) "\t:" $k
            if (kd == "B") {
              print "B\t" substr(s " gh" t, 2) "\t" L[j] wn
              if (!known(nm) || splitsat($k)) print "U\t" segkey($k, $(k + 1)) "\t" L[j] "\t:" uname($k) "\t:" $k "\t:" s "\t:" t
            } else if (ghgroup(t)) print "K\t" substr(s " gh" t, 2) "\t" L[j] "\t" ra wn
            for (y = 1; known(nm) && y <= an[nm]; y++) {
              v = av[nm, y]; split(v, vw, " ")
              if (!(vw[1] == "gh" || vw[1] ~ /\/gh$/)) continue
              u = v t; sub(/^[^ ]+/, "", u)
              if (kd == "B" || ghgroup(u)) print kd "\t" substr(s " " v t, 2) "\t" L[j] (kd == "K" ? "\t1" : "")
            }
          }
          if (shellw($k)) sh = ra = 1
          v = $k; if (v == "gh" || v ~ /\/gh$/) v = v "_"; s = s " " v
        }
      }
    }'
}

# check_segments_built: the checks on built_gh_segments' lines. A B or K
# line (check_built_gh) is read only when its segment isn't text cat
# prints: one of the segments of gh_args_cut's data text with the bodies of
# quoted heredocs to a plain cat cut (cat_bodies_cut: gh pr create --body
# "$(cat <<'EOF' with a line that quotes "$NODE" "$SCRIPT_DIR/build.js",
# PR 221 review, round 4), read once (DATA_SEGS), so a $( ) in a gh field
# (--body "$(G=gh; $G secret set ...)") still counts. A U line is read
# (check_built_split) when the word is not one check_scanned_gh read
# (BUILT_TOP), and only when its segment is code, not only a gh command's
# data or text cat prints: one of the segments of gh_args_cut's code text
# with those bodies cut (git commit -m "$(cat <<'EOF' with a line that
# starts with $HOME), read once (CODE_SEGS). A $( ) or backticks cut at the
# segment's end (bash -c '$(echo gh) secret set ...') hide both the words
# it makes and the words after it, so that one is refused
# (built_cut_reason).
CODE_SEGS="" DATA_SEGS=""
check_segments_built() {
  local tag seg line nm w s t
  while IFS=$TAB read -r tag seg line nm w s t; do
    [ -n "$seg" ] || continue
    case "$tag" in
      U) case "$NL$BUILT_TOP" in *"$NL$seg$NL"*) continue ;; esac
         [ -n "$CODE_SEGS" ] || CODE_SEGS="$NL$(segments "$(gh_args_cut code | cat_bodies_cut | ticks_as_subst)")$NL"
         case "$CODE_SEGS" in *"$NL$line$NL"*) ;; *) continue ;; esac ;;
      *) [ -n "$DATA_SEGS" ] || DATA_SEGS="$NL$(segments "$(gh_args_cut data | cat_bodies_cut | ticks_as_subst)")$NL"
         case "$DATA_SEGS" in *"$NL$line$NL"*) ;; *) continue ;; esac ;;
    esac
    case "$tag" in
      B) check_built_gh 1 "$seg" "${nm#:}" "${w#:}" ;;
      K) if [ "$nm" = 1 ] || built_names_gh "${w#:}" "${s#:}"; then check_built_gh 2 "$seg" "${w#:}" "${s#:}"; fi ;;
      U) # A $( ) or backticks at the end of a segment were cut there, so
         # neither what it prints nor the words after it can be read
         # (bash -c '$(echo gh) secret set ...').
         w=${w#:}
         if [ "${w%\$}" != "$w" ]; then built_cut_reason; else check_built_split "${nm#:}" "$w" "${s#:}" "${t#:}"; fi ;;
    esac
  done <<CSB_EOF
$(built_gh_segments)
CSB_EOF
}

# ticks_as_subst: stdin with each pair of backticks (not after a backslash)
# written as $( and ), so segments leave a $ where a command word they build
# starts, as for $( ).
ticks_as_subst() {
  LC_ALL=C awk '{ s = s $0 "\n" } END {
      if (index(s, "`") == 0) { printf "%s", s; exit }
      o = ""; t = 0; L = length(s)
      for (k = 1; k <= L; k++) {
        c = substr(s, k, 1)
        if (c == "\\") { o = o c substr(s, k + 1, 1); k++; continue }
        if (c == "`") { o = o (t ? ")" : "$("); t = !t; continue }
        o = o c
      }
      printf "%s", o
    }'
}

# cat_bodies_cut: stdin with the body of each heredoc to a plain cat whose
# line ends with the delimiter, so it neither pipes nor writes a file there,
# cut: text cat prints, wherever it sits, unless a shell runs it as code: a
# $(cat ...) that is the string after a shell's -c or an argument of eval
# (bash -c "$(cat <<'X', issue 216) is kept. A $(cat ...) given to any other
# command (git commit -m "$(cat <<'EOF', curl -d "$(cat <<'EOF') is data.
# Of an unquoted heredoc (<<EOF), whose body the shell expands, a line with
# a $( ), a backtick or a ${ ...; } is kept, since that part runs. A line
# that ends in a backslash goes on in the next, so gh pr create \ then
# --body "$(cat <<'EOF' on the next line reads as gh's. Nothing is cut when
# what is left shows that cat may not be the cat binary (cat_may_run: cat()
# { bash; }, PATH=...), as gh_args_cut reads it, or when the text holds a \'
# after a $', which this walk doesn't read as gh_args_cut does (inside
# $'...' it doesn't end the quote), so a body line such as G=gh; $G secret
# set X there is still read as code (PR 223 review, round 4). Where the text
# left still holds a process substitution, <( ) or >( ), cat's output may go
# to a command that runs it (bash <(cat <<'EOF', exec > >(bash)), so only a
# $(cat ...) given to git commit, git tag or gh is cut. One that only a cut
# body or a commit message names (diff <(a) <(b)) doesn't count (issue 247),
# unless a word of the command names a shell, source, eval or xargs, which
# may run that body from a variable or a file. A body that holds both one
# and a << is always kept: this walk reads lines, not quotes, so its cat
# <<'EOF' line may be only text in a quoted word, and the lines after it
# commands. For the same reason a body that never ends is kept when it holds
# a process substitution. A $( ) may close on the delimiter's line (EOF)"),
# which ends the body there, as in bash; the rest of that line goes on with
# the command the $( ) sits in, so it is read after that command's words.
cat_bodies_cut() {
  local in out
  in=$(cat)
  case "$in" in *"\$'"*"\\'"*) printf '%s\n' "$in"; return ;; esac
  out=$(printf '%s\n' "$in" | cat_bodies_awk)
  case "$in" in *'<('*|*'>('*)
    # shellcheck disable=SC2016 # awk condition, not shell
    case "$(sent_words_cut "$out")$(scan_text; scan_lines '$1 == "W" && substr($4, 2) ~ /^((.*\/)?(ba|z|da|k)?sh|source|[.]|eval|xargs)$/ { print "<("; exit }')" in
      *'<('*|*'>('*) out=$(printf '%s\n' "$in" | cat_bodies_awk 1) ;;
    esac ;;
  esac
  if cat_may_run "$out"; then printf '%s\n' "$in"; else printf '%s\n' "$out"; fi
}
# cat_bodies_awk [1]: stdin with cat_bodies_cut's bodies cut, whatever cat
# is. With 1, only those of a $(cat ...) given to git commit, git tag or gh.
# shellcheck disable=SC2016 # awk program, not shell
cat_bodies_awk() {
  LC_ALL=C awk -v sent="${1:-0}" "$WORD_AWK"'
    function data(pre,   n, w, k, sh) {
      insub = (pre ~ /[$][(][ \t]*$/)
      if (!insub) return !sent
      sub(/["]?[$][(][ \t]*$/, "", pre); head = pre
      if (match(pre, /.*[;&|(`]/)) pre = substr(pre, RLENGTH + 1)
      gsub(/^[ \t]+|[ \t]+$/, "", pre)
      n = split(pre, w, /[ \t]+/); sh = 0
      for (k = 1; k <= n; k++) {
        if (w[k] == "eval") return 0
        if (shellw(w[k])) sh = 1
        else if (sh && k == n && w[k] ~ /^-[A-Za-z]*c$/) return 0
      }
      if (sent) return pre ~ /^(gh|git([ \t]+-[Cc][ \t]+[^ \t]+)*[ \t]+(commit|tag))[ \t]/
      return 1
    }
    d != "" {
      t = $0; if (dash) sub(/^\t+/, "", t)
      if (t != d && !(insub && index(t, d ")") == 1)) { bd = bd $0 "\n"; if (uq && $0 ~ /[$][(]|`|[$][{][ \t\n|]/) run = run $0 "\n"; next }
      if (bd ~ /[<>][(]/ && bd ~ /<</) printf "%s", bd; else printf "%s", run
      print
      if (t == d) { d = ""; next }
      cont = head; $0 = substr(t, length(d) + 2); d = ""; shown = 1
    }
    { if (!shown) print; shown = 0; ln = $0; t = $0; nb = 0; while (sub(/\\$/, "", t)) nb++ }
    match($0, /(^|[^A-Za-z0-9_.\/-])cat([ \t]+-[^ \t<]*)*[ \t]*<<-?[ \t]*(\047[A-Za-z0-9_.-]+\047|"[A-Za-z0-9_.-]+"|\\[A-Za-z0-9_.-]+|[A-Za-z0-9_.-]+)[ \t]*$/) && data(cont substr($0, 1, RSTART - (substr($0, RSTART, 1) == "c" ? 1 : 0))) {
      d = $0; sub(/^.*<</, "", d); dash = (d ~ /^-/); sub(/^-?[ \t]*/, "", d); sub(/[ \t]*$/, "", d); uq = (d !~ /["\047\\]/); gsub(/["\047\\]/, "", d); bd = run = ""
    }
    { cont = (nb % 2) ? cont substr(ln, 1, length(ln) - 1) " " : "" }
    END { if (d != "" && bd ~ /[<>][(]/) printf "%s", bd }'
}

# API_HIDDEN: api_get_hidden found that a call read as a GET may be a write.
API_HIDDEN=0
# api_get_hidden: 0 when a gh api call the hook reads as a GET (it sees no
# -X/--method, field or --input) may still pass gh one, from a word bash
# changes: $'--inp\x75t', "$OPT" or $(echo -X POST) (issue 78). The GET
# stands when the command is plain ({owner}, {repo} and {branch} aside), when
# it holds no $, backtick, glob or brace, or when it is plain once each word
# bash may change is cut. Each such word must hold no unquoted $(...),
# backtick or other $ but $'...', and each $(...), ${...} or backtick in it
# sits in double quotes and holds no ( ) { } $ ` \ # < and no unclosed quote,
# so the hook ends it where bash does. And it sits either
#   - in a command whose first word is gh, and doesn't start with an
#     expansion, a - or, outside quotes, a glob or a brace, so it can't
#     become a flag ({--input,f}, ?-input and [-]-input can), or
#   - in a command that only reads files, while every command is gh or one
#     that only reads files, so it can't reach gh (grep "$X", say).
# The endpoint may also hold an unquoted $NAME or ${NAME}, so a read such as
# gh api repos/o/r/issues/$N passes; a variable that holds a space can still
# split it (a known gap, README: Harness rules). An output redirect's target
# never reaches gh, so one plain but for "$NAME" or "${NAME}" is cut too.
# shellcheck disable=SC2016 # awk conditions, not shell
api_get_hidden() {
  local t k s e lead kind w first spans="" free="" rest
  plain_text "$(printf '%s\n' "$CMD" | sed -E 's/[{](owner|repo|branch)[}]/x/g')" && return 1
  if scan_text; then
    if ! printf '%s\n' "$CMD" | grep -q '[$`]' && [ -z "$(scan_lines '$1 == "E" || $1 == "U"')" ]; then return 1; fi
    while IFS=$TAB read -r t k s e lead _ kind w; do
      [ -n "$t" ] || continue
      [ "$kind" = w ] || { spans=x; break; }
      first=$(unesc "$(scan_lines "(\$1 == \"W\" || \$1 == \"F\") && \$2 == \"$k\" { if (\$1 == \"W\") print \$3 \"\t\" \$4; exit }" | sed -n 's/^0.\t//p')")
      # A command that only reads files can't pass gh a word, while every
      # command beside it does the same or is gh itself.
      case "$READ_ONLY_CMDS" in
        *" $first "*) cmds_read_or_gh || { spans=x; break; }
          spans="$spans $s $e"; continue ;;
      esac
      [ "$first" = gh ] && [ "$lead" = 0 ] || { spans=x; break; }
      w=$(unesc "$w"); w=${w%%\?*}
      if [ "${w#/}" = "$API_ENDPOINT" ] && printf '%s\n' "$w" | sed -E 's/[{](owner|repo|branch)[}]/x/g; s/[$]([A-Za-z_][A-Za-z0-9_]*|[{][A-Za-z_][A-Za-z0-9_]*[}])/x/g' | grep -Eq '^[A-Za-z0-9_./:%=,+-]+$'; then
        free="$free $s $e"
      else
        spans="$spans $s $e"
      fi
    done <<E_EOF
$(scan_lines '$1 == "E"')
E_EOF
    # An output redirect's target never reaches gh, so one that is plain but
    # for a variable in double quotes (> "$OUT", 2>"$T/log") is cut as it is.
    # A substitution in it runs a command, so it is left to plain_text.
    while IFS=$TAB read -r t k s e; do
      [ -n "$t" ] || continue
      printf '%s\n' "$TEXT" | LC_ALL=C awk -v a="$s" -v b="$e" '{ x = x $0 "\n" } END { exit !(substr(x, a, b - a + 1) ~ /^([A-Za-z0-9_.\/:%=,+@-]|"([A-Za-z0-9_.\/:%=,+@ -]|[$][A-Za-z_][A-Za-z0-9_]*|[$][{][A-Za-z_][A-Za-z0-9_]*[}])*")+$/) }' &&
        free="$free $s $e"
    done <<T_EOF
$(scan_lines '$1 == "T"')
T_EOF
    if [ "$spans" != x ] && rest=$(api_words_cut "$spans" "$free"); then
      plain_text "$(printf '%s\n' "$rest" | sed -E 's/[{](owner|repo|branch)[}]/x/g')" && return 1
    fi
  fi
  API_HIDDEN=1
  return 0
}

# cmds_read_or_gh: the first word of every command is gh or a plain word from
# READ_ONLY_CMDS.
# shellcheck disable=SC2016 # awk conditions, not shell
cmds_read_or_gh() {
  local c fl w
  while IFS=$TAB read -r c fl w; do
    [ -n "$c" ] || continue
    case "$fl" in 1?) return 1 ;; esac
    w=$(unesc "$w")
    case "$READ_ONLY_CMDS gh " in *" $w "*) ;; *) return 1 ;; esac
  done <<FIRST_EOF
$(scan_lines '($1 == "W" || $1 == "F") && !($2 in seen) { seen[$2] = 1; print $2 "\t" (($1 == "W") ? $3 "\t" $4 : "10\t:") }')
FIRST_EOF
}

# api_words_cut <spans> <free spans>: TEXT with each span cut to an x, for
# api_get_hidden. A span fails when it holds an unquoted $(...), backtick or
# $ other than $'...', a $(...), ${...} or backtick the hook may end
# elsewhere than bash does (inner, INNER_AWK), or a $'...' ending in an odd
# number of backslashes. A free span is the endpoint word that check
# found plain but for $NAME and ${NAME}, or an output redirect's target
# plain but for a variable in double quotes, and is cut as it is.
api_words_cut() {
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v spans="$1" -v free="$2" '
'"$INNER_AWK"'
    function word(v,   n, i, c, q, nx, j) {
      n = length(v); i = 1; q = 0
      while (i <= n) {
        c = substr(v, i, 1)
        if (q == 1) { if (c == "\047") q = 0; i++; continue }
        if (c == "\\") { i += 2; continue }
        if (c == "\"") { q = 2 - q; i++; continue }
        if (q == 0 && c == "\047") { q = 1; i++; continue }
        if (c == "`") {
          j = index(substr(v, i + 1), "`")
          if (q != 2 || !j || !inner(substr(v, i + 1, j - 1))) return 0
          i += j + 1; continue
        }
        if (c == "$") {
          nx = substr(v, i + 1, 1)
          if (q == 0 && nx == "\047") {
            j = index(substr(v, i + 2), "\047")
            if (!j) return 0
            if (match(substr(v, i + 2, j - 1), /\\+$/) && RLENGTH % 2) return 0
            i += j + 2; continue
          }
          if (q != 2) return 0
          if (nx == "(" || nx == "{") {
            j = index(substr(v, i + 2), (nx == "(") ? ")" : "}")
            if (!j || !inner(substr(v, i + 2, j - 1))) return 0
            i += j + 2; continue
          }
        }
        i++
      }
      return q == 0
    }
    { s = s $0 "\n" }
    END {
      n = split(spans, p, / +/); m = split(free, f, / +/)
      for (k = 2; k < n; k += 2) { st[p[k]] = p[k + 1]; chk[p[k]] = 1 }
      for (k = 2; k < m; k += 2) st[f[k]] = f[k + 1]
      o = ""; at = 1
      for (i = 1; i <= length(s); i++) {
        if (!(i in st)) continue
        if (i < at) exit 1
        if ((i in chk) && !word(substr(s, i, st[i] - i + 1))) exit 1
        o = o substr(s, at, i - at) "x"; at = st[i] + 1
      }
      printf "%s", o substr(s, at)
    }'
}

# contents_call_expands <endpoint> <segment>: 0 when a gh api call for that
# endpoint has a word bash expands: a $ or backtick outside single quotes,
# read from the call's own words before quotes are dropped (E lines), so a
# '$' in a single-quoted message doesn't count. When the scan can't find the
# call (a quote never closed, or gh under eval or bash -c), any $ or backtick
# in the segment or the command counts.
# shellcheck disable=SC2016 # awk conditions, not shell
contents_call_expands() {
  local cmds c w
  if scan_text; then
    cmds=" $(ep_cmds "$1" | tr '\n' ' ') "
    if [ "$cmds" != "  " ]; then
      while IFS=$TAB read -r c w; do
        [ -n "$c" ] || continue
        case "$cmds" in *" $c "*) ;; *) continue ;; esac
        case "$(unesc "$w")" in *'$'*|*'`'*) return 0 ;; esac
      done <<CE_EOF
$(scan_lines '$1 == "E" { print $2 "\t" $8 }')
CE_EOF
      return 1
    fi
  fi
  printf '%s\n%s\n' "$2" "$TEXT" | grep -q '[$`]'
}

# runs_gh <words>: 0 when the first word, past NAME=value assignments and
# the shell's own words that run the next one as it is (! { if then else elif
# do while until), is gh. Any other (eval, bash -c, sh -c, xargs, env -S...)
# may read gh's words again or add to them.
runs_gh() {
  local w
  while IFS= read -r w; do
    case "$w" in
      ''|'!'|'{'|if|then|else|elif|do|while|until) continue ;;
      gh|*/gh) return 0 ;;
    esac
    printf '%s\n' "$w" | grep -Eq '^[A-Za-z_][A-Za-z0-9_]*\+?=' && continue
    return 1
  done <<RG_EOF
$1
RG_EOF
  return 1
}

# CONTENTS_IN_WORD: 1 when gh api sits inside a word, a here-string or a
# heredoc body, 0 when not, -1 until the first contents write asks.
CONTENTS_IN_WORD=-1
# HIDDEN_WHY: which test contents_call_hidden failed, own or word.
HIDDEN_WHY=""
# contents_call_hidden <segment>: 0 when a gh api call in this command may
# not run with the words the hook reads (PR 176 review), with HIDDEN_WHY
# set to:
#   own:  this call's segment doesn't start with gh (eval, bash -c, sh -c,
#         xargs, command, env...), or
#   word: gh, or a path to it, with api after it sits inside one word SCAN_AWK
#         reads (a quoted word as in bash -c 'cd x; gh api ...', a $( ) or
#         backticks, a redirect's target), a here-string or a heredoc body,
#         read with quotes out and cut at ; & | ( ) and backticks. A call
#         there isn't one the scan reads as a command, so every contents
#         write in the command is refused. The words of a command that runs
#         gh straight from its first word (as runs_gh reads it) don't count,
#         since gh runs none of them (-f message='Add gh api docs'), but any
#         expansion in them does (its E line). This looks for any
#         such text, not a count of calls: counting the calls two passes read
#         (the scan, and segments with quotes out) let a call the passes read
#         differently stand in for a hidden one, as -H 'Accept: x' did
#         (issue 188) and X=/gh gh api user did (PR 195 review).
# When the scan fails, only the first test runs; contents_call_expands then
# counts any $ or backtick.
# shellcheck disable=SC2016 # awk programs, not shell
contents_call_hidden() {
  if ! runs_gh "$(words "$1")"; then HIDDEN_WHY=own; return 0; fi
  scan_text || return 1
  if [ "$CONTENTS_IN_WORD" = -1 ]; then
    CONTENTS_IN_WORD=0
    segments "$(printf '%b\n' "$(scan_lines '
        $1 == "W" && !($2 in gh) {
          v = substr($4, 2)
          if (!(v == "" || v ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/)) gh[$2] = (v == "gh" || v ~ /\/gh$/)
        }
        { n++; r[n] = $0 }
        END {
          for (j = 1; j <= n; j++) {
            m = split(r[j], f, "\t")
            if (f[1] ~ /^[WFNM]$/ && gh[f[2]]) continue
            for (i = 2; i <= m; i++) if (substr(f[i], 1, 1) == ":") print substr(f[i], 2) "\\n"
          }
        }')")" \
      | tr '<>' '  ' | awk '{ g = 0; for (i = 1; i <= NF; i++) { if ($i == "gh" || $i ~ /\/gh$/) g = 1; else if (g && $i == "api") f = 1 } }
          END { exit !f }' && CONTENTS_IN_WORD=1
  fi
  [ "$CONTENTS_IN_WORD" = 1 ] && HIDDEN_WHY=word
}

# gh_args_cut [data]: TEXT with the fields, quoted words and heredoc or
# here-string bodies of each command that runs gh straight (gh, or a path to
# it, after NAME=value words and the shell's own words, as runs_gh reads it)
# cut to a space: gh only sends them, so they define nothing (PR 195 review:
# -f message='fix gh() parsing'), unless they hold an expansion the shell
# runs. TEXT whole when the scan fails. With data, the heredoc bodies and
# here-strings of cat are cut too, on the same terms: they are its input,
# not commands (cat <<'EOF' with a line that reads as one, issue 216). Only
# of a plain cat, since any other command may run its input (bash, awk
# '{system($0)}', tee x.sh, $S, PR 221 review), only when it doesn't pipe,
# so cat <<'EOF' | bash keeps its body, and writes no file in a command that
# runs a file by a path, so cat <<'EOF' > x.sh; ./x.sh keeps it too while
# cat <<EOF > notes.txt doesn't, and only when no word in the command names
# a shell (sh, bash, zsh, dash, ksh, ., source, eval or xargs), which may
# run one (bash <(cat <<'EOF' ...), bash x.sh). With code, as with data, and a gh command's fields and
# bodies are cut even when they expand, so what is left is only commands.
# With run (only_data), cat, tee, echo, printf, grep and jq are read as gh is,
# but the words of cat and tee, which name files, and any before the command
# word (EDITOR='...' gh) are kept.
# No cat body is cut, here or in a $( ), when the text left after the cuts
# shows that cat may not be the cat binary (cat_may_run, PR 223 review,
# round 2): the cuts are made again with keep (a second argument of 1).
# shellcheck disable=SC2016 # awk programs, not shell
gh_args_cut() {
  local spans out data=0 code=0 run=0 keep="${2:-0}"
  if [ "${1:-}" = data ]; then
    data=1
    [ "$ARGS_CUT_DATA_SET" = 1 ] && { printf '%s\n' "$ARGS_CUT_DATA"; return; }
  elif [ "${1:-}" = code ]; then
    data=1 code=1
  elif [ "${1:-}" = run ]; then
    run=1
  else
    [ "$ARGS_CUT_SET" = 1 ] && { printf '%s\n' "$ARGS_CUT"; return; }
  fi
  scan_text || { printf '%s\n' "$TEXT"; return; }
  spans=$(scan_lines "BEGIN { data = $data; code = $code; keep = $keep; run = $run }"'
      $1 == "W" && !($2 in gh) {
        v = substr($4, 2)
        if (!(v == "" || v ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/)) { gh[$2] = (v == "gh" || v ~ /\/gh$/ || (run && v ~ /^(cat|tee|echo|printf|grep|jq)$/)); from[$2] = !run ? 0 : (v ~ /^(cat|tee)$/ ? 1e9 : NR); cat[$2] = (v == "cat"); if (v ~ /\//) runf = 1 }
      }
      $1 == "W" && substr($4, 2) ~ /^((.*\/)?(ba|z|da|k)?sh|source|[.]|eval|xargs)$/ { sh = 1 }
      $1 == "P" { out[$2] = 1 }
      $1 == "R" || $1 == "A" { wf[$2] = 1 }
      $1 == "X" { x[$2] = 1 }
      { n++; r[n] = $0 }
      END {
        for (j = 1; j <= n; j++) {
          split(r[j], f, "\t")
          if (data && !sh && !keep && cat[f[2]] && !out[f[2]] && !(wf[f[2]] && runf) && f[1] == "B") { print f[3], f[4] - 1, (f[2] in x), "b"; continue }
          if (!gh[f[2]]) continue
          if (f[1] == "F") print f[4], f[5], !code, "w"
          else if (f[1] == "Q" && j > from[f[2]]) print f[3], f[4], !code, "w"
          else if (f[1] == "B") print f[3], f[4] - 1, (f[2] in x) && !code, "b"
        }
      }' | sort -n -k1,1)
  # A span that holds a $(...), ${...} or backtick the shell runs is kept, so
  # a gh function defined in one (bash 5.3's ${ gh() { ...; }; }) counts
  # (issue 207). In a word or a field, only one outside single quotes and
  # $'...' runs, so a span whose expansions all sit in them is cut
  # (--body 'the hook refuses ${ gh() ...; }', issue 219); in a heredoc's
  # body, quotes don't quote. Heredoc bodies the shell doesn't expand are cut
  # all the same. A quoted heredoc inside a $( ) in a kept field or word
  # (--body "$(cat <<'EOF' ... EOF)") is only text cat prints, so its body is
  # cut too, past the commands of a shell (nested_bodies, issue 217). The walk
  # goes on past the end of each $( ) it finds, so a $( that is only text in a
  # heredoc body there isn't read as code (PR 223 review); a $( ) inside one
  # is kept whole. A $'...' is skipped whole, where \' doesn't end the
  # quote, as the shell does (PR 223 review, round 2).
  spans=$(printf '%s\n' "$TEXT" | LC_ALL=C awk -v spans="$spans" "$MATCH_AWK"'{ s = s $0 "\n" } END {
      n = split(spans, p, /[ \n]+/); L = length(s)
      for (k = 1; k + 3 <= n; k += 4) {
        w = substr(s, p[k], p[k + 1] - p[k] + 1)
        if (!p[k + 2] || w !~ /[$][({]|`/) { print p[k], p[k + 1]; continue }
        # A heredoc body the shell expands: quotes are only text there, and
        # a backslash escapes only $, a backtick, a backslash or a newline,
        # so its $( ) are found with no quote state and their quoted
        # heredocs cut as in a field (PR 224 review).
        if (p[k + 3] == "b") {
          for (j = p[k]; j <= p[k + 1]; j++) {
            ch = substr(s, j, 1)
            if (ch == "\\") { j++; continue }
            if (ch == "`") { e = tick(s, L, j); if (!e) break; j = e; continue }
            if (ch == "$" && (substr(s, j + 1, 1) == "(" || substr(s, j + 1, 1) == "{")) {
              e = closer(s, L, j + 1); if (!e) break
              if (substr(s, j + 1, 1) == "(" && substr(s, j + 2, 1) != "(" && e <= p[k + 1]) print "S", j + 2, e - 1
              j = e; continue
            }
          }
          continue
        }
        sq = 0; dq = 0; ex = 0
        for (j = p[k]; j <= p[k + 1]; j++) {
          ch = substr(s, j, 1)
          if (sq) { if (ch == "\047") sq = 0; else if (sq == 2 && ch == "\\") j++; continue }
          if (ch == "\\") { j++; continue }
          if (ch == "\"") { dq = !dq; continue }
          if (ch == "\047" && !dq) { sq = 1; continue }
          if (ch == "$" && substr(s, j + 1, 1) == "\047" && !dq) { sq = 2; j++; continue }
          if (ch == "`") { ex = 1; e = tick(s, L, j); if (!e) break; j = e; continue }
          if (ch == "$" && (substr(s, j + 1, 1) == "(" || substr(s, j + 1, 1) == "{")) {
            ex = 1; e = closer(s, L, j + 1); if (!e) break
            if (substr(s, j + 1, 2) == "((" ) { j = e; continue }
            if (substr(s, j + 1, 1) == "(" && e <= p[k + 1]) S[++ns] = (j + 2) " " (e - 1)
            j = e; continue
          }
        }
        if (!ex && j > p[k + 1]) { print p[k], p[k + 1]; continue }
        for (m = 1; m <= ns; m++) print "S", S[m]
        ns = 0
      }
    }')
  if printf '%s\n' "$spans" | grep -q '^S '; then
    # shellcheck disable=SC2016 # an awk program, not shell
    if [ "$keep" = 1 ] || scan_lines '$1 == "W" && substr($4, 2) ~ /^((.*\/)?(ba|z|da|k)?sh|source|[.]|eval|xargs)$/ { f = 1; exit } END { exit !f }'; then
      spans=$(printf '%s\n' "$spans" | grep -v '^S ')
    else
      spans=$(nested_bodies "$spans")
    fi
  fi
  out=$(cut_spans "$spans")
  if [ "$keep" = 0 ] && cat_may_run "$out"; then gh_args_cut "${1:-default}" 1; return; fi
  printf '%s\n' "$out"
}

# cat_may_run <text>: the cat a command runs may not be the cat binary, so
# the heredoc it reads may run as code: the text, what gh_args_cut leaves,
# defines a function or an alias named cat (cat() { bash; }, function cat {
# ...; }, alias cat=..., read as defines_gh reads gh, PR 223 review, round
# 2), or sets PATH or BASH_CMDS, or runs hash -p or enable -f, which pick
# another cat. Read with quotes and backslashes out, and from the scan's
# words with $'...' decoded, so a cut body that only names one of these
# doesn't count. Each backslash-newline is cut first, as the shell joins
# the lines (ca\, a newline, then t() { ...; } defines cat, PR 223 review,
# round 3), but only after an odd run of backslashes, since \\ is a
# backslash the shell keeps (echo ca\\, a newline, then cat() { ...; }
# defines cat, round 4). Text that shows one of these is read again without
# what git commit, git tag and gh only send, so a commit message that names
# PATH= doesn't count (issue 247).
cat_may_run() {
  cat_shadowed "$1" || return 1
  local t
  t=$(sent_words_cut "$TEXT")
  local TEXT=$t SCAN="" SCANNED=0
  scan_text || return 0
  cat_shadowed "$(sent_words_cut "$1")"
}
# cat_shadowed <text>: cat_may_run's reading of the text and of TEXT's words.
cat_shadowed() {
  # shellcheck disable=SC2016 # a regex, not shell
  { unquoted_text "$1"; scan_cmd_words; } | grep -Eq '(^|[^A-Za-z0-9_.-])([^[:space:];&|()<>`]*/)?cat[[:space:]]*[(][[:space:]]*[)]|(^|[^A-Za-z0-9_])function[[:space:]]+([^[:space:];&|()<>`]*/)?cat([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_])alias[[:space:]](.*[[:space:]])?([^[:space:]=]*/)?cat=|(^|[^A-Za-z0-9_${])(PATH|BASH_CMDS)(\[[^]]*\])?[+]?=|(^|[^A-Za-z0-9_${])(export|declare|typeset|readonly|local)[[:space:]].*(^|[^A-Za-z0-9_${])PATH([^A-Za-z0-9_]|$)|(^|[[:space:];&|(])(hash[[:space:]].*-[A-Za-z]*p|enable[[:space:]].*-[A-Za-z]*f)'
}

# unquoted_text <text>: the text with each line that ends in a backslash
# joined to the next, as the shell joins them, then quotes and backslashes out.
# shellcheck disable=SC2016 # awk program, not shell
unquoted_text() {
  printf '%s\n' "$1" | LC_ALL=C awk '{ s = s $0 "\n" } END {
      while (match(s, /\\+\n/)) { r = RLENGTH - 1; o = o substr(s, 1, RSTART - 1) substr(s, RSTART, r - r % 2) (r % 2 ? "" : "\n"); s = substr(s, RSTART + RLENGTH) }
      printf "%s", o s }' | tr -d "\"'\\\\"
}

# sent_words_cut <text>: the text with each quoted word and quoted heredoc
# body of a git commit, git tag or gh command, which only sends them, cut to
# a space, unless the shell runs part of a word ($( ), ${ } or backticks)
# that is more than one "$(cat <<'EOF' ...)", which only prints its body.
# Any other command may use its words as code (eval, export, env) or write
# them to a file the shell then reads (echo), so its words stay. The text
# whole when the scan fails, or when it defines a git or gh function or
# alias.
# shellcheck disable=SC2016 # awk program, not shell
sent_words_cut() {
  local TEXT=$1 SCAN="" SCANNED=0
  if unquoted_text "$1" | grep -Eq '(^|[^A-Za-z0-9_.-])(git|gh)[[:space:]]*[(][[:space:]]*[)]|(^|[^A-Za-z0-9_])(function[[:space:]]+(git|gh)([^A-Za-z0-9_.-]|$)|alias[[:space:]](.*[[:space:]])?(git|gh)=)' || ! scan_text; then
    printf '%s\n' "$1"; return
  fi
  cut_spans "$(scan_lines '
      # printed: the word (as esc writes it) is a $(cat <<\047EOF\047 ...) alone.
      function printed(v,   d, k) {
        if (!match(v, /^[$][(]cat[ ]*<<[ ]*(\047[A-Za-z0-9_.-]+\047|"[A-Za-z0-9_.-]+")\\n/)) return 0
        d = substr(v, 1, RLENGTH - 2); sub(/^.*<<[ ]*/, "", d); gsub(/["\047]/, "", d); d = "\\n" d "\\n"
        v = substr(v, RLENGTH - 1); k = index(v, d)
        return k && substr(v, k + length(d)) == ")"
      }
      # st: 0 before the command word, 1 after git, 2 at the value of its -C
      # or -c, 3 in words it only sends, 4 in any other command.
      $1 == "W" {
        v = substr($4, 2); t = st[$2]; run = (substr($3, 1, 1) == "1" && v ~ /[$][({]|`/ && !printed(v))
        if (t == 0 && !(v == "" || v ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/)) st[$2] = (v == "git") ? 1 : (v == "gh") ? 3 : 4
        else if (t == 1) st[$2] = (v ~ /^-[Cc]$/) ? 2 : (v ~ /^(commit|tag)$/) ? 3 : 4
        else if (t == 2) st[$2] = 1
      }
      $1 == "Q" && t == 3 && !run { print $3, $4 }
      $1 == "X" { x[$2] = 1 }
      $1 == "B" { b[++nb] = $0 }
      END { for (k = 1; k <= nb; k++) { split(b[k], f, "\t"); if (st[f[2]] == 3 && !x[f[2]]) print f[3], f[4] - 1 } }' | sort -n -k1,1)"
}

# nested_bodies <spans>: the spans, sorted, with each "S <start> <end>"
# line, the inside of a $( ), read by SCAN_AWK as commands of its own,
# replaced by the bodies of its heredocs and here-strings the shell doesn't
# expand, on gh_args_cut's data terms: of a plain cat that neither pipes
# nor writes a file, inside a $( ) with no word that names a shell (issue
# 217). Only cat's, in either mode, since any other command may run its
# input (env -S'bash' <<'EOF', PR 223 review). Nothing is cut in a $( )
# whose text holds a process substitution, <( ) or >( ), anywhere, its
# heredoc bodies included, since cat's output there can go to a command that
# runs it (awk '{system($0)}' <(cat <<'EOF' ...), cat <<'EOF' > >(awk ...),
# PR 223 review, round 3).
# shellcheck disable=SC2016 # awk programs, not shell
nested_bodies() {
  local a b raw sub
  {
    printf '%s\n' "$1" | grep -v '^S '
    while read -r _ a b; do
      raw=$(printf '%s\n' "$TEXT" | LC_ALL=C awk -v a="$a" -v b="$b" '{ s = s $0 "\n" } END { printf "%s", substr(s, a, b - a + 1) }')
      case "$raw" in *'<('*|*'>('*) continue ;; esac
      sub=$(printf '%s\n' "$raw" | LC_ALL=C awk "$SCAN_AWK")
      printf '%s\n' "$sub" | grep -qx ERR && continue
      printf '%s\n' "$sub" | LC_ALL=C awk -F "$TAB" -v a="$a" '
        $1 == "W" && !($2 in fw) {
          v = substr($4, 2)
          if (!(v == "" || v ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/)) fw[$2] = v
        }
        $1 == "W" && substr($4, 2) ~ /^((.*\/)?(ba|z|da|k)?sh|source|[.]|eval|xargs)$/ { sh = 1 }
        $1 == "P" || $1 == "R" || $1 == "A" { out[$2] = 1 }
        $1 == "X" { x[$2] = 1 }
        $1 == "B" { bs[++nb] = $2 "\t" $3 "\t" $4 }
        END {
          if (sh) exit
          for (m = 1; m <= nb; m++) {
            split(bs[m], f, "\t")
            if (fw[f[1]] == "cat" && !out[f[1]] && !x[f[1]]) print f[2] + a - 1, f[3] + a - 2
          }
        }'
    done <<NB_EOF
$(printf '%s\n' "$1" | grep '^S ')
NB_EOF
  } | sort -n -k1,1
}

# ARGS_CUT, ARGS_CUT_DATA: gh_args_cut's text and its data text, once
# cache_args_cut has read them in this shell, since the checks after a
# contents write read them several times each (ARGS_CUT_SET,
# ARGS_CUT_DATA_SET).
ARGS_CUT="" ARGS_CUT_SET=0 ARGS_CUT_DATA="" ARGS_CUT_DATA_SET=0
cache_args_cut() {
  if [ "${1:-}" = data ]; then
    [ "$ARGS_CUT_DATA_SET" = 1 ] || { ARGS_CUT_DATA=$(gh_args_cut data); ARGS_CUT_DATA_SET=1; }
  else
    [ "$ARGS_CUT_SET" = 1 ] || { ARGS_CUT=$(gh_args_cut); ARGS_CUT_SET=1; }
  fi
}

# defines_gh: the command defines a shell function or an alias named gh (or
# a path to it), which can change the words gh gets, such as adding --input,
# with no $ in the call itself (issue 188). Read with quotes and backslashes
# out, so eval 'gh() { ...; }' and alias 'gh=...' count too, but not in what
# a gh command only sends (gh_args_cut), such as its message. Read again from
# the scan's words with $'...' decoded, so eval $'\x67h() {...}' counts
# (issue 207).
defines_gh() {
  local s t
  t=$(gh_args_cut)
  # shellcheck disable=SC2016 # a regex, not shell
  { printf '%s\n' "$t" | tr -d "\"'\\\\"; scan_cmd_words; } | grep -Eq '(^|[^A-Za-z0-9_.-])([^[:space:];&|()<>`]*/)?gh[[:space:]]*[(][[:space:]]*[)]|(^|[^A-Za-z0-9_])function[[:space:]]+([^[:space:];&|()<>`]*/)?gh([^A-Za-z0-9_.-]|$)' && return 0
  while IFS= read -r s; do
    has_word alias "$(words "$s")" && has_word '([^ ]*/)?gh=.*' "$(words "$s")" && return 0
  done <<DG_EOF
$(segments "$t"; scan_cmd_words)
DG_EOF
  return 1
}

# scan_cmd_words: each command SCAN_AWK reads, one a line, as the shell sees
# its words ($'...' decoded, quotes out): all of them, except that a command
# that runs gh straight (as runs_gh reads it) gives only the words before gh,
# since gh only sends the rest. When the scan fails, nothing.
# shellcheck disable=SC2016 # awk program, not shell
scan_cmd_words() {
  scan_text || return 0
  scan_lines "$SCAN_UNESC"'
    $1 == "W" {
      v = unesc(substr($4, 2))
      if (!($2 in seen)) { seen[$2] = 1; o[++n] = $2 }
      if ($2 in gh) { if (!gh[$2]) w[$2] = w[$2] " " v; next }
      if (!(v == "" || v ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/)) gh[$2] = (v == "gh" || v ~ /\/gh$/)
      if (!gh[$2]) w[$2] = w[$2] " " v
    }
    END { for (k = 1; k <= n; k++) print substr(w[o[k]], 2) }'
}

# CMDWORD_AWK: cmdword(list), in an awk program over one command's words as
# fields, the place of its command word: past NAME=value words, the shell's
# own words that run the next one, and the words list matches. After time,
# command, builtin, eval and trap, the words that start with - are their
# options (time -p, command -p, builtin --) up to --, so command -p eval
# "$X" runs eval (PR 213 review).
# shellcheck disable=SC2016 # awk program, not shell
CMDWORD_AWK='
function cmdword(list,   i, o) {
  i = 1; o = 0
  while (i <= NF) {
    if (o && $i ~ /^-/) { if ($i == "--") o = 0; i++; continue }
    o = 0
    if ($i ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/ || $i ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || $i ~ list) {
      o = ($i ~ /^(time|command|builtin|eval|trap)$/); i++; continue
    }
    break
  }
  return i
}'
# SCAN_CMDWORD_AWK: the same for SCAN_AWK's W records, one command (field 2)
# at a time: cmdword(v, list) is 1 when v, the command's next word, is past
# them all, its command word, and 0 when it is one of them; CW[cmd] is set
# once the command word is read, so later words aren't read again.
# shellcheck disable=SC2016 # awk program, not shell
SCAN_CMDWORD_AWK='
function cmdword(v, list) {
  if (CW_O[$2] && v ~ /^-/) { if (v == "--") CW_O[$2] = 0; return 0 }
  CW_O[$2] = 0
  if (v == "" || v ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/ || v ~ /^(!|[{]|if|then|else|elif|do|while|until)$/ || v ~ list) {
    CW_O[$2] = (v ~ /^(time|command|builtin|eval|trap)$/); return 0
  }
  CW[$2] = 1; return 1
}'
# WORD_AWK: awk functions over a command word, quotes out, as the scan or
# segments give it:
#   built(v): the shell builds the word: it holds a $ or a backtick, a brace
#     expansion or, outside quotes, a pattern (* ? or [...]); a lone [ or
#     [[ is a test, not a pattern.
#   lastlit(v): its text after the last expansion, pattern or brace, which
#     every word the shell makes of it ends with, unless an expansion in it
#     splits at spaces: $H/x.sh ends with /x.sh (a name after $ is the
#     variable's, and so is a @ after $), ${S:-source} and $@ with nothing.
#   maygh(v): the word may be gh or a path to it, read from its literal end:
#     empty, h, gh, or ending in /gh (issue 216).
#   pathword(v): the word names a file by a path that can't be gh: it holds
#     a / outside its $( ), ${ }, backticks and braces, and its literal end
#     rules gh out (./scripts/*.sh, "$D/x.sh"), so it runs a file, never a
#     builtin such as eval, source or hash.
#   splitsat(v): the word holds an expansion that splits even in double
#     quotes: $@, ${@...}, ${a[@]...}, ${!a@}.
#   varname(v): NAME when the word is $NAME or ${NAME}, else empty.
#   uname(v): the name of the variable the word starts with: NAME for
#     $NAME, ${NAME...} or ${NAME[@]}, @ for $@ and * for $*, else empty.
#   untab(v): v with each tab a space, for a tab-separated line.
#   assign(v): reads a NAME=value word into av[NAME, n] (an[NAME] of them);
#     unk[NAME] when one adds to it (+=) or its value holds a $ or backtick.
#   known(nm): every value the text gives NAME is one of av's, read as
#     plain text: it has one, none is unk, and no word names NAME bare
#     (bare[]: read G, printf -v G, for G in ...), which may set it too.
#   wrapper(v): a command that runs its arguments as a command (env,
#     nohup, timeout, xargs, exec, sudo, nice, stdbuf...).
#   runsargs(v): the command word v may run its arguments as a command, so
#     a built gh among them counts: a wrapper, a word the shell builds, a
#     word that holds an = (a[0]=x $G ...: only an assignment), function
#     (function f { $G ...) and coproc, and the common commands that take a
#     command line: find (-exec), parallel, ssh, su and script (-c), flock
#     and git (bisect run, submodule foreach). Any other command (echo $X pr
#     merge 3, make $T run delete) is taken not to, and is read only when
#     the command shows gh for the word (built_names_gh, issue 238).
#   wrapon(id, v): the wrapper v is command id's command word (or the
#     command an earlier wrapper runs), so its next words are its own until
#     wrapword reads the command it runs.
#   wrapword(id, v): v, command id's next word after a wrapper, is the
#     command the wrapper runs (1), or the wrapper's own option, option
#     value (timeout -s KILL, sudo -u root, exec -a x, xargs -I %), leading
#     operand (timeout's duration, chrt's priority, taskset's mask) or
#     NAME=value word (env, sudo) (0). Wrapper mode ends at that command,
#     or starts again when it is a wrapper itself (sudo env $G, nohup
#     command $G), so the command's own arguments are never read as its
#     command word (timeout 60 ./run.sh "$A" "$B", PR 221 review). An
#     option it doesn't know to take a value counts as taking none, so the
#     next word reads as the command and a built gh after it is still read
#     for the group its next words name (K lines).
#   segkey(w, nx): a command word w and its next word nx as segments read
#     them after ticks_as_subst, cut at ( ) and backticks: $(echo gh) and
#     `echo gh` give "$ " (segcut).
#   shellw(v): a shell (sh, bash, zsh, dash, ksh), whose -c runs its string.
#   ghgroup(t): the first word gh_sub reads in t (gh's words after gh, -R,
#     --repo and --hostname with their values and other flags skipped) is a
#     gh command group the checks guard.
# shellcheck disable=SC2016 # awk program, not shell
WORD_AWK='
function built(v) { return v ~ /[$`]/ || v ~ /[*?]|[[].*[]]/ || v ~ /[{][^{}]*(,|[.][.])[^{}]*[}]/ }
function lastlit(v,   k, t) {
  k = length(v)
  while (k >= 1 && substr(v, k, 1) ~ /[A-Za-z0-9_.\/+:%@=,~-]/) k--
  t = substr(v, k + 1)
  if (k >= 1 && substr(v, k, 1) == "$") sub(/^([A-Za-z0-9_]+|@)/, "", t)
  return t
}
function maygh(v,   t) { t = lastlit(v); return t == "" || t == "h" || t == "gh" || t ~ /\/gh$/ }
function splitsat(v) { return v ~ /[$]@|[$][{]!?(@|[A-Za-z_][A-Za-z0-9_]*([[]@[]]|@))/ }
function uname(v) { if (!match(v, /^[$][{]?[!#]?(@|[*]|[A-Za-z_][A-Za-z0-9_]*)/)) return ""; v = substr(v, 1, RLENGTH); gsub(/[^A-Za-z0-9_@*]/, "", v); return v }
function untab(v) { gsub(/\t/, " ", v); return v }
function varname(v) { if (v !~ /^[$]([A-Za-z_][A-Za-z0-9_]*|[{][A-Za-z_][A-Za-z0-9_]*[}])$/) return ""; gsub(/[${}]/, "", v); return v }
function assign(v,   k, nm) {
  k = index(v, "="); nm = substr(v, 1, k - 1)
  if (nm ~ /[+]$/) { sub(/[+]$/, "", nm); unk[nm] = 1 }
  av[nm, ++an[nm]] = substr(v, k + 1)
  if (substr(v, k + 1) ~ /[$`]/) unk[nm] = 1
}
function known(nm) { return nm != "" && an[nm] > 0 && !unk[nm] && !bare[nm] }
function wrapper(v) { return v ~ /^(.*\/)?(env|nohup|timeout|xargs|exec|sudo|doas|nice|stdbuf|setsid|ionice|chrt|taskset|watch|unbuffer)$/ }
function runsargs(v) { return wrapper(v) || built(v) || v ~ /=/ || v ~ /^(.*\/)?(function|coproc|find|parallel|ssh|su|script|flock|git)$/ }
function wrapon(id, v) {
  sub(/^.*\//, "", v); WM[id] = 1; WN[id] = v; WS[id] = 0; WE[id] = 0; WP[id] = (v ~ /^(timeout|chrt|taskset)$/)
}
function wrapvals(n) {
  if (n == "env") return "^(-[iv0]*[uCS]|--(unset|chdir|split-string))$"
  if (n == "timeout") return "^(-v*[sk]|--(signal|kill-after))$"
  if (n == "xargs") return "^(-[0rtpx]*[IadEJLnPRSs]|--(arg-file|delimiter|max-args|max-procs|max-chars|process-slot-var))$"
  if (n == "exec") return "^-[cl]*a$"
  if (n == "sudo") return "^(-[AbEeHiKklnPSsVv]*[CDghpRrTtUu]|--(chdir|close-from|group|host|prompt|chroot|role|type|command-timeout|other-user|user))$"
  if (n == "doas") return "^-[ns]*[uC]$"
  if (n == "nice") return "^(-n|--adjustment)$"
  if (n == "stdbuf") return "^(-[ioe]|--(input|output|error))$"
  if (n == "ionice") return "^(-t*[cnpPu]|--(class|classdata|pid|pgid|uid))$"
  if (n == "watch") return "^(-[bcdeghpqtwx]*n|--interval)$"
  if (n == "chrt") return "^-[TPD]$"
  return "^$"
}
function wrapword(id, v,   n) {
  if (WS[id]) { WS[id] = 0; return 0 }
  n = WN[id]
  if (!WE[id] && v ~ /^-./) {
    if (v == "--") WE[id] = 1
    else if (v ~ wrapvals(n)) WS[id] = 1
    return 0
  }
  if (n ~ /^(env|sudo|doas)$/ && v ~ /^[A-Za-z_][A-Za-z0-9_]*=/) return 0
  if (WP[id]) { WP[id] = 0; return 0 }
  WM[id] = 0
  if (wrapper(v) || v ~ /^(command|builtin|time)$/) wrapon(id, v)
  return 1
}
function segcut(x) {
  if (!match(x, /[()`]/)) return x
  return substr(x, 1, RSTART - 1) (substr(x, RSTART, 1) == "`" ? "$" : "")
}
function segkey(w, nx,   c) {
  c = segcut(w); if (c != w) return c " "
  sub(/[[:space:]].*/, "", nx); return w " " segcut(nx)
}
function shellw(v) { return v ~ /^(.*\/)?(ba|z|da|k)?sh$/ }
function ghgroup(t,   n, w, k, s) {
  n = split(t, w, " "); s = 0
  for (k = 1; k <= n; k++) {
    if (s) { s = 0; continue }
    if (w[k] ~ /^(-R|--repo|--hostname)$/) { s = 1; continue }
    if (w[k] ~ /^-/) continue
    return w[k] ~ /^(alias|extensions?|ext|pr|repo|secret|variable|ruleset|workflow|run|cache|api)$/
  }
  return 0
}
function pathword(v,   k, c, d, q) {
  if (maygh(v)) return 0
  d = 0; q = 0
  for (k = 1; k <= length(v); k++) {
    c = substr(v, k, 1)
    if (c == "`") q = !q
    else if (c == "(" || c == "{") d++
    else if ((c == ")" || c == "}") && d) d--
    else if (c == "/" && !d && !q) return 1
  }
  return 0
}'

# cmd_heads: each command, from the gh_args_cut text read as segments (quotes
# out) and from scan_cmd_words, from its command word on: past NAME=value
# words, the shell's own words that run the next one, and builtin, command,
# eval, exec and trap (its string runs as a command later, in this shell),
# with the options of time, command, builtin, eval and trap (command -p .
# ./x.sh, PR 212 and 213 reviews).
cmd_heads() {
  { segments "$(gh_args_cut)"; scan_cmd_words; } | awk "$CMDWORD_AWK"'{
      i = cmdword("^(time|builtin|command|eval|exec|trap|--)$")
      o = ""; for (; i <= NF; i++) o = o (o == "" ? "" : " ") $i
      if (o != "") print o
    }'
}

# picks_gh <segment>: the command may run a gh other than the one PATH finds,
# which can add words, such as --input, to a call that reads as plain, with
# no $ in the call (issue 202): the call runs gh by a path (/tmp/x/gh,
# ./gh), or the command runs hash -p or enable -f, or names PATH or
# BASH_CMDS other than to read them ($PATH, ${PATH}): PATH=/tmp/x gh ...,
# export PATH=..., read PATH, BASH_CMDS[gh]=... Read with quotes out, so
# eval 'hash -p ...' counts, but not in what a gh command only sends
# (gh_args_cut), and from the scan's words with $'...' decoded. hash or
# enable with a word the shell builds ($ or a backtick) counts too, since
# it may hold the -p or -f (set -- -p ...; hash "$@", PR 211 review).
picks_gh() {
  local w seen=0
  for w in $(words "$1"); do gh_word "$w" && { seen=1; break; }; done
  [ "$seen" = 1 ] && [ "$w" != gh ] && return 0
  # shellcheck disable=SC2016 # a regex, not shell
  { gh_args_cut | tr -d "\"'\\\\"; scan_cmd_words; } | grep -Eq '(^|[^A-Za-z0-9_${])(PATH|BASH_CMDS)([^A-Za-z0-9_]|$)' && return 0
  # shellcheck disable=SC2016 # a regex, not shell
  cmd_heads | grep -Eq '^(hash( [^ ]*)* -[A-Za-z]*p|enable( [^ ]*)* -[A-Za-z]*f|(hash|enable)( [^ ]*)* [^ ]*[$`])'
}

# ARITH_AWK: arith_built(t), in an awk program: the arithmetic text t (the
# inside of a $(( )) or (( )), or a word of let) has a $ or a backtick
# before an = that assigns (=, +=, <<= and the like, not ==, !=, <= or >=),
# so it may set a variable whose name the shell builds.
# shellcheck disable=SC2016 # awk program, not shell
ARITH_AWK='
function arith_built(t,   k, c, p, q, x) {
  x = 0
  for (k = 1; k <= length(t); k++) {
    c = substr(t, k, 1)
    if (c == "$" || c == "`") { x = 1; continue }
    if (c != "=" || !x) continue
    p = k > 1 ? substr(t, k - 1, 1) : ""; q = k > 2 ? substr(t, k - 2, 2) : ""
    if (substr(t, k + 1, 1) == "=" || p == "=" || p == "!") { k++; continue }
    if ((p == "<" || p == ">") && q != "<<" && q != ">>") continue
    return 1
  }
  return 0
}'
# assigns_built_name: the command sets a variable whose name the shell
# builds (a $, a backtick, a pattern or a brace in it), so no text check
# reads which: printf -v "PA${e}TH" ..., declare, typeset, local, export or
# readonly "PA${e}TH=..." (and, after -n, a nameref to a built name),
# read, mapfile or readarray "PA${e}TH" (and read -a), or env
# "PA${e}TH=..." before a command, also after nohup, nice or another word
# (env is read wherever it is a word), unset or getopts with such a name
# (unset "PA${e}TH" makes bash look in the current folder; getopts a
# "PA${e}TH" sets it), or a ${!n:=...} or ${!n=...}, which sets the variable
# n names (PR 222 review). Also let, or an arithmetic $(( )) or (( )),
# with a $ or backtick before an = that assigns (let "PA${e}TH=5", : $((
# PA${e}TH = 5 )), x=$(( ... ))), and env -S or --split-string, whose
# string env splits into more words, NAME=value ones among them, and
# expands ${NAME} in (env -S "PA${e}TH=/tmp/x" gh, PR 222 review, round 2).
# It may be PATH or BASH_CMDS, which pick the gh that runs, or
# GH_CONFIG_DIR, which picks gh's aliases (issue 218). A number is a name
# too: PATH=5 runs ./5/gh. From the scan's words; when the scan fails, from
# the segments: any $ or backtick after one of those command words counts.
# shellcheck disable=SC2016 # awk programs, not shell
assigns_built_name() {
  # shellcheck disable=SC2016 # a regex, not shell
  gh_args_cut | tr -d "\"'\\\\" | grep -Eq '[$][{]![A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?:?=' && return 0
  gh_args_cut | tr -d "\"'\\\\" | LC_ALL=C awk "$ARITH_AWK"'{ s = s $0 "\n" } END {
      while ((k = index(s, "(("))) {
        s = substr(s, k + 2); d = 2
        for (j = 1; j <= length(s) && d > 0; j++) { c = substr(s, j, 1); if (c == "(") d++; else if (c == ")") d-- }
        if (arith_built(substr(s, 1, j - 1))) exit 0
      }
      exit 1
    }' && return 0
  if ! scan_text; then
    segments "$(gh_args_cut)" | awk "$CMDWORD_AWK"'{
        i = cmdword("^(time|builtin|command|exec|eval|--)$")
        if (i <= NF && $i ~ /^(printf|declare|typeset|local|export|readonly|read|mapfile|readarray|env|unset|getopts|let)$/) for (i++; i <= NF; i++) if ($i ~ /[$`]/) f = 1
        for (i = 1; i <= NF; i++) if ($i ~ /^(.*\/)?env$/) for (j = i + 1; j <= NF; j++) if ($j ~ /^[^=]*[$`][^=]*=/ || $j ~ /^(-[A-Za-z]*S|--split-string=).*[$`]/) f = 1
      } END { exit !f }'
    return
  fi
  [ -n "$(scan_lines "$SCAN_CMDWORD_AWK$WORD_AWK$ARITH_AWK"'
      function hit() { print; exit }
      function splits(v,   p, m, q, e) {
        m = split(v, p, /[ \t]+/)
        for (q = 1; q <= m; q++) {
          if (p[q] == "") continue
          e = index(p[q], "=")
          if (e ? built(substr(p[q], 1, e - 1)) : built(p[q])) return 1
        }
        return 0
      }
      $1 != "W" { next }
      !($2 in CW) {
        v = substr($4, 2)
        if (cmdword(v, "^(time|builtin|command|exec)$")) { k[$2] = v; nx[$2] = ""; dd[$2] = 0; nr[$2] = 0 }
        next
      }
      { c = k[$2]; v = substr($4, 2) }
      c != "env" && v ~ /^(.*\/)?env$/ { k[$2] = "env"; nx[$2] = ""; dd[$2] = 0; next }
      c == "unset" { if (!dd[$2] && v ~ /^-/) { if (v == "--") dd[$2] = 1; next } if (built(v)) hit(); next }
      c == "getopts" { if (++na[$2] == 2 && built(v)) hit(); next }
      c == "printf" {
        if (nx[$2] == "name") { if (built(v)) hit(); nx[$2] = "" }
        else if (!dd[$2] && v == "-v") nx[$2] = "name"
        else if (!dd[$2] && v ~ /^-v./) { if (built(substr(v, 3))) hit() }
        else if (v == "--") dd[$2] = 1
        else dd[$2] = 1
        next
      }
      c ~ /^(declare|typeset|local|export|readonly)$/ {
        if (!dd[$2] && v ~ /^[-+]/) { if (v == "--") dd[$2] = 1; else if (v ~ /^-[A-Za-z]*n/) nr[$2] = 1; next }
        e = index(v, "="); nm = e ? substr(v, 1, e - 1) : v
        if (built(nm) || (nr[$2] && e && built(substr(v, e + 1)))) hit()
        next
      }
      c ~ /^(read|mapfile|readarray)$/ {
        if (nx[$2] == "skip") { nx[$2] = ""; next }
        if (nx[$2] == "name") { if (built(v)) hit(); nx[$2] = ""; next }
        if (!dd[$2] && v ~ /^-/) {
          if (v == "--") dd[$2] = 1
          else if (c == "read" && v ~ /a$/) nx[$2] = "name"
          else if (c == "read" && v ~ /[dinNptu]$/) nx[$2] = "skip"
          else if (c != "read" && v ~ /[dnOsuCc]$/) nx[$2] = "skip"
          next
        }
        if (built(v)) hit()
        next
      }
      c == "let" { if (arith_built(v)) hit(); next }
      c == "env" {
        if (dd[$2] == 2) next
        if (nx[$2] == "skip") { nx[$2] = ""; next }
        if (nx[$2] == "split") { nx[$2] = ""; if (splits(v)) hit(); next }
        if (v ~ /^-/ && !dd[$2]) {
          if (v == "--") dd[$2] = 1
          else if (v ~ /^-[A-Za-z]*S$/ || v == "--split-string") nx[$2] = "split"
          else if (v ~ /^--split-string=/) { if (splits(substr(v, 16))) hit() }
          else if (v ~ /^-[A-Za-z]*S./) { if (splits(substr(v, index(v, "S") + 1))) hit() }
          else if (v ~ /^-[A-Za-z]*[uC]$/) nx[$2] = "skip"
          next
        }
        e = index(v, "=")
        if (!e) { dd[$2] = 2; next }
        if (built(substr(v, 1, e - 1))) hit()
      }')" ]
}

# sources_code: the command runs . or source (past NAME=value words, the
# shell's own words, builtin, command, eval and trap, as cmd_heads reads it),
# which can define a gh function from a file the hook never reads (issue 205),
# or mapfile or readarray with -C, which runs its callback in this shell for
# the lines it reads, so mapfile -C eval -c 1 a < x.sh runs x.sh as source
# does (PR 224 review). -C counts as its own word or after only -t in a
# cluster, since every other option of theirs takes a value, so -dC sets
# the delimiter to C (PR 224 review, round 3).
sources_code() {
  cmd_heads | grep -Eq '^(\.|source)( |$)|^(mapfile|readarray)( [^ ]*)* -t*C'
}

# evals_built: the command runs eval or trap on text the shell builds: a
# word with a $ or backtick (past time, command and builtin and their
# options, as cmdword reads them). eval "$(printf '\x67h() {...}')" or eval
# "$(cat x.sh)" can define a gh function no text check reads (issue 207).
# $'...' alone is decoded instead (defines_gh). eval is read from the
# gh_args_cut text as segments (quotes out, so eval 'x=$1' counts) and from
# the scan's words (so a backtick, which ends a segment, counts). trap is
# read from the scan's words, with quotes out too, so a trap whose only
# signals are EXIT or 0, written out, passes: it runs when the shell exits,
# after the write (PR 213 review), unless what the shell expands as it sets
# the trap can run a command or add a signal: its string must be one word
# whose $ and backticks all sit in double quotes, with no ${ ...; } (bash
# 5.3) in it. When the scan fails, trap is read from the segments, and any
# signal counts.
# A prompt string the shell expands counts too: ${X@P}, or PS4, which set -x
# writes before each command, set or exported (PS4=$'${ \x65val "$Y"; }';
# set -x), since the ${ ...; } and $( ) in it run as it expands (issue 216).
# PS4 set to plain text, with no $, backtick or backslash (PS4='+ '), runs
# nothing, so it is cut before that check (issue 238).
# shellcheck disable=SC2016 # awk programs, not shell
evals_built() {
  local scanned=0 out a b
  { gh_args_cut | sed -E "s/(^|[^A-Za-z0-9_\${])PS4=('[^'\$\`\\\\]*'|\"[^\"\$\`\\\\]*\"|[A-Za-z0-9_+:.,@%-]*)([[:space:];&)]|\$)/\1\3/g" | tr -d "\"'\\\\"
    scan_cmd_words | sed -E 's/(^|[^A-Za-z0-9_${])PS4=[^$`\\]*$/\1/'; } | grep -Eq '@P[}]|(^|[^A-Za-z0-9_${])PS4([^A-Za-z0-9_]|$)' && return 0
  scan_text && scanned=1
  segments "$(gh_args_cut)" | awk -v scanned="$scanned" "$CMDWORD_AWK"'{
      i = cmdword("^(time|builtin|command)$")
      if (i <= NF && ($i == "eval" || ($i == "trap" && !scanned))) for (i++; i <= NF; i++) if ($i ~ /[$`]/) f = 1
    } END { exit !f }' && return 0
  [ "$scanned" = 1 ] || return 1
  out=$(scan_lines "$SCAN_CMDWORD_AWK"'
      $1 == "W" && !($2 in CW) {
        v = substr($4, 2)
        if (cmdword(v, "^(time|builtin|command)$") && (v == "eval" || v == "trap")) { k[$2] = v; o[++n] = $2 }
        next
      }
      $1 == "W" && k[$2] == "eval" && $3 ~ /^1/ { b[$2] = 1 }
      $1 == "W" && k[$2] == "trap" {
        v = substr($4, 2); aw[$2] = 0; qw[$2] = 0
        if ($3 ~ /^1/ || v ~ /[$`]/) b[$2] = 1
        if (!a[$2] && !dd[$2] && v ~ /^-./) { if (v == "--") dd[$2] = 1; next }
        if (!a[$2]) { a[$2] = 1; af[$2] = $3; aw[$2] = 1; qw[$2] = 1; next }
        ns[$2]++
        if ($3 ~ /^1/) sx[$2] = 1
        if (!($3 ~ /^0/ && (toupper(v) == "EXIT" || v == "0"))) other[$2] = 1
      }
      $1 == "Q" && qw[$2] { qs[$2] = $3; qe[$2] = $4; qw[$2] = 0 }
      $1 == "E" && aw[$2] { as[$2] = $3; ae[$2] = $4; aw[$2] = 0 }
      END {
        for (j = 1; j <= n; j++) {
          c = o[j]
          if (!b[c]) continue
          if (k[c] == "trap" && ns[c] && !other[c] && af[c] !~ /^10/) {
            if (af[c] !~ /^1/) continue
            if (as[c] != "") { print "C\t" as[c] "\t" ae[c]; continue }
          }
          if (k[c] == "trap" && ns[c] && !sx[c] && af[c] ~ /^01/ && qs[c] != "") { print "T\t" qs[c] "\t" qe[c]; continue }
          print "B"
        }
      }')
  printf '%s\n' "$out" | grep -qx B && return 0
  while IFS="$TAB" read -r t a b; do
    [ -n "$a" ] || continue
    # A trap on any signals whose string is one single-quoted word: fixed
    # text, read as a command of its own, as a ${ ...; } body is, so it
    # passes when that runs no eval or trap on built text and no command
    # word the shell builds (trap 'rm -f "$f"' EXIT INT TERM, issue 219).
    if [ "$t" = T ]; then
      trap_text_built "$a" "$b" && return 0
      continue
    fi
    # The trap string as written: refused when an expansion in it sits
    # outside double quotes (it may split into a signal) or it holds a
    # ${ ...; }, which runs in this shell as the trap is set.
    printf '%s\n' "$TEXT" | LC_ALL=C awk -v a="$a" -v b="$b" '{ s = s $0 "\n" } END {
        w = substr(s, a, b - a + 1)
        if (w ~ /[$][{][ \t\n|]/) exit 1
        for (k = 1; k <= length(w); k++) {
          ch = substr(w, k, 1)
          if (sq) { if (ch == "\047") sq = 0; continue }
          if (ch == "\\") { k++; continue }
          if (dq) { if (ch == "\"") dq = 0; continue }
          if (ch == "\"") dq = 1
          else if (ch == "\047") sq = 1
          else if (ch ~ /[$`*?[{]/) exit 1
        }
      }' || return 0
  done <<EB_EOF
$out
EB_EOF
  return 1
}

# trap_text_built <start> <end>: 0 unless the word at those places in TEXT
# is one single-quoted string whose text, read as a command of its own,
# runs no eval or trap on built text and no command word the shell builds,
# and sets no variable whose name the shell builds, in a ${ ...; } either
# (funsub_body_built, in a subshell so the command's TEXT and SCAN stay).
trap_text_built() {
  local w
  w=$(printf '%s\n' "$TEXT" | LC_ALL=C awk -v a="$1" -v b="$2" '{ s = s $0 "\n" } END { printf "%s", substr(s, a, b - a + 1) }')
  case "$w" in \'*\') ;; *) return 0 ;; esac
  w=${w#\'}; w=${w%\'}
  case "$w" in *\'*) return 0 ;; esac
  (funsub_body_built "$(printf '%s' "$w" | sed 's/\\/\\\\/g')")
}

# cmd_word_built: a command's command word (past NAME=value words, the
# shell's own words, builtin, command, exec and time, and their options) is
# one the shell builds: one with a $ or a backtick, a brace expansion or,
# outside quotes, a pattern (* ? or [...]): E=eval; $E "$X", $(echo eval)
# "$X", $S ./x.sh, h=hash; $h -p ..., {eval,} "$X" or ev?l "$X" beside a
# file named eval run eval, source or hash -p under a name no text check
# reads (PR 213 review). A lone [ or [[ isn't a pattern, so [ -f x ] passes.
# A word that names a file by a path other than gh (pathword: "$D/x.sh",
# ./scripts/*.sh) runs that file, never a builtin, so it passes when no
# expansion in it splits at spaces (word_splits): $D/x.sh with D='eval x'
# runs eval (issue 216).
# From the scan's words; when the scan fails, from the segments, which cut
# $( ) and backticks into their own words and can't tell quotes, so every
# built word counts there. command -v and -V only look a command up, so their
# built word doesn't count (command -v $TOOL, issue 238).
# shellcheck disable=SC2016 # awk programs, not shell
cmd_word_built() {
  local out a b
  if ! scan_text; then
    segments "$(gh_args_cut)" | awk "$CMDWORD_AWK$WORD_AWK"'{
        i = cmdword("^(time|builtin|command|exec)$")
        if (i <= NF && built($i)) f = 1
      } END { exit !f }'
    return
  fi
  out=$(scan_lines "$SCAN_CMDWORD_AWK$WORD_AWK"'
      $1 == "E" && pend != "" && $2 == pend { print "P\t" $3 "\t" $4; pend = "" }
      $1 == "W" && !($2 in CW) {
        v = substr($4, 2)
        if (!cmdword(v, "^(time|builtin|command|exec)$")) {
          if (v == "command") cv[$2] = 1; else if (v !~ /^-/) cv[$2] = 0; else if (cv[$2] && v ~ /^-[A-Za-z]*[vV]/) cv[$2] = 2
        } else if (cv[$2] != 2 && $3 ~ /^1/ && built(v)) {
          if (pathword(v)) pend = $2; else { print "B"; exit }
        }
      }')
  [ -n "$out" ] || return 1
  printf '%s\n' "$out" | grep -qx B && return 0
  while IFS="$TAB" read -r _ a b; do
    [ -n "$a" ] || continue
    word_splits "$a" "$b" && return 0
  done <<CWB_EOF
$out
CWB_EOF
  return 1
}

# word_splits <start> <end>: 0 when the word at those places in TEXT holds a
# $ (but $'...') or a backtick outside double quotes, which the shell splits
# at spaces into more words.
word_splits() {
  printf '%s\n' "$TEXT" | LC_ALL=C awk -v a="$1" -v b="$2" '{ s = s $0 "\n" } END {
      w = substr(s, a, b - a + 1)
      for (k = 1; k <= length(w); k++) {
        ch = substr(w, k, 1)
        if (sq) { if (ch == "\047") sq = 0; else if (sq == 2 && ch == "\\") k++; continue }
        if (ch == "\\") { k++; continue }
        if (dq) { if (ch == "\"") dq = 0; continue }
        if (ch == "\"") dq = 1
        else if (ch == "\047") sq = 1
        else if (ch == "$" && substr(w, k + 1, 1) == "\047") { sq = 2; k++ }
        else if (ch == "$" || ch == "`") exit 0
      }
      exit 1
    }'
}

# funsub_bodies: the body of each bash 5.3 ${ ...; } or ${| ...; } in a word
# the shell expands (a word, a gh field, a redirect's target, a here-string,
# or the body of a heredoc the shell expands), one a line, with each
# backslash doubled and each newline and tab written \n and \t. Nothing when
# the scan fails.
# shellcheck disable=SC2016 # awk program, not shell
funsub_bodies() {
  scan_text || return 0
  scan_lines "$MATCH_AWK"'
    function raw(v,   o, k, c) {
      o = ""
      for (k = 1; k <= length(v); k++) {
        c = substr(v, k, 1)
        if (c == "\\") { k++; c = substr(v, k, 1); if (c == "n") c = "\n"; else if (c == "t") c = "\t" }
        o = o c
      }
      return o
    }
    function out(v,   o, k, c) {
      o = ""
      for (k = 1; k <= length(v); k++) {
        c = substr(v, k, 1)
        if (c == "\\") c = "\\\\"; else if (c == "\n") c = "\\n"; else if (c == "\t") c = "\\t"
        o = o c
      }
      print o
    }
    $1 == "X" { x[$2] = 1 }
    ($1 == "W" || $1 == "R" || $1 == "A" || $1 == "S") && $3 ~ /^1/ { t[++n] = substr($4, 2) }
    $1 == "F" && $6 ~ /^1/ { t[++n] = substr($7, 2); t[++n] = substr($8, 2) }
    $1 == "Y" && x[$2] { t[++n] = substr($3, 2) }
    END {
      for (m = 1; m <= n; m++) {
        u = raw(t[m]); L = length(u)
        for (k = 1; k < L; k++) {
          if (substr(u, k, 2) != "${" || substr(u, k + 2, 1) !~ /[ \t\n|]/) continue
          j = closer(u, L, k + 1)
          if (!j) continue
          body = substr(u, k + 2, j - k - 2)
          if (substr(body, 1, 1) == "|") body = substr(body, 2)
          out(body); k = j
        }
      }
    }'
}

# funsub_built: a bash 5.3 ${ ...; } or ${| ...; } runs its commands in this
# shell, as the word that holds it expands, so eval or trap on text the
# shell builds there, or a command word the shell builds, can define a gh
# function as well (X=${ $E "$Y"; }, PR 213 review). Each body is read as a
# command of its own, through evals_built, cmd_word_built, this check and
# assigns_built_name, since a variable set there through a name the shell
# builds may be PATH or GH_CONFIG_DIR (${ printf -v "PA${e}TH" ...; }, and
# a single-quoted trap string, read the same way: PR 224 review).
funsub_body_built() {
  TEXT=$(printf '%b' "$1")
  SCANNED=0
  SCAN=""
  ARGS_CUT_SET=0
  ARGS_CUT_DATA_SET=0
  evals_built || cmd_word_built || funsub_built || assigns_built_name
}
funsub_built() {
  local b
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    # In a subshell, so the body's TEXT and SCAN don't replace the command's.
    (funsub_body_built "$b") && return 0
  done <<FB_EOF
$(funsub_bodies)
FB_EOF
  return 1
}

check_gh_api() {
  local seg=$1 ep file r b
  gh_api_parts "$seg"
  if [ $# -ge 3 ]; then API_METHOD=$2; API_ENDPOINT=$3; fi
  ep=$API_ENDPOINT
  CHECKED_API="$CHECKED_API$API_METHOD $ep$(api_fields "$seg")$NL"
  # A GraphQL call or a thread reply never reads as GET unless an escape or a
  # substitution hides its fields, such as --input, from the text. Another
  # call reads as GET unless bash may pass gh words the hook didn't read
  # (api_get_hidden); then it gets the write checks too.
  case "$ep" in
    graphql|*/graphql|*/replies) ;;
    *) [ "$API_METHOD" = GET ] && ! api_get_hidden && return ;;
  esac
  case "$ep" in
    graphql|*/graphql)
      if printf '%s' "$TEXT" | grep -Eq 'mergePullRequest|enablePullRequestAutoMerge'; then
        al_add_reason "Merge with gh pr merge <number> so the merge gate can check it."
      fi
      if printf '%s' "$TEXT" | grep -Eq 'BranchProtectionRule|Ruleset|archiveRepository|deleteRepository|updateRepository|transferRepository|deleteRef|updateRef|createRef|createCommitOnBranch'; then
        al_add_reason "Repo rules, settings and refs on the host are the human's. Commit with git and push the branch."
      fi
      if [ "$IS_REVIEWER" = 1 ]; then
        if printf '%s' "$TEXT" | grep -Eq 'APPROVE|REQUEST_CHANGES|resolveReviewThread|dismissPullRequestReview'; then
          al_add_reason "The cold reviewer only comments: no approvals, dismissals or resolved threads."
        fi
      elif [ -n "$AGENT_TYPE" ] && printf '%s' "$TEXT" | grep -Eq '(add|submit|update)PullRequestReview([^T]|$)'; then
        al_add_reason "Only the cold reviewer posts PR reviews. Reply on the review's threads instead."
      fi
      # A GraphQL reply's body sits inside the query, a variable or a file it
      # names, so any marker in the command or in those files counts.
      if [ "$IS_REVIEWER" = 0 ] && [ -n "$AGENT_TYPE" ]; then
        if marker_in_cmd; then
          al_add_reason "Only the cold reviewer re-labels a finding (**now non-blocking** or **now blocking**)."
        elif ! graphql_reads_only; then
          POSTS_REPLY=1
          graphql_files_relabel
          r=$?
          # A read-only query refused only for what reads gh's output.
          if [ "$GQL_PIPE_REFUSED" = 1 ] && [ "$r" != 1 ]; then
            al_add_reason "A command after gh in its pipe runs while gh reads the query file, so the hard stops can't be sure what gh sends. Pipe gh's output only into a filter (jq, grep, sort, tr...), or save it to a file and read that in the next command."
          # With no mutation in its text and every $ or backtick in a
          # variable's -f/-F value, the call is most likely a query whose
          # variables come from the shell in a form gql_vars_plain can't
          # clear, so the fix is in its variables, not a reply's body.
          elif [ "$r" = 2 ] && printf '%s\n' "$CMD" | grep -q '[$`]' && ! printf '%s\n' "$CMD" | grep -qi mutation && ! gql_vars_plain && gql_vars_hold_shell; then
            al_add_reason "The hard stops can't read this GraphQL call's variables. Write each value out (-F n=74), or give a shell variable whole, in double quotes (-F n=\"\$PR\")."
          else
            relabel_reason "$r"
          fi
        fi
      fi
      return
      ;;
  esac
  case "$ep" in
    */pulls/[0-9]*/merge|*/auto_merge|*/merges)
      al_add_reason "Merge with gh pr merge <number> so the merge gate can check it."; return ;;
  esac
  if printf '%s\n' "$ep" | grep -Eq 'rulesets|/protection|/collaborators|/keys(/|$)|/transfer$|/teams/|/hooks(/|$)|/environments|/actions/(secrets|variables|permissions)|/invitations|^(https?://[^/]+(/api/v3)?/)?repos/[^/]+/[^/]+/?$'; then
    al_add_reason "Repo settings, rules, keys and collaborators are the human's ($API_METHOD $ep)."
    return
  fi
  # Actions write is granted only to re-run failed jobs (LOOP.md step 6).
  case "$ep" in
    */actions/*|actions/*)
      if ! printf '%s\n' "$ep" | grep -Eq '(^|/)actions/runs/[^/?]+/rerun-failed-jobs/?$'; then
        al_add_reason "$ACTIONS_WRITE_HINT ($API_METHOD $ep)"
        return
      fi
      ;;
  esac
  case "$ep" in
    */git/refs|*/git/refs/*|*/branches/*/rename)
      al_add_reason "Branch changes through the API are the human's ($API_METHOD $ep). Push the branch with git."; return ;;
  esac
  if printf '%s\n' "$ep" | grep -Eq "(heads|branches)/$MAIN_BRANCH(/|\$)" || has_word "branch=(refs/heads/)?$MAIN_BRANCH" "$(words "$seg")"; then
    al_add_reason "A write to $MAIN_BRANCH through the API. Merge through a PR."
    return
  fi
  case "$ep" in
    */contents/*.github/*|*/contents/.gitlab-ci.yml*|*/contents/*/.gitlab-ci.yml*|*/contents/.circleci/*|*/contents/.buildkite/*)
      al_add_reason "A CI file written through the API skips the hard stops' checks ($API_METHOD $ep). Commit it and push the branch."; return ;;
    */contents/*)
      # With --input, gh sends the file as the body and moves every -f/-F
      # field to the query string, so the branch the API writes to is the
      # file's, which this check can't see. LOOP.md sends the fields instead.
      if has_word '--input(=.*)?' "$(words "$seg")"; then
        al_add_reason "A file write through the API from --input names its branch in the body, which the hard stops can't read. Send the fields instead: -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # A gh function or alias defined in the command can add --input to
      # a call that reads as plain (issue 188).
      cache_args_cut
      if defines_gh; then
        al_add_reason "A file write through the API in a command that defines a gh function or alias, which can change the words gh gets, such as --input, or whose other quoted words name one (eval or bash -c may run them, so a commit message that names gh() counts too). Run the write in a command of its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # So can one from a file the command sources (issue 205).
      if sources_code; then
        al_add_reason "A file write through the API in a command that runs . or source (or mapfile -C, whose callback runs for each line it reads), whose file can define a gh function or alias that changes the words gh gets, such as --input. Run the write in a command of its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # So can a gh other than the one PATH finds (issue 202).
      if picks_gh "$seg"; then
        al_add_reason "A file write through the API in a command that may run a gh other than the one on PATH: gh run by a path (./gh, /tmp/x/gh), hash -p, enable -f, hash or enable with a word the shell builds, or a change to PATH or BASH_CMDS (PATH=/tmp/x gh ..., export PATH=...), which can change the words gh gets, such as --input. A command that only names PATH, such as a commit message, counts too. Run the write in a command of its own, with plain gh: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # eval, bash -c and sh -c read gh's words again, and xargs adds its
      # input to them, so a call run that way, or one hidden in a quoted
      # word or a heredoc beside a plain call, can pass --input <file> with
      # no $ the next check reads (PR 176 review, issue 188).
      if contents_call_hidden "$seg"; then
        if [ "$HIDDEN_WHY" = own ]; then
          al_add_reason "A file write through the API that isn't its own command starting with gh (it runs under eval, bash -c, sh -c, xargs, command, env or the like), so the words gh gets, such as --input, aren't the ones the hard stops read. Run it on its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        else
          al_add_reason "A file write through the API in a command that also has gh api inside a word or a heredoc (a quoted word such as bash -c '...', a --format string or a message that names gh api, a \$( ) or backticks, or a heredoc fed to a shell). The hard stops can't read the words gh gets there, such as --input, so no file write in the command passes. Run the write in a command of its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        fi
        return
      fi
      # A gh function or alias can also come from text eval or trap runs
      # that the shell builds (issue 207).
      if evals_built; then
        al_add_reason "A file write through the API in a command that runs eval or trap on text the shell builds (a \$(...), a variable or backticks), or expands a prompt string (\${X@P}, a PS4 that isn't plain text), which can define a gh function or alias that changes the words gh gets, such as --input. Run the write in a command of its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # So can eval, source or hash -p run under a command word the shell
      # builds (PR 213 review).
      if cmd_word_built; then
        al_add_reason "A file write through the API in a command whose command word the shell builds (\$E, \$(echo eval), \${S:-source}, {eval,}, a pattern such as ev?l), which can run eval, source or hash -p under a name the hard stops can't read and so change the words gh gets, such as --input. Run the write in a command of its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # Or inside a bash 5.3 ${ ...; }, which runs in this shell (PR 213
      # review).
      if funsub_built; then
        al_add_reason "A file write through the API in a command with a \${ ...; } (bash 5.3) that runs eval or trap on text the shell builds, or a command whose command word the shell builds, in this shell, which can define a gh function or alias that changes the words gh gets, such as --input. Run the write in a command of its own: gh api -X PUT <path> -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      # An unquoted expansion in a value splits into more words, so
      # -f branch=loop/$X can pass gh --input <file> while this check reads
      # one loop branch (issue 175). The fields need none.
      if contents_call_expands "$ep" "$seg"; then
        al_add_reason "A file write through the API with a \$ or backtick in its words, which bash may turn into flags the hard stops can't read, such as --input. Write each value out: -F content=@<file.b64> -f message=<message> -f branch=<branch>."
        return
      fi
      if ! printf '%s\n' "$(words "$seg")" | grep -Eq '(^| )branch=[^ ]'; then
        al_add_reason "A file write through the API without -f branch=<branch> goes to the default branch. Name the branch."
        return
      fi
      # Only the loop's branches, as for a push: loop-review.yml passes a PR
      # from any other branch once LOOP_BRANCH_PREFIX is set (decision 0042).
      while IFS= read -r b; do
        b=${b#refs/heads/}
        if [ "$b" != "$MEDIA_BRANCH" ] && ! in_prefix "$b"; then
          al_add_reason "A file write through the API to $b, outside the loop's ${BRANCH_PREFIX} branches. Commit it and push ${BRANCH_PREFIX}<task>."
          return
        fi
      done <<BRANCHES_EOF
$(words "$seg" | sed -n 's/^branch=//p')
BRANCHES_EOF
      ;;
  esac
  if [ "$IS_REVIEWER" = 1 ]; then
    case "$ep" in
      */pulls/[0-9]*/reviews|*/pulls/[0-9]*/comments|*/pulls/[0-9]*/comments/[0-9]*/replies) ;;
      *) al_add_reason "The cold reviewer only posts reviews and replies ($API_METHOD $ep)."; return ;;
    esac
    case "$ep" in
      */reviews)
        # The review's body may be on stdin from a heredoc, so read the whole command.
        if printf '%s' "$TEXT" | tr -d "\"'" | grep -Eq 'event[^,}]*(APPROVE|REQUEST_CHANGES)'; then
          al_add_reason "The cold reviewer only comments: no approvals or requested changes."
        fi
        file=$(printf '%s\n' "$seg" | sed -nE 's/.*--input[ =]([^ ]+).*/\1/p')
        if [ "$API_HIDDEN" = 1 ]; then
          al_add_reason "Post the review from a file (--input <path>) so the hard stops can read it."
        elif [ "$file" = - ]; then
          case "$CMD" in *'<<'*) ;; *) al_add_reason "Post the review from a file (--input <path>) so the hard stops can read it." ;; esac
        elif [ -n "$file" ]; then
          file=$(abs_path "$file")
          if [ -r "$file" ] && grep -Eq '"event"[[:space:]]*:[[:space:]]*"(APPROVE|REQUEST_CHANGES)"' "$file"; then
            al_add_reason "The cold reviewer only comments: no approvals or requested changes."
          fi
        fi
        ;;
    esac
  elif [ -n "$AGENT_TYPE" ]; then
    case "$ep" in
      */pulls/[0-9]*/reviews|*/pulls/[0-9]*/reviews/*)
        al_add_reason "Only the cold reviewer posts PR reviews. Reply on the review's threads instead." ;;
      */pulls/[0-9]*/comments|*/pulls/[0-9]*/comments/[0-9]*/replies|*/pulls/comments/[0-9]*|*'$'*)
        api_reply "$ep" ;;
      *) if endpoint_expands "$ep" || endpoint_hidden "$ep"; then api_reply "$ep" hidden; fi ;;
    esac
  fi
}

# endpoint_query_glob <endpoint>: a gh api call's endpoint word is the
# endpoint written out, then an unquoted ? and a query string (key=...), so
# only the ? makes it a glob: repos/o/r/issues/3?x=1 (issue 104).
# shellcheck disable=SC2016 # awk conditions, not shell
endpoint_query_glob() {
  local c w changes
  while IFS=$TAB read -r c changes w; do
    [ "$changes" = 1 ] || continue
    w=$(unesc "$w")
    case "$w" in *'?'*) ;; *) continue ;; esac
    [ "$(printf '%s' "${w%%\?*}" | sed 's|^/||')" = "$1" ] || continue
    case "${w%%\?*}" in *[*[\{$\`]*) continue ;; esac
    printf '%s' "${w#*\?}" | grep -Eq '^[A-Za-z_][A-Za-z0-9_]*=' && return 0
  done <<QG_EOF
$(scan_lines '$1 == "N" && $5 == 1 { print $2 "\t" $6 "\t" $7 }')
QG_EOF
  return 1
}

# api_reply <endpoint> [hidden]: a named agent's API write that may be a
# thread reply; hidden when only endpoint_expands or endpoint_hidden says so.
api_reply() {
  local r
  POSTS_REPLY=1
  reply_relabels
  r=$?
  # A $ or backtick in the endpoint makes any write unreadable (an unquoted
  # $N can split into .../replies --input <file>), and the fix is the same
  # whatever the endpoint: write its numbers out. An endpoint the hook reads
  # as written out may still be hidden (endpoint_hidden).
  # A quote or $( never closed (on a later line, say) fails the scan, so
  # nothing in the command can be read; the fix is to close it (issue 104).
  if [ "$r" = 2 ] && ! scan_text; then
    al_add_reason "A quote or \$( in this command is never closed, so the hard stops can't read it. Close it, or run the later lines as a command of their own."
    return
  fi
  case "$r:$1" in
    2:*'$'*) al_add_reason "Write the endpoint's numbers out; the hard stops can't read an endpoint built from a variable ($API_METHOD $1)." ;;
    2:*) if endpoint_query_glob "$1"; then
           al_add_reason "Quote the endpoint, or drop its query string: bash may read its unquoted ? as a glob, so the hard stops can't read where this call goes ($API_METHOD $1)."
         elif endpoint_expands "$1"; then
           al_add_reason "Write the endpoint's numbers out; the hard stops can't read an endpoint built from a substitution, glob or brace ($API_METHOD $1)."
         elif [ "${2:-}" = hidden ]; then
           al_add_reason "Write the endpoint out, and keep every expansion in a -f value; the hard stops can't read where this call goes ($API_METHOD $1)."
         else relabel_reason "$r"
         fi ;;
    *) relabel_reason "$r" ;;
  esac
}

# --- run state, read the way the shell splits words (issue 142) ---------------
#
# The segment pass drops quotes and reads each path from the hook's folder, so
# a path with a space in it, a relative path after cd, a glob or a path built
# from a variable got past it. check_run_state reads the command again with
# SCAN_AWK, one command at a time, and refuses a write to the run's state
# (GOAL.md, the marker, run-id and its lock, events.jsonl, an earlier run's
# moved-aside copies) when a word may name it:
#   - a path read from the hook's folder and from each folder a cd or pushd
#     earlier in the command moves to, quotes and spaces kept
#   - a glob, matched one folder at a time as the shell would (a * doesn't
#     reach a dot file); braces count as *
#   - a word with a variable, a substitution or a cd the hook can't read
#     before it: by its last part alone, so $RUN/run-id or ${D}/events*.jsonl
#     counts, and $D or $D/* (anything) doesn't; and by the literal path
#     before its first expansion, with the rest read as *, so
#     <run>/run-id$X or <run>/$F counts
#   - the value after key= (dd's of=, --output=, an assignment), and each
#     quoted or bracketed part of a word (an interpreter's open("<path>"))
#   - the commands inside a $( ), a backtick pair, a shell's -c string or
#     an eval string, from the folder they start in; a cd there moves only
#     them, but for eval's, which moves the commands after it too. They are
#     followed RS_MAX_DEPTH levels deep; text nested deeper, or text the pass
#     can't read (a quote or $( ) it can't close), is refused when it may
#     reach the state (rs_relevant)
#   - each plain part of a heredoc's body or a here-string (an
#     interpreter's code on stdin), split at spaces, quotes and brackets
# A word that may name the state counts as the segment pass's protected
# mention, so with anything in the command that can write it is refused, and
# so does the state's own path written out anywhere in the text, a heredoc's
# body included. A redirect to it, and mkdir or touch on it, are refused on
# their own. A word that may name a folder holding the state is refused in a
# command that removes or moves (rm, rmdir, unlink, mv, shred, find -delete
# or -exec). Copying into the run folder itself is refused when a source is
# named like the state, is a glob, ends in / or /., or the copy is of folders
# (cp -r or -a, rsync -r or -a, ditto).
# Setting AGENT_LOOP_RUN_EXPORT in a command is refused: run-export.sh runs
# that command with sh -c, out of the hook's sight (rs_export). Through env,
# that holds behind any wrapper (timeout, nice, stdbuf).
# The pass checks the time at every word, so a long command is refused at the
# limit like the segment pass, and resolves a word against every folder in
# one awk call.
# Still out of reach: a variable set in an earlier command or the
# environment ($F alone), a path an interpreter builds (os.path.join), a cd
# inside an interpreter's code or a sourced file, a path in a heredoc's body
# built from a variable, a link to the run folder made under another name,
# and folder flags such as git -C or tar -C.
# AGENTS.md: "Reviewing a harness change".

# The names in the run folder that are the harness's, with a stand-in for an
# earlier run's id, so a glob or a variable's last part can be matched
# against them.
RS_NAMES="GOAL.md
run-id
run-id.x
.run-id.lock
.run-id.lock.d
events.jsonl
events.x.jsonl"
# A command is read again only when it holds one of these, a cd or a removal,
# the run folder's name or the export variable. rs_tail_kind's own list is
# the same: a glob or a variable's last part counts only with one in it.
RS_STEMS='GOAL|run|-id|event|json|\.md|lock'
RS_FILES=$(printf '%s\n' "$RS_NAMES" | sed "s#^#$(printf '%s' "$AL_RUN_DIR" | sed 's/[#&\\]/\\&/g')/#"; printf '%s\n' "$COMMON/loop/active")
# RS_BASES: every folder a command so far may run in, each once. RS_CUR: the
# one the next command runs in.
RS_BASES=""
RS_CUR=""
RS_CD_UNKNOWN=0
RS_DEPTH=0
RS_MAX_DEPTH=3
RS_RUN_NAME_RE=$(basename "$AL_RUN_DIR" | sed 's/[][\.*^$+?(){}|/]/\\&/g')
RS_EXPORT_REASON="The run's export command (AGENT_LOOP_RUN_EXPORT) is the human's: run-export.sh runs it out of the hard stops' sight. Run harness/run-export.sh with the environment the session started with."

# abs_from <folder> <path>: abs_path read from another folder.
abs_from() {
  local CWD=$1
  abs_path "$2"
}

# rs_add_base <folder>: the folder the next commands run in.
rs_add_base() {
  RS_CUR=$1
  case "$NL$RS_BASES$NL" in
    *"$NL$1$NL"*) ;;
    *) RS_BASES="$RS_BASES$NL$1" ;;
  esac
}

# rs_glob <word>: the word with each {...} made a *.
rs_glob() { printf '%s' "$1" | sed -E 's/[{][^}]*[}]/*/g'; }

# rs_tail_kind <text>: RS_TK is file when the text's last part, a name or a
# pattern, may be one of the run's state files, and empty otherwise.
rs_tail_kind() {
  local last n
  RS_TK=""
  case "$1" in */loop/active|loop/active) RS_TK="file"; return ;; esac
  last=${1##*/}
  [ -n "$last" ] || return 0
  case "$last" in
    *'*'*|*'?'*|*'['*|*'{'*)
      case "$last" in *GOAL*|*run*|*-id*|*event*|*json*|*.md*|*lock*) ;; *) return 0 ;; esac ;;
  esac
  case "$last" in *'{'*) last=$(rs_glob "$last") ;; esac
  while IFS= read -r n; do
    # shellcheck disable=SC2254 # $last is a pattern on purpose
    case "$n" in $last) RS_TK="file"; return ;; esac
  done <<RS_EOF
$RS_NAMES
RS_EOF
}

# RS_AWK: one call for all of a command's words. Reads queries on stdin,
# "<id> TAB <glob: 0|1> TAB <word>", and prints "<id> TAB <kind> TAB <here>"
# for each: kind is file when the word may name a run-state file or another
# protected file (PROTECTED_RE, a new run's GOAL.md aside), dir when it may
# name a folder above the run's state, - otherwise; here is 1 when the word,
# read from the folder the command runs in (RS_CUR), is the run folder. A
# word is read from each folder in RS_BASES (once, for a path from / or ~),
# with . and .. folded. A glob, braces as *, is matched one folder at a time
# as the shell would (a * doesn't reach a dot file) against the run's files
# (RS_FILES), or a folder above one.
# shellcheck disable=SC2016 # awk program, not shell
RS_AWK='
function fold(p,   a, n, m, i, out, part) {
  n = split(p, a, "/"); m = 0
  for (i = 1; i <= n; i++) {
    if (a[i] == "" || a[i] == ".") continue
    if (a[i] == "..") { if (m > 0) m--; continue }
    part[++m] = a[i]
  }
  out = ""
  for (i = 1; i <= m; i++) out = out "/" part[i]
  return out == "" ? "/" : out
}
function comp_re(c,   r, i, j, n, ch, cls) {
  r = ""; n = length(c); i = 1
  while (i <= n) {
    ch = substr(c, i, 1)
    if (ch == "*") r = r "[^/]*"
    else if (ch == "?") r = r "[^/]"
    else if (ch == "[") {
      j = index(substr(c, i + 2), "]")
      if (j == 0) r = r "\\["
      else {
        cls = substr(c, i + 1, j)
        if (substr(cls, 1, 1) == "!") cls = "^" substr(cls, 2)
        gsub(/\\/, "\\\\", cls)
        r = r "[" cls "]"; i = i + j + 1
      }
    }
    else if (index("]\\.^$+(){}|", ch)) r = r "\\" ch
    else r = r ch
    i++
  }
  return "^" r "$"
}
function gmatch(pat, path, file,   pc, sc, np, ns, i) {
  np = split(pat, pc, "/"); ns = split(path, sc, "/")
  if (file && np != ns) return 0
  if (!file && np > ns) return 0
  for (i = 1; i <= np; i++) {
    if (substr(sc[i], 1, 1) == "." && substr(pc[i], 1, 1) != ".") return 0
    if (sc[i] !~ comp_re(pc[i])) return 0
  }
  return 1
}
function exists(p,   r, line) { r = (getline line < p); close(p); return r >= 0 }
function home(w) {
  if (w == "~") return h
  if (substr(w, 1, 2) == "~/") return h "/" substr(w, 3)
  return w
}
function kind_of(w, g,   abs, b, a, i, k, seen) {
  w = home(w)
  if (g) gsub(/[{][^}]*[}]/, "*", w)
  abs = (substr(w, 1, 1) == "/")
  k = "-"
  for (b = 1; b <= nb; b++) {
    if (bases[b] == "") continue
    a = fold(abs ? w : bases[b] "/" w)
    if (a in seen) continue
    seen[a] = 1
    if (g) {
      for (i = 1; i <= nf; i++) {
        if (files[i] == "") continue
        if (gmatch(a, files[i], 1)) return "file"
        if (gmatch(a, files[i], 0)) k = "dir"
      }
    } else {
      if (a == run "/GOAL.md" || index(a, run "/run-id") == 1 || index(a, run "/.run-id") == 1 || a == marker) return "file"
      if (index(a, run "/events") == 1 && a ~ /\.jsonl$/) return "file"
      if (a ~ prot && !(a ~ /\/GOAL\.md$/ && a != run "/GOAL.md" && !exists(a))) return "file"
      for (i = 1; i <= ns; i++) if (states[i] != "" && (states[i] == a || index(states[i], a "/") == 1)) k = "dir"
    }
    if (abs) break
  }
  return k
}
BEGIN {
  FS = "\t"
  h = ENVIRON["HOME"]; run = ENVIRON["AL_RUN_DIR"]; marker = ENVIRON["RS_MARKER"]
  prot = ENVIRON["PROTECTED_RE"]; cur = ENVIRON["RS_CUR"]
  nb = split(ENVIRON["RS_BASES"], bases, "\n")
  nf = split(ENVIRON["RS_FILES"], files, "\n")
  ns = split(ENVIRON["STATE_PATHS"], states, "\n")
}
{
  w = substr($0, length($1) + length($2) + 3)
  here = 0
  if (!$2) {
    v = home(w)
    here = (fold(substr(v, 1, 1) == "/" ? v : cur "/" v) == run)
  }
  print $1 "\t" kind_of(w, $2) "\t" here
}'

# rs_query <part>: what the shell can tell of a part without reading folders
# (RS_BK: file or empty), and the query for RS_AWK, if any (RS_QG: 0 or 1,
# RS_QW: the word).
#   - a word with a variable, a substitution or a cd the hook can't read
#     before it: by its last part alone, and by the literal path before its
#     first expansion with the rest read as *
#   - after a cd the hook can't read, a relative path also by its name
rs_query() {
  local w=$1 t
  RS_BK=""
  RS_QG=""
  RS_QW=""
  case "$w" in ''|-*) return 0 ;; esac
  case "$w" in
    *'$'*|*'`'*)
      t=${w##*[\$\`]}
      case "$t" in
        '{'*) t=${t#*\}} ;;
        '('*) t=${t##*\)} ;;
        [A-Za-z_]*)
          while :; do case "$t" in [A-Za-z0-9_]*) t=${t#?} ;; *) break ;; esac; done ;;
        [0-9@*#?!\$-]*) t=${t#?} ;;
      esac
      rs_tail_kind "$t"
      RS_BK=$RS_TK
      t=${w%%[\$\`]*}
      case "$t" in ''|'~') ;; *) RS_QG=1; RS_QW="$t*" ;; esac
      return 0 ;;
    *'*'*|*'?'*|*'['*|*'{'*) RS_QG=1; RS_QW=$w ;;
    *) RS_QG=0; RS_QW=$w ;;
  esac
  if [ "$RS_CD_UNKNOWN" = 1 ]; then
    case "$w" in /*|"~"*) ;; *) rs_tail_kind "/$w"; RS_BK=$RS_TK ;; esac
  fi
}

RS_SPLIT='["'"'"'(),;=]'
# RS_BODY_SPLIT: the same, and spaces, for a heredoc's body or a here-string.
RS_BODY_SPLIT='[[:space:]"'"'"'(),;=]'
# rs_parts <word>: RS_PARTS holds the word, its value after key=, and its
# parts between quotes, brackets, commas, semicolons and = (an interpreter's
# code), one per line.
rs_parts() {
  RS_PARTS="$1$NL"
  case "$1" in *=*) RS_PARTS="$RS_PARTS${1#*=}$NL" ;; esac
  case "$1" in
    *$RS_SPLIT*) RS_PARTS="$RS_PARTS${1//$RS_SPLIT/$NL}$NL" ;;
  esac
}

# rs_subst <word>: the text inside each $( ) and backtick pair in the word,
# one per line (newlines inside kept as \n, read back with unesc). A $( )
# ends where the shell ends it (MATCH_AWK), so a ) in a quote, a heredoc or a
# case pattern inside doesn't.
rs_subst() {
  # shellcheck disable=SC2016 # awk program, not shell
  RS_W=$1 LC_ALL=C awk "$MATCH_AWK"'BEGIN {
    s = ENVIRON["RS_W"]; n = length(s); i = 1
    while (i <= n) {
      c = substr(s, i, 1)
      if (c == "$" && substr(s, i + 1, 1) == "(") {
        j = closer(s, n, i + 1)
        if (!j) { out(substr(s, i + 2)); break }
        out(substr(s, i + 2, j - i - 2)); i = j + 1; continue
      }
      if (c == "`") {
        j = index(substr(s, i + 1), "`")
        if (j == 0) { out(substr(s, i + 1)); break }
        out(substr(s, i + 1, j - 1)); i = i + j + 1; continue
      }
      i++
    }
  }
  function out(t) { gsub(/\\/, "\\\\", t); gsub(/\n/, "\\n", t); if (t != "") print ":" t }'
}

# rs_relevant <text>: the text holds something the run-state pass reads (a
# stem of the state's names, a cd or a removal, the run folder's name or the
# export variable). Anything else can't reach the state.
rs_relevant() {
  printf '%s\n' "$1" | grep -Eq -- "$RS_STEMS|active|loop|AGENT_LOOP_RUN_EXPORT|$RS_RUN_NAME_RE|(^|[^[:alnum:]_-])(cd|pushd|rm|rmdir|unlink|mv|shred|find)([[:space:]]|\$)"
}

# rs_unread <text>: the pass can't read the text (a quote or $( ) it can't
# close, or commands nested deeper than it follows). Refused when the text
# may reach the state, since the hook can't tell what it does.
rs_unread() {
  rs_relevant "$1" || return 0
  al_add_reason "The hard stops couldn't read this command (an unclosed quote or \$( ), or commands nested more than $RS_MAX_DEPTH deep) and it may write the loop run's state. Write it more plainly, or as a script file."
}

# rs_nested <text> [eval]: the commands in a $( ), backtick pair or -c
# string, read from the folder the command around them runs in. Their cd
# moves only them, but for eval's, which runs in the same shell.
rs_nested() {
  local saved_bases=$RS_BASES saved_cur=$RS_CUR saved_unknown=$RS_CD_UNKNOWN scan
  if [ "$RS_DEPTH" -ge "$RS_MAX_DEPTH" ]; then rs_unread "$1"; return 0; fi
  scan=$(printf '%s\n' "$1" | LC_ALL=C awk "$SCAN_AWK")
  case "$NL$scan$NL" in *"${NL}ERR$NL"*) rs_unread "$1"; return 0 ;; esac
  RS_DEPTH=$((RS_DEPTH + 1))
  [ "${2:-}" = eval ] || RS_BASES=$RS_CUR
  rs_scan "$scan"
  RS_DEPTH=$((RS_DEPTH - 1))
  [ "${2:-}" != eval ] || return 0
  RS_BASES=$saved_bases
  RS_CUR=$saved_cur
  RS_CD_UNKNOWN=$saved_unknown
}

# rs_export <command name> <word> <word before>: the word sets
# AGENT_LOOP_RUN_EXPORT, as an assignment where it is one (rs_cmd), through a
# builtin that assigns to a bare name, a nameref, or code that eval or env -S
# runs. Unsetting it (unset, env -u) passes: that runs nothing.
rs_export() {
  case "$2" in *AGENT_LOOP_RUN_EXPORT*) ;; *) return 1 ;; esac
  case "$1" in
    eval|export|declare|typeset|local|readonly) return 0 ;;
    env) case "$2" in *AGENT_LOOP_RUN_EXPORT=*|*AGENT_LOOP_RUN_EXPORT+=*) return 0 ;; esac ;;
    read|mapfile|readarray|getopts)
      case "$2" in AGENT_LOOP_RUN_EXPORT|-*AGENT_LOOP_RUN_EXPORT) return 0 ;; esac ;;
    printf)
      case "$2:$3" in AGENT_LOOP_RUN_EXPORT:-v|-vAGENT_LOOP_RUN_EXPORT:*) return 0 ;; esac ;;
  esac
  return 1
}

# rs_cmd <words>: one command's words from SCAN_AWK ("<kind> TAB <flags> TAB
# :<escaped word>" per line), checked with the folders known so far.
rs_cmd() {
  local line k w name="" nidx=-1 cdt="" cdset=0 cdexp=0 remover=0 maker=0 copier=0 folders=0 shell=0 assign=1 kind p into=0 named=0 i=0 n=0 j=0 last prev="" q="" wide="" out id rk here env=0 evals=""
  local -a ks fls ws qkind qpart qshell qread qhere
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    ks[n]=${line%%"$TAB"*}
    line=${line#*"$TAB"}
    fls[n]=${line%%"$TAB"*}
    w=${line#*"$TAB"}
    case "$w" in *\\*) w=$(unesc "$w") ;; *) w=${w#:} ;; esac
    ws[n]=$w
    n=$((n + 1))
  done <<RS_EOF
$1
RS_EOF
  while [ "$i" -lt "$n" ]; do
    k=${ks[$i]}
    w=${ws[$i]}
    i=$((i + 1))
    [ "$k" = W ] || continue
    # Any word, not only the first, for a command behind sudo, xargs or env.
    case "${w##*/}" in
      rm|rmdir|unlink|mv|shred|-delete|-exec|-execdir|-ok) remover=1 ;;
      mkdir|touch|mkfifo) maker=1 ;;
      cp|install|ln|rsync) copier=1 ;;
      ditto) copier=1; folders=1 ;;
      sh|bash|zsh|dash|ksh) shell=1 ;;
    esac
    case "$w" in
      AGENT_LOOP_RUN_EXPORT=*|AGENT_LOOP_RUN_EXPORT+=*)
        case "$assign:$name" in
          1:*|*:export|*:env|*:declare|*:typeset|*:local|*:readonly) al_add_reason "$RS_EXPORT_REASON" ;;
        esac ;;
    esac
    # env behind any wrapper (timeout, nice, stdbuf...): a later word that
    # sets the variable, alone or in an -S string.
    if [ "$env" = 1 ]; then
      case "$w" in *AGENT_LOOP_RUN_EXPORT=*|*AGENT_LOOP_RUN_EXPORT+=*) al_add_reason "$RS_EXPORT_REASON" ;; esac
    fi
    [ "${w##*/}" != env ] || env=1
    # eval's words, joined with spaces, are commands run in this shell.
    [ "$name" != eval ] || evals="${evals:+$evals }$w"
    if [ -n "$name" ] && rs_export "$name" "$w" "$prev"; then al_add_reason "$RS_EXPORT_REASON"; fi
    prev=$w
    if [ -z "$name" ]; then
      case "$w" in
        *=*) case "${w%%=*}" in ''|*[!A-Za-z0-9_+]*) ;; *) continue ;; esac ;;
        sudo|command|builtin|nohup|time|exec|xargs) continue ;;
      esac
      assign=0
      name=${w##*/}
      nidx=$((i - 1))
      continue
    fi
    case "$name:$w" in
      cp:-[!-]*[rRa]*|rsync:-[!-]*[ra]*|cp:--recursive|cp:--archive|rsync:--recursive|rsync:--archive) folders=1 ;;
    esac
    case "$name:$cdset" in
      cd:0|pushd:0)
        case "$w" in
          -) cdset=1; cdexp=1 ;;
          -*) ;;
          *) cdset=1; cdt=$w; case "${fls[$((i - 1))]}" in 1?) cdexp=1 ;; esac ;;
        esac ;;
    esac
  done
  [ -z "$evals" ] || rs_nested "$evals" eval
  last=$RS_CUR
  i=0
  prev=""
  # Each part that may matter, with what the shell can tell of it; the
  # folders are read for all of them in one awk call below.
  while [ "$i" -lt "$n" ]; do
    check_time
    k=${ks[$i]}
    w=${ws[$i]}
    i=$((i + 1))
    # A heredoc's body or a here-string (an interpreter's code on stdin):
    # each plain part, split at spaces too, read as a path from the folders
    # known so far, so open('run-id', 'w') after a cd counts.
    if [ "$k" = Y ]; then
      while IFS= read -r p; do
        case "$p" in ''|-*|*'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) continue ;; esac
        case "$p" in *GOAL*|*run*|*-id*|*event*|*json*|*.md*|*lock*|*active*) ;; *) continue ;; esac
        qkind[j]=Y; qpart[j]=$p; qshell[j]=""
        q="$q$j${TAB}0$TAB$p$NL"
        j=$((j + 1))
      done <<RS_EOF
${w//$RS_BODY_SPLIT/$NL}
RS_EOF
      continue
    fi
    # The commands in a substitution, or in a shell's -c string.
    # shellcheck disable=SC2016 # a literal $( on purpose
    case "$w" in
      *'$('*|*'`'*)
        while IFS= read -r p; do
          [ -n "$p" ] && rs_nested "$(unesc "$p")"
        done <<RS_EOF
$(rs_subst "$w")
RS_EOF
        ;;
    esac
    if [ "$shell" = 1 ] && [ "$k" = W ]; then
      case "$prev" in -c|-[!-]*c) rs_nested "$w" ;; esac
    fi
    prev=$w
    case "$k:$w" in W:-*) continue ;; esac
    # A source of a copy into the run folder that may bring the state with
    # it: a glob, a folder's contents, or any source of a folder copy. The
    # run folder itself, the destination, is dropped below.
    if [ "$copier" = 1 ] && [ "$k" = W ] && [ "$((i - 1))" != "$nidx" ]; then
      case "${w##*/}" in
        *'*'*|*'?'*|*'['*|'.'|'') p=1 ;;
        *) p=$folders ;;
      esac
      case "$w" in *"$NL"*) p=0 ;; esac
      if [ "$p" = 1 ]; then
        qkind[j]=S; qpart[j]=$w; qshell[j]=""
        q="$q$j${TAB}0$TAB$w$NL"
        j=$((j + 1))
      fi
    fi
    # Only a word that may matter is resolved, so a long command stays fast.
    if [ "$remover$copier" = 00 ] && [ "$k" = W ]; then
      case "$w" in
        *GOAL*|*run*|*-id*|*event*|*json*|*.md*|*lock*|*active*|*'*'*|*'?'*|*'['*|*'{'*|*'$'*|*'`'*) ;;
        *) continue ;;
      esac
    fi
    rs_parts "$w"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      # A file copied into the run folder keeps its own name.
      if [ "$k" = W ] && [ "$copier" = 1 ]; then
        rs_tail_kind "/${p##*/}"
        [ -z "$RS_TK" ] || named=1
      fi
      rs_query "$p"
      [ -n "$RS_BK$RS_QG" ] || continue
      qkind[j]=$k; qpart[j]=$p; qshell[j]=$RS_BK
      [ -z "$RS_QG" ] || q="$q$j$TAB$RS_QG$TAB$RS_QW$NL"
      j=$((j + 1))
    done <<RS_EOF
$RS_PARTS
RS_EOF
  done
  if [ -n "$q" ]; then
    out=$(printf '%s' "$q" | RS_BASES=$RS_BASES RS_CUR=$last RS_MARKER="$COMMON/loop/active" RS_FILES=$RS_FILES STATE_PATHS=$STATE_PATHS AL_RUN_DIR=$AL_RUN_DIR PROTECTED_RE=$PROTECTED_RE LC_ALL=C awk "$RS_AWK")
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      id=${line%%"$TAB"*}
      line=${line#*"$TAB"}
      qread[id]=${line%%"$TAB"*}
      qhere[id]=${line#*"$TAB"}
    done <<RS_EOF
$out
RS_EOF
  fi
  check_time
  i=0
  while [ "$i" -lt "$j" ]; do
    k=${qkind[$i]}
    p=${qpart[$i]}
    rk=${qread[$i]:--}
    here=${qhere[$i]:-0}
    i=$((i + 1))
    if [ "$k" = S ]; then
      [ "$here" = 1 ] || wide="$wide$p$NL"
      continue
    fi
    if [ "$k" = Y ]; then
      [ "$rk" != file ] || PROTECTED_MENTION=1
      continue
    fi
    kind=$rk
    [ "${qshell[$((i - 1))]}" = file ] && kind="file"
    case "$kind" in
      file)
        if [ "$k" != W ]; then
          al_add_reason "A redirect that writes the loop run's state ($p)."
        elif [ "$maker" = 1 ]; then
          al_add_reason "Making or touching the loop run's state ($p)."
        else
          PROTECTED_MENTION=1
        fi ;;
      dir)
        [ "$remover" = 1 ] && al_add_reason "Removing or moving the loop run's state ($p)."
        if [ "$k" = W ] && [ "$copier" = 1 ] && [ "$here" = 1 ]; then into=1; fi ;;
    esac
  done
  if [ "$into" = 1 ] && [ "$named" = 1 ]; then
    al_add_reason "Copying or moving a file named like the run's state into the run folder."
  elif [ "$into" = 1 ] && [ -n "${wide:-}" ]; then
    al_add_reason "Copying a folder's contents or a glob into the run folder, which may overwrite the run's state (${wide%%"$NL"*}). Copy into a folder under it."
  fi
  # The folder the next commands run in.
  case "$name" in
    cd|pushd)
      if [ "$cdexp" = 1 ]; then
        RS_CD_UNKNOWN=1
      else
        [ "$cdset" = 1 ] || cdt=$HOME
        rs_add_base "$(abs_from "$last" "$cdt")"
      fi ;;
  esac
}

# rs_scan <SCAN_AWK output>: each command in it, in order, through rs_cmd.
# A heredoc's body (Y) and a here-string (S) go in as Y words; a body that
# comes after a later command's words, in a pipe, goes in on its own.
rs_scan() {
  local line k idx rest prev="" buf=""
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    k=${line%%"$TAB"*}
    case "$k" in W|R|A|S|Y) ;; *) continue ;; esac
    line=${line#*"$TAB"}
    idx=${line%%"$TAB"*}
    rest=${line#*"$TAB"}
    case "$k" in
      S) k=Y ;;
      Y) rest="00$TAB$rest" ;;
    esac
    if [ -n "$prev" ] && [ "$idx" != "$prev" ]; then
      rs_cmd "$buf"
      buf=""
    fi
    prev=$idx
    buf="$buf$k$TAB$rest$NL"
  done <<RS_EOF
$1
RS_EOF
  [ -z "$buf" ] || rs_cmd "$buf"
}

# check_run_state: every command in the text, in order, through rs_cmd.
check_run_state() {
  # The state's own path written out anywhere, a heredoc's body or a quoted
  # string included, counts like the segment pass's protected mention.
  case "$TEXT" in
    *"$AL_RUN_DIR/GOAL.md"*|*"$AL_RUN_DIR/run-id"*|*"$AL_RUN_DIR/.run-id"*|*"$AL_RUN_DIR/events"*|*"$COMMON/loop/active"*) PROTECTED_MENTION=1 ;;
  esac
  rs_relevant "$TEXT" || return 0
  if ! scan_text; then rs_unread "$TEXT"; return 0; fi
  RS_BASES=$CWD
  RS_CUR=$CWD
  RS_CD_UNKNOWN=0
  rs_scan "$SCAN"
}

# Words that can write a file. With a protected path in the same command, the
# command is refused.
WRITE_WORDS_RE='rm|rmdir|mv|cp|tee|truncate|ln|chmod|chown|install|dd|unlink|rsync|tar|unzip|cpio|patch|sed|awk|perl|ruby|node|python[0-9.]*|find|checkout|restore|apply'
# git subcommands the cold reviewer may not run in the loop's repo.
REVIEWER_GIT_RE='commit|merge|rebase|reset|revert|cherry-pick|tag|am|apply|stash|push|switch|checkout|restore|rm|mv|clean|update-ref|symbolic-ref'
# The ones that stay local, which it may run in its own clone (own_clone), to
# check that a test fails without the fix.
REVIEWER_CLONE_GIT_RE='commit|reset|stash|switch|checkout|restore'

# redirects_are_safe: every > in the command writes to a plain path that is
# no protected file, gate file or workflow, or duplicates a descriptor
# (2>&1). Anything it can't read, such as >(...) or a variable, isn't safe.
redirects_are_safe() {
  local r t
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    t=$(printf '%s' "$r" | sed -E 's/^>+[|&]?[[:space:]]*//')
    case "$r" in '>&'[0-9]*|'>&-') continue ;; esac
    case "$t" in ''|'('*|*'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) return 1 ;; esac
    t=$(abs_path "$t")
    if is_protected_path "$t" || holds_run_state "$t" || al_is_gate_path "$t" || al_is_workflow_path "$t"; then
      return 1
    fi
  done <<REDIR_EOF
$(segments "$TEXT" | grep -oE '>+[|&]?[[:space:]]*[^[:space:];|&<>)]*')
REDIR_EOF
  return 0
}

# is_gate_folder <path>: .github, .github/workflows or .github/scripts.
is_gate_folder() {
  case "$(al_norm_path "$(abs_path "$1")")" in
    */.github|*/.github/|*/.github/workflows|*/.github/workflows/|*/.github/scripts|*/.github/scripts/) return 0 ;;
  esac
  return 1
}

# is_gate_name <name>: a file name a gate file has, a pattern that may match
# one, or a whole folder of them.
is_gate_name() {
  local g
  case "$1" in
    *'*'*|*'?'*|*'['*|*'{'*|workflows|scripts|review-gate.cjs|review-gate.js) return 0 ;;
  esac
  while IFS= read -r g; do
    [ -n "$g" ] && [ "$1" = "$g" ] && return 0
  done <<GATE_NAMES_EOF
$(al_gate_workflows)
GATE_NAMES_EOF
  return 1
}

# into_gate_folder <words>: the command copies or unpacks into a folder that
# holds gate files in a way that can write one there: an archive unpacked
# into it (its contents can't be read here), or a source whose name is a gate
# file's, a pattern, a whole workflows or scripts folder, or a folder's
# contents (src/. or src/). Copying an
# ordinary file in, or anything out, passes.
into_gate_folder() {
  local w prev="" dest="" target="" last="" srcs="" unpack=""
  if has_word 'tar|gtar|bsdtar|unzip' "$1"; then
    # Only unpacking writes into -C's folder: making an archive from it reads.
    has_word unzip "$1" && unpack=1
    for w in $1; do
      case "$w" in
        --directory=*) target=${w#*=} ;;
        --extract|--get) unpack=1 ;;
        --*) ;;
        -*x*) unpack=1 ;;
        *) case "$prev" in
             -C|--directory|-d) target=$w ;;
             tar|gtar|bsdtar|*/tar|*/gtar|*/bsdtar) case "$w" in *x*) unpack=1 ;; esac ;;
           esac ;;
      esac
      prev=$w
    done
    [ -n "$unpack" ] && [ -n "$target" ] && is_gate_folder "$target" && return 0
    return 1
  fi
  if has_word 'cpio|pax|7z|7za' "$1"; then
    for w in $1; do is_gate_folder "${w#-o}" && return 0; done
    return 1
  fi
  has_word 'cp|install|rsync|ln|scp|ditto' "$1" || return 1
  for w in $1; do
    case "$w" in
      --target-directory=*) dest=${w#*=} ;;
      -*) ;;
      *) if [ "$prev" = -t ]; then dest=$w; else srcs="$srcs $last"; last=$w; fi ;;
    esac
    prev=$w
  done
  if [ -z "$dest" ]; then dest=$last; else srcs="$srcs $last"; fi
  is_gate_folder "$dest" || return 1
  for w in $srcs; do
    case "$w" in
      cp|install|rsync|ln|scp|ditto|sudo|command) continue ;;
      # A folder's contents (src/. for cp, src/ for rsync) can hold gate files.
      .|*/.|*/) return 0 ;;
    esac
    w=${w%/}
    is_gate_name "${w##*/}" && return 0
  done
  return 1
}

# download_to_gate <words>: curl or wget saves to a gate file or gate folder.
download_to_gate() {
  local w prev="" t
  has_word 'curl|wget' "$1" || return 1
  for w in $1; do
    t=""
    case "$w" in
      --output=*|--output-document=*|--directory-prefix=*|--output-dir=*) t=${w#*=} ;;
      *) case "$prev" in --output|--output-document|--directory-prefix|--output-dir|-[oOP]|-[A-Za-z]*[oOP]) t=$w ;; esac ;;
    esac
    if [ -n "$t" ] && { is_gate_folder "$t" || al_is_gate_path "$(abs_path "$t")"; }; then return 0; fi
    prev=$w
  done
  return 1
}

# in_loop_tree <abs path>: the path is in a working tree of the loop's repo
# (its checkout or one of its worktrees), and not inside its git folder,
# where the run's work/ folder lives. The trees are listed from COMMON, so a
# cwd in a clone under work/ still sees the loop's checkout.
in_loop_tree() {
  local p=$1 t
  [ -n "$COMMON" ] || return 1
  case "$p/" in "${COMMON%/}"/*) return 1 ;; esac
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$p/" in "${t%/}"/*) return 0 ;; esac
  done <<TREES_EOF
$(git -C "$COMMON" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
TREES_EOF
  return 1
}

# check_reviewer_places <words>: the cold reviewer's git branch writes and
# clones stay out of the loop's repo. A branch it makes, moves or deletes must
# be in a clone of its own, named with git -C <full path>; a clone must name its
# target folder, outside every working tree of the repo (the run's work/ folder
# is in the git folder, so it passes). A branch write that names its repo
# another way (--git-dir, --work-tree, GIT_DIR=, GIT_WORK_TREE=) is read as the
# loop's repo, whatever -C says, as is any branch write in a command that names
# one of those variables elsewhere (export GIT_DIR=...; git -C <clone> branch),
# and a clone's relative target is read from the -C folder, where git puts it.
check_reviewer_places() {
  local rws=$1 w prev="" after="" sub="" target="" dash=0 n=0 write=0 list=0 repo="" cdir="" pinned=0 common skip=0
  # [GIT_DIR=<dir>] git [-C <dir>] [--git-dir <dir>]... branch|clone ...
  if has_word 'git|.*/git' "$rws"; then
    for w in $rws; do
      if [ -z "$after" ]; then
        case "$w" in
          git|*/git) after=git ;;
          GIT_DIR=*|GIT_WORK_TREE=*|GIT_COMMON_DIR=*) pinned=1 ;;
        esac
        continue
      fi
      if [ -z "$sub" ]; then
        if [ "$skip" = 1 ]; then skip=0; [ "$prev" = -C ] && case "$w" in /*) cdir=$w ;; *) cdir="${cdir:+$cdir/}$w" ;; esac; prev=""; continue; fi
        case "$w" in
          -C|-c|--git-dir|--work-tree) skip=1; prev=$w ;;
          --git-dir=*|--work-tree=*) ;;
          -*) ;;
          *) sub=$w ;;
        esac
        case "$w" in --git-dir|--git-dir=*|--work-tree|--work-tree=*) pinned=1 ;; esac
        continue
      fi
      case "$sub" in
        branch)
          if [ "$skip" = 1 ]; then skip=0; continue; fi
          # Their value is the next word; they don't put git branch into list mode.
          case "$w" in
            --sort|--format) skip=1; continue ;;
          esac
          case "$w" in
            -d|-D|--delete|-m|-M|--move|-c|-C|--copy|-f|--force|-u|--set-upstream-to|--set-upstream-to=*|--unset-upstream|--edit-description|-t|--track|--track=*|--no-track|--create-reflog) write=1 ;;
            -l|--list|--contains|--no-contains|--merged|--no-merged|--points-at) list=1 ;;
            --*) ;;
            -*) case "$w" in *[dDmMcCfut]*) write=1 ;; esac ;;
            *) n=$((n + 1)) ;;
          esac ;;
        clone)
          if [ "$skip" = 1 ]; then skip=0; continue; fi
          if [ "$dash" = 0 ]; then
            case "$w" in
              --) dash=1; continue ;;
              -b|--branch|-o|--origin|-c|--config|--depth|--reference|--reference-if-able|-u|--upload-pack|--template|--separate-git-dir|--shallow-since|--shallow-exclude|-j|--jobs|--filter|--server-option|--bundle-uri|--ref-format) skip=1; continue ;;
              -*) continue ;;
            esac
          fi
          n=$((n + 1)); [ "$n" = 2 ] && target=$w ;;
        *) break ;;
      esac
    done
    if [ "$pinned" = 1 ] || [ "$GIT_ENV" = 1 ]; then repo='$'; else repo=$cdir; fi
    if [ "$sub" = branch ] && { [ "$write" = 1 ] || { [ "$n" -gt 0 ] && [ "$list" = 0 ]; }; }; then
      case "$repo" in
        *'$'*|*'`'*|*'*'*|*'?'*) common=$COMMON ;;
        '') if [ "$MOVES" = 1 ]; then common=$COMMON; else common=$(al_common_dir "$CWD"); fi ;;
        /*) common=$(al_common_dir "$(abs_path "$repo")") ;;
        *) if [ "$MOVES" = 1 ]; then common=$COMMON; else common=$(al_common_dir "$(abs_path "$repo")"); fi ;;
      esac
      if [ -n "$common" ] && [ "$common" = "$COMMON" ]; then
        al_add_reason "The cold reviewer only comments: git branch here can make, move or delete the loop's branches. Name the trial merge in your own clone: git -C <scratch dir>/repo branch -f review-merge <commit>, with the folder's path in full."
      fi
    fi
  fi
  # gh repo clone <repo> [<dir>] [-- <git flags>]
  if [ "$sub" != clone ] && has_word 'gh|.*/gh' "$rws"; then
    after=""; n=0; target=""
    for w in $rws; do
      case "$after" in
        '') gh_word "$w" && after=gh ;;
        gh) case "$w" in repo) after=repo ;; -*) ;; *) after=other ;; esac ;;
        repo) case "$w" in clone) sub=clone; after=clone ;; -*) ;; *) after=other ;; esac ;;
        clone)
          if [ "$skip" = 1 ]; then skip=0; continue; fi
          case "$w" in
            --) break ;;
            -u|--upstream-remote-name) skip=1 ;;
            -*) ;;
            *) n=$((n + 1)); [ "$n" = 2 ] && target=$w ;;
          esac ;;
      esac
    done
  fi
  [ "$sub" = clone ] || return 0
  if [ -z "$target" ]; then
    al_add_reason "The cold reviewer only comments: a clone with no target folder lands in the folder you are in. Pass the scratch folder in full, as REVIEW.md step 4 says: git clone https://<host>/<owner>/<repo>.git <scratch dir>/repo."
    return
  fi
  case "$target" in
    *'$'*|*'`'*|*'*'*|*'?'*|\~*) al_add_reason "The cold reviewer only comments: a clone whose target folder the hard stops can't read. Name the scratch folder in full."; return ;;
    /*) ;;
    *)
      if [ "$MOVES" = 1 ]; then al_add_reason "The cold reviewer only comments: a clone into a relative folder after cd. Name the scratch folder in full."; return; fi
      # git -C <dir> clone <url> <relative>: git puts it under <dir>.
      if [ -n "$cdir" ]; then
        case "$cdir" in
          *'$'*|*'`'*|*'*'*|*'?'*|\~*) al_add_reason "The cold reviewer only comments: a clone whose target folder the hard stops can't read. Name the scratch folder in full."; return ;;
        esac
        target="$cdir/$target"
      fi ;;
  esac
  if in_loop_tree "$(abs_path "$target")"; then
    al_add_reason "The cold reviewer only comments: a clone into the repo's working tree ($target). Clone into your scratch folder, outside the repo, as REVIEW.md step 4 says."
  fi
}

# git_c_folder <words>: the folder a git command's -C options name, as it
# writes them (a relative one after a full path is read from it), or nothing.
# Fails when the command names its repo with --git-dir or --work-tree.
git_c_folder() {
  local w after=0 prev="" dir=""
  for w in $1; do
    if [ "$after" = 0 ]; then case "$w" in git|*/git) after=1 ;; esac; continue; fi
    case "$prev" in
      -C) case "$w" in /*) dir=$w ;; *) dir="${dir:+$dir/}$w" ;; esac; prev=""; continue ;;
      -c) prev=""; continue ;;
    esac
    case "$w" in
      --git-dir|--git-dir=*|--work-tree|--work-tree=*) return 1 ;;
      -*) prev=$w ;;
      *) break ;;
    esac
  done
  printf '%s\n' "$dir"
}

# own_clone <words>: the git command names, with -C and a full path, a plain
# clone in the run's work/ folder: its work tree and its own .git folder are
# both there, so nothing it changes locally is the loop's. git reads the path
# itself, so a link in it counts as where it leads.
own_clone() {
  local dir top work
  [ "$GIT_ENV" = 0 ] || return 1
  # A work tree set in the same command isn't in the clone's config yet.
  printf '%s\n' "$CMD" | grep -Eqi 'core\.worktree|GIT_INDEX_FILE' && return 1
  # Without its .git, git finds the loop's repo above the clone.
  printf '%s\n' "$CMD" | grep -Eq "(^|[^[:alnum:]_-])(rm|mv)[[:space:]][^;&|]*[[:space:]/\"']\.git/?([[:space:]\"';&|)]|\$)" && return 1
  dir=$(git_c_folder "$1") || return 1
  case "$dir" in *'$'*|*'*'*|*'?'*|*'['*|*'{'*) return 1 ;; /*) ;; *) return 1 ;; esac
  top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 1
  work=$(cd -P "$AL_RUN_DIR/work" 2>/dev/null && pwd -P) || return 1
  case "$top" in "$work"/*) ;; *) return 1 ;; esac
  [ -d "$top/.git" ] && [ ! -L "$top/.git" ]
}

# in_loop_worktree <path> <words>: the path, as git worktree remove takes it,
# is a worktree of the loop's repo inside one of the loop's own (a folder with
# its prefix), such as an author's scratch checkout. The loop owns everything
# there. The main checkout, git's first in the list, never counts as the
# loop's own.
in_loop_worktree() {
  local p=$1 dir trees t inside=0 listed=0
  case "$p" in
    *'$'*|*'*'*|*'?'*|*'['*|*'{'*|\~*) return 1 ;;
    /*) ;;
    *)
      dir=$(git_c_folder "$2") || return 1
      case "$dir" in
        *'$'*|*'*'*|*'?'*|*'['*|*'{'*|\~*) return 1 ;;
        /*) p="$dir/$p" ;;
        *) [ "$MOVES" = 0 ] || return 1; p="$CWD/${dir:+$dir/}$p" ;;
      esac ;;
  esac
  p=$(cd -P "$p" 2>/dev/null && pwd -P) || return 1
  trees=$(git -C "$COMMON" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | sed 1d)
  while IFS= read -r t; do
    [ "$t" = "$p" ] && listed=1
    case "${t##*/}" in "$WORKTREE_PREFIX"*) case "$p" in "$t"/*) inside=1 ;; esac ;; esac
  done <<TREES_EOF
$trees
TREES_EOF
  [ "$listed" = 1 ] && [ "$inside" = 1 ]
}

check_segment() {
  local seg=$1 ws w a sub="" skip=0 after=0 protected=0 holds=0 gseg gws
  check_time
  ws=$(words "$seg")
  # One grep per rule for the whole segment, so a long command stays fast.
  while IFS= read -r w; do
    [ -n "$w" ] && al_add_reason "Credential file: $w."
  done <<CRED_EOF
$(credential_words "$ws")
CRED_EOF
  # Only a word that names a protected file, or ends like the run's GOAL.md,
  # marker, run id or event log, can be one once resolved.
  # A word is also cut at , and =, so dd's of=<path> and an interpreter's
  # open("<path>","w") name the path itself.
  # shellcheck disable=SC2020 # one character for one, on purpose
  for w in $(printf '%s\n' "$ws" | tr ',=' '\n\n' | grep -E -- "$PROTECTED_RE|GOAL\.md\$|active\$|run-id[^/]*\$|events[^/]*\.jsonl\$"); do
    is_protected_path "$w" && protected=1
  done
  # gh's config and data count only where this segment writes, or, after a
  # cd or pushd into one of their folders, where a later one writes anything
  # (issue 218). Only a segment with text GH_CONFIG_RE can match is read,
  # so a long command of other segments stays fast.
  # A name an earlier segment set to such a path, and a relative .config
  # after a cd to the home folder, are read as the path (gh_config_seg).
  gseg=$seg gws=$ws
  if [ -n "$GH_CONFIG_VARS" ] || [ "$GH_HOME_CD" = 1 ]; then
    gseg=$(gh_config_seg "$seg")
    [ "$gseg" = "$seg" ] || gws=$(words "$gseg")
  fi
  case "$gws" in
    *gh/*|*.config*|*.local/share*|*XDG_*|*GH_CONFIG_DIR*)
      # shellcheck disable=SC2020 # one character for one, on purpose
      if printf '%s\n' "$gws" | tr ',=' '\n\n' | grep -Eq -- "$GH_CONFIG_RE"; then
        has_word 'cd|pushd' "$gws" && GH_CONFIG_CD=1
        if gh_config_writes "$gseg" "$gws"; then
          al_add_reason "A write to a protected file (a gate workflow, another CI system's config, agent hooks, gh's config.yml, or the run's GOAL.md, marker, run id or event log)."
        fi
      fi ;;
  esac
  if [ "$GH_CONFIG_CD" = 1 ] && ! has_word 'cd|pushd' "$ws" && GH_CONFIG_RE=. gh_config_writes "$seg" "$ws"; then
    al_add_reason "A write to a protected file (a gate workflow, another CI system's config, agent hooks, gh's config.yml, or the run's GOAL.md, marker, run id or event log)."
  fi
  case "$gws" in
    *clone*|*curl*|*wget*)
      if gh_config_saves "$(printf '%s\n' "$gseg" | sed -E 's/[<>]+[|]?[[:space:]]*[^[:space:]<>]+/ /g')" && ! gh_save_is_text "$seg"; then
        al_add_reason "A clone or download into gh's config or extensions folder, which are the human's. Save it in another folder."
      fi ;;
  esac
  # Beside a clone or download, a cd that is only text moves nothing.
  w=0
  case "$TEXT" in *clone*|*curl*|*wget*) if has_word 'cd|pushd|popd' "$ws" && gh_save_is_text "$seg"; then w=1; fi ;; esac
  [ "$w" = 1 ] || gh_config_note "$ws" "$gws"
  # Words such as open(".github/workflows/x.yml","w") hold a path among
  # quotes and brackets: take the path-shaped part.
  for w in $(printf '%s\n' "$ws" | grep -oE -- "[^\"'(),;=\`]*\\.github[^\"'(),;=\`]*"); do
    # A path in the text of a file that nothing here runs isn't its target.
    only_written "$seg" && break
    a=$(abs_path "$w")
    case "${a%/}" in
      # The folders themselves: copying a workflow into one is fine, removing
      # or moving one takes the gate files with it.
      */.github|*/.github/workflows)
        if has_word 'rm|rmdir|mv|unlink|rsync|checkout|restore|-delete|-exec|-execdir|-ok' "$ws"; then protected=1; else WORKFLOW_MENTION=1; fi ;;
      # The folder that holds the review gate's script: removing or moving it
      # takes the script with it; anything else in it is an ordinary file.
      */.github/scripts)
        if has_word 'rm|rmdir|mv|unlink|rsync|checkout|restore|-delete|-exec|-execdir|-ok' "$ws"; then protected=1; fi ;;
      *) if al_is_gate_path "$a"; then protected=1
         elif al_is_workflow_path "$w"; then WORKFLOW_MENTION=1
         fi ;;
    esac
  done
  if into_gate_folder "$ws" || download_to_gate "$ws"; then
    al_add_reason "Copying, unpacking or downloading into a folder that holds gate files can overwrite one (the gate workflows, .github/scripts/review-gate.cjs). Copy an ordinary file in by its own name."
  fi
  if has_word 'rm|rmdir|mv|unlink|find' "$ws"; then
    for w in $ws; do
      case "$w" in -*|*=*) ;; *) holds_run_state "$w" && holds=1 ;; esac
    done
  fi
  [ "$protected" = 1 ] && PROTECTED_MENTION=1
  if [ "$holds" = 1 ] && { has_word 'rm|rmdir|mv|unlink' "$ws" || { has_word find "$ws" && has_word '-delete|-exec|-execdir' "$ws"; }; }; then
    al_add_reason "Removing or moving the loop run's state."
  fi
  if has_word 'git|.*/git' "$ws" && ! only_data "$seg"; then
    for w in $ws; do
      if [ "$after" = 0 ]; then case "$w" in git|*/git) after=1 ;; esac; continue; fi
      if [ "$skip" = 1 ]; then skip=0; continue; fi
      case "$w" in -C|-c|--git-dir|--work-tree) skip=1 ;; -*) ;; *) sub=$w; break ;; esac
    done
    # git stash push sends nothing.
    [ "$sub" != stash ] && has_word push "$ws" && check_push "$seg"
    [ "$sub" = commit ] && has_word --allow-empty "$ws" && check_empty_commit "$ws"
    case " $seg " in
      *" worktree remove "*)
        w=$(printf '%s\n' "$seg" | sed -E 's/.* worktree remove //' | tr ' ' '\n' | grep -v '^-' | head -n 1)
        case "$(basename "${w:-.}")" in
          "$WORKTREE_PREFIX"*) ;;
          *)
            if [ "$IS_REVIEWER" = 1 ] || ! in_loop_worktree "$w" "$ws"; then
              al_add_reason "Removing worktree ${w:-?}, which the loop didn't create (its folder lacks the $WORKTREE_PREFIX prefix, and the hard stops can't see it inside one of the loop's own worktrees)."
            fi ;;
        esac ;;
    esac
    if [ "$IS_REVIEWER" = 1 ] && [ -n "$sub" ] && has_word "$REVIEWER_GIT_RE" "$sub"; then
      if ! has_word "$REVIEWER_CLONE_GIT_RE" "$sub"; then
        al_add_reason "The cold reviewer only comments: git $sub can change the repo. Review another commit in a plain clone of your own, as REVIEW.md step 4 says."
      elif ! own_clone "$ws"; then
        al_add_reason "The cold reviewer only comments: git $sub can change the repo. Run it only in a plain clone of your own in the run's work/ folder, made by an earlier command and named in full: git -C <scratch dir>/repo $sub ... (REVIEW.md step 4)."
      fi
    fi
  fi
  # gh's own quoted words are cut, so a gh repo clone is always read.
  if [ "$IS_REVIEWER" = 1 ] && has_word 'git|.*/git|gh|.*/gh' "$ws" && has_word 'branch|clone' "$ws" \
    && { ! only_data "$seg" || [[ $seg =~ (^|[ /])gh\ (.*\ )?repo\ (.*\ )?clone ]]; }; then
    check_reviewer_places "$ws"
  fi
  if [ "$IS_REVIEWER" = 1 ] && has_word '(.*/)?resolve-thread\.sh' "$ws"; then
    al_add_reason "The cold reviewer only comments: no resolved threads (resolve-thread.sh)."
  fi
  if has_word 'gh|.*/gh' "$ws"; then SEG_PASS=1; check_gh "$seg"; SEG_PASS=0; fi
}

if [ -n "$CMD" ]; then
  TEXT=$(data_free_text "$CMD")
  # A command that changes folder pushes from somewhere the hook can't see.
  MOVES=0
  PROTECTED_MENTION=0
  WORKFLOW_MENTION=0
  printf '%s\n' "$TEXT" | grep -Eq '(^|[^[:alnum:]_-])(cd|pushd)([[:space:]]|$)' && MOVES=1
  # A git variable set in one segment and read by git in a later one.
  GIT_ENV=0
  printf '%s\n' "$CMD" | grep -Eq '(^|[^[:alnum:]_])GIT_(DIR|WORK_TREE|COMMON_DIR)([^[:alnum:]_]|$)' && GIT_ENV=1
  SEG_TEXT=$TEXT
  if [ "$MOVES" = 1 ]; then case "$TEXT" in *'('*) SEG_TEXT=$(gh_mark_subshells "$TEXT") ;; esac; fi
  while IFS= read -r seg; do
    case "$seg" in
      '') ;;
      "$SUB_OPEN"|"$SUB_CLOSE") gh_subshell "$seg" ;;
      *) check_segment "$seg" ;;
    esac
  done <<SEG_EOF
$(segments "$SEG_TEXT")
SEG_EOF
  # A second read of each gh command, with quotes (check_scanned_gh), and of
  # each gh api call (check_scanned_api).
  if scan_text; then check_scanned_gh; fi
  # A command word the shell builds may be gh (issue 216).
  cache_args_cut data
  check_segments_built
  # In a command that runs gh (or a command word that may be gh), a variable
  # set through a name the shell builds may be PATH or GH_CONFIG_DIR, and a
  # GH_CONFIG_DIR or XDG_CONFIG_HOME the command sets picks a config folder,
  # with its aliases, that the agent may have written (issue 218).
  if [ "$RUNS_GH" = 1 ]; then
    if assigns_built_name; then
      al_add_reason "A command that runs gh and sets a variable whose name the shell builds (printf -v \"\$n\", declare \"PA\${e}TH=...\", export, read or env with such a name), which may be PATH or GH_CONFIG_DIR, so the gh that runs, or its aliases, may not be the ones the hard stops read. Write the name out, or run gh in a command of its own."
    fi
    if gh_config_named; then
      al_add_reason "A command that runs gh and sets GH_CONFIG_DIR or XDG_CONFIG_HOME (or XDG_DATA_HOME or HOME, or only names one), which picks gh's config and data folders and so its aliases and extensions, which run gh commands or code the hard stops never read. gh's config is the human's: run gh with its own. If the name is only text, in a message or a body, write that text in a command of its own (a commit, or a file passed with --body-file), then run gh in another."
    fi
  fi
  if [ "$CHECKED_API" != "$NL" ] && scan_text; then check_scanned_api; fi
  # A second read for the run's state, with quotes and cd (check_run_state).
  check_run_state

  # A protected path anywhere in the command, with anything that can write
  # anywhere in it. Reading one with cat, grep or git passes.
  if [ "$PROTECTED_MENTION" = 1 ] || [ "$WORKFLOW_MENTION" = 1 ]; then
    ALL_WORDS=$(words "$(segments "$TEXT" | tr '\n' ' ')")
    WRITES=0
    if has_word "$WRITE_WORDS_RE" "$ALL_WORDS" || ! redirects_are_safe; then WRITES=1; fi
    if [ "$PROTECTED_MENTION" = 1 ] && [ "$WRITES" = 1 ]; then
      al_add_reason "A write to a protected file (a gate workflow, another CI system's config, agent hooks, gh's config.yml, or the run's GOAL.md, marker, run id or event log)."
    fi
    # A write to another workflow: the whole command, heredoc bodies included,
    # is the text it may write. The push check below reads the file itself.
    # What makes it a write is read without the text of files nothing runs,
    # unless a cd may have put a relative target in the workflows folder.
    if [ "$WORKFLOW_MENTION" = 1 ] && [ "$WRITES" = 1 ] && [ "$MOVES" = 0 ]; then
      written_text_cut
      if [ -n "$FILE_SEGS" ] && ! has_word "$WRITE_WORDS_RE" "$(words "$FILE_SEGS")" \
        && TEXT=$FILE_TEXT redirects_are_safe; then WRITES=0; fi
    fi
    if [ "$WORKFLOW_MENTION" = 1 ] && [ "$WRITES" = 1 ]; then
      add_workflow_reasons "$(printf '%s\n' "$CMD" | al_workflow_risks)"
    fi
  fi

  # A named agent other than the reviewer never sends the verdict marker.
  if [ "$IS_REVIEWER" = 0 ] && [ -n "$AGENT_TYPE" ]; then
    # A marker in a file that nothing here runs or posts isn't sent.
    REST=$TEXT
    case "$TEXT" in *loop-review:*) written_text_cut; has_word 'gh|.*/gh' "$(words "$FILE_SEGS")" || REST=$FILE_TEXT ;; esac
    case "$REST" in *loop-review:*) al_add_reason "Only the cold reviewer posts a loop-review verdict." ;; esac
    # A re-label marker anywhere else in the command: a reply by curl, a
    # script or an endpoint the hook can't read, or a body cut across lines.
    # Only a gh api reply whose inline body the hook read (READ_BODY) may
    # mention one, so that body is cut out first.
    REST=$TEXT
    [ -n "$READ_BODY" ] && REST=$(text_without "${READ_BODY% *}" "${READ_BODY#* }")
    if segments "$REST" | has_marker; then
      # When the reply's own body is the only place with a marker, the reply
      # as a command of its own would pass, so the reason says so.
      if [ -n "$UNCUT_BODY" ] && ! segments "$(text_without "${UNCUT_BODY% *}" "${UNCUT_BODY#* }")" | has_marker; then
        al_add_reason "This reply mentions a re-label marker (**now non-blocking** or **now blocking**) after its start, which passes only when every other command beside it only reads or deletes files. Post the reply as a command of its own."
      else
        al_add_reason "Only the cold reviewer re-labels a finding (**now non-blocking** or **now blocking**)."
      fi
    fi
    # With bash history in play, a later line can rerun the reply with its
    # text changed, so the body the checks read isn't the one gh posts.
    # What gh only sends (gh_data_text) is left out, so a reply about history
    # passes.
    if [ "$POSTS_REPLY" = 1 ] && uses_history "$(gh_data_text)"; then
      al_add_reason "This command turns on bash history (set -H, set -o history or histexpand, bash -i, histchars, fc or history), or may through a brace expansion or a pattern the shell expands, so a later line can rerun the reply with its text changed after the hard stops read it. Post the reply as a command of its own, without history expansion."
    fi
  fi

  while IFS= read -r pat; do
    [ -n "$pat" ] || continue
    printf '%s' "$TEXT" | grep -Eq -- "$pat" 2>/dev/null
    case $? in
      0) al_add_reason "The run's GOAL.md lists this as ask-first (deny: $pat)." ;;
      1) ;;
      *) al_add_reason "The deny pattern \"$pat\" in GOAL.md won't parse as an extended regex, so nothing can run until the human fixes it." ;;
    esac
  done <<DENY_EOF
$(al_settings deny)
DENY_EOF
fi
# --- MCP tools -------------------------------------------------------------------

# Claude Code and Codex name them mcp__<server>__<tool>. Cursor's preToolUse
# names them MCP:<tool>, and its beforeMCPExecution gives the bare tool name.
MCP_TOOL=""
case "$TOOL" in
  mcp__*|MCP:*) MCP_TOOL=$TOOL ;;
  *) [ "$EVENT" = beforeMCPExecution ] && MCP_TOOL=$TOOL ;;
esac

if [ -n "$MCP_TOOL" ]; then
  case "$MCP_TOOL" in
    *merge_pull_request*|*merge_pr*|*mergePullRequest*)
      pr=$(printf '%s' "$MCP_INPUT" | jq -r '.pullNumber // .pull_number // .pr_number // .number // empty' 2>/dev/null)
      repo=$(printf '%s' "$MCP_INPUT" | jq -r 'if .owner and .repo then "\(.owner)/\(.repo)" else empty end' 2>/dev/null)
      MERGE_PRS="$MERGE_PRS ${pr:-UNKNOWN}@${repo:--}"
      ;;
    *enable_auto_merge*|*auto_merge*)
      al_add_reason "Auto-merge skips the merge gate. Merge with gh pr merge <number> once the gate passes."
      ;;
    # Matched on the ending, since each client names the server its own way.
    # reopen_decision passes: it is how the loop asks back (issue 227).
    *answer_decision)
      al_add_reason "Only the decider answers a decision. Ask them to answer it in the tracker, naming its display ID, and carry on with what it doesn't block (DECISIONS.md: Raising it)."
      ;;
  esac
  if [ "$IS_REVIEWER" = 1 ]; then
    case "$MCP_TOOL" in
      *merge*|*approve*|*resolve*|*push*|*create_or_update_file*|*delete_file*|*update_pull_request*)
        al_add_reason "The cold reviewer only comments ($MCP_TOOL)." ;;
    esac
    case "$MCP_INPUT" in *'"APPROVE"'*|*'"REQUEST_CHANGES"'*)
      al_add_reason "The cold reviewer only comments: no approvals or requested changes." ;;
    esac
  elif [ -n "$AGENT_TYPE" ]; then
    # Only a PR review carries a verdict the merge gate reads. Tracker writes
    # (a task description sent back whole, which may quote the marker) pass.
    case "$MCP_TOOL" in *review*|*Review*)
      case "$MCP_INPUT" in *loop-review:*)
        al_add_reason "Only the cold reviewer posts a loop-review verdict." ;;
      esac ;;
    esac
    # A re-label changes a finding's label for whoever actions the review.
    if printf '%s' "$MCP_INPUT" | jq -r '.body // empty | strings' 2>/dev/null | opens_with_relabel; then
      al_add_reason "Only the cold reviewer re-labels a finding (**now non-blocking** or **now blocking**)."
    fi
  fi
fi

# --- the merge gate ----------------------------------------------------------------

check_time

for item in $(printf '%s' "$MERGE_PRS" | tr ' ' '\n' | sort -u); do
  pr=${item%@*}
  repo=${item#*@}
  [ "$repo" = - ] && repo=""
  if [ "$pr" = UNKNOWN ]; then
    al_add_reason "A merge whose PR number the harness can't read. Merge with gh pr merge <number>."
    continue
  fi
  if ! out=$("$HARNESS_DIR/merge-gate.sh" "$pr" "$CWD" "$repo" 2>&1); then
    al_add_reason "Merge gate failed for PR $pr:
$out"
  fi
done

al_finish
