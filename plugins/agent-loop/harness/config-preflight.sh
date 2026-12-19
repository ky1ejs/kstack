#!/usr/bin/env bash
# Lists the secrets and variables that the workflows running on main need and
# the repo host doesn't have, all at once, so the human sets every gap in one
# go instead of learning of them one failed run at a time (LOOP.md: intake,
# step 9 and "Watching main"). GitHub Actions only.
#
# Usage: config-preflight.sh [--repo owner/repo] [--dir repo-folder]
#                            [--branch main] [--workflow path]...
#
# --workflow names a workflow file, relative to the repo folder or absolute,
# and every file it names is checked, whatever its trigger: the caller knows
# it runs, such as a job that already failed on main. With none, every file
# in .github/workflows is read, and only the workflows that run outside a
# pull request are checked: on a push to the default branch or a tag,
# workflow_run, schedule, release, deployment, deployment_status or
# repository_dispatch, or on workflow_dispatch when the workflow looks like a
# deploy (a job names an environment, or its name or file says deploy,
# release, publish, upload, ship, distribute, testflight, store or prod).
# A workflow only other workflows call is skipped either way: it is read
# through its callers. The YAML is read as text, so unusual YAML may be
# misread.
#
# Every secrets.<NAME> and vars.<NAME> inside a ${{ }} expression (or an if:)
# of a checked workflow is
# compared, by name only, with the repository's, the organization's shared
# with it, and those of the environment the job names (`environment:`). A
# job's own if: is read before the job takes its environment, so only the
# repository's and organization's names count for it.
# GITHUB_TOKEN is built in. A job that calls a workflow in this repo
# (uses: ./.github/workflows/...) needs that workflow's variables too, and its
# secrets when it passes them with `secrets: inherit`. Without that, a called
# job that names an environment still reads that environment's own secrets,
# and no repository or organization ones: each secret it reads that the
# caller doesn't pass by name under `secrets:` must be set in that
# environment. An expression may run over several lines. Values are never
# read.
#
# Prints a "checked:" or "skipped:" line per workflow, then the missing names
# grouped by where they must be set, each with the workflow and job that need
# it, then "check by hand:" lines for what can't be checked by name.
# Exit 0 when nothing is missing, 1 when something is, 2 when it couldn't read
# what it needs (the reason goes to stderr), such as a token that can't list
# secret names.
# Needs: gh, signed in; jq; git.

set -u

REPO=""
DIR=""
BRANCH=""
WORKFLOWS=""
die() { printf 'config-preflight: %s\n' "$1" >&2; exit 2; }
need_value() {
  if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value"; fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--dir|--branch|--workflow) need_value "$@" ;;
  esac
  case "$1" in
    --repo) REPO=$2; shift 2 ;;
    --dir) DIR=$2; shift 2 ;;
    --branch) BRANCH=$2; shift 2 ;;
    --workflow) WORKFLOWS="$WORKFLOWS${WORKFLOWS:+
}$2"; shift 2 ;;
    *) die "unknown argument $1" ;;
  esac
done

command -v jq >/dev/null 2>&1 || die "needs jq"
command -v gh >/dev/null 2>&1 || die "needs gh"
if [ -z "$DIR" ]; then
  DIR=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git repo; pass --dir <repo folder>"
fi
[ -d "$DIR" ] || die "no folder $DIR"
DIR=$(cd "$DIR" && pwd)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
NL='
'
TAB=$(printf '\t')

# --- reading a workflow -----------------------------------------------------

# parse <file>: one record a line, fields split by tabs:
#   N name        the workflow's name
#   T event       a trigger under on:
#   B pattern     push branches; I: push branches-ignore; G: push tags
#   J job         a job; E job env: its environment; U job uses: a called
#                 workflow; H job: it passes secrets: inherit; P job NAME: it
#                 passes that secret by name under secrets:
#   R job kind NAME   a reference (job is empty at the workflow's top level,
#                 and job:if for the job's own if:)
#   Q job text    a reference that can't be read by name
parse() {
  awk '
    function ind(s) { return match(s, /[^ ]/) ? RSTART - 1 : -1 }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function unq(s) {
      s = trim(s)
      if (s ~ /^".*"$/ || s ~ /^\047.*\047$/) s = substr(s, 2, length(s) - 2)
      return s
    }
    function key(s) { s = trim(s); sub(/^- */, "", s); sub(/:.*/, "", s); return unq(s) }
    function val(s) { s = trim(s); if (s !~ /:/) return ""; sub(/^[^:]*:/, "", s); return trim(s) }
    # items <code> <value>: a scalar or an inline [a, b] list, one record each.
    function items(code, s,   n, parts, i, v) {
      s = trim(s)
      if (s == "") return
      if (s ~ /^\[/) { s = substr(s, 2); sub(/\][ \t]*$/, "", s) }
      n = split(s, parts, ",")
      for (i = 1; i <= n; i++) { v = unq(parts[i]); if (v != "") print code "\t" v }
    }
    # strip <line>: the line without its YAML comment. A # starts one at the
    # start of the line or after a space, outside a quoted scalar; in a plain
    # scalar a quote is just text, so only a quote that opens a scalar (at
    # the start, after "- ", ": ", "[", "{" or ",") is followed to its end.
    function blank(c) { return c == "" || c == " " || c == "\t" }
    function strip(s,   n, i, c, q, out, start) {
      n = length(s); out = ""; start = 1
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (start && (c == "\"" || c == "\047")) {
          q = c; out = out c
          for (i++; i <= n; i++) {
            c = substr(s, i, 1); out = out c
            if (q == "\"" && c == "\\") { i++; out = out substr(s, i, 1); continue }
            if (c == q) {
              if (q == "\047" && substr(s, i + 1, 1) == "\047") { i++; out = out c; continue }
              break
            }
          }
          start = 0; continue
        }
        if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) break
        out = out c
        if (c == " " || c == "\t") continue
        if (c == "-" && start && blank(substr(s, i + 1, 1))) continue
        start = (c == "[" || c == "{" || c == "," || (c == ":" && blank(substr(s, i + 1, 1))))
      }
      return out
    }
    # exprs <line>: the text of its ${{ ... }} expressions, where secrets and
    # vars can be read; a file name such as secrets.json elsewhere is not one.
    # An if: value is an expression without ${{ }} too (iflast says so). An
    # expression left open at the end of a line sets open, and the next call
    # reads from the start of its line up to the }} that closes it.
    function exprs(s,   out, t, p) {
      out = ""; iflast = 0
      if (open) {
        p = index(s, "}}")
        if (p == 0) return " " s
        out = " " substr(s, 1, p - 1); s = substr(s, p + 2); open = 0
      } else {
        t = trim(s); sub(/^-[ \t]+/, "", t)
        if (t ~ /^if[ \t]*:/ && index(t, "${{") == 0) { sub(/^if[ \t]*:/, "", t); iflast = 1; return t }
      }
      while ((p = index(s, "${{")) > 0) {
        s = substr(s, p + 3); p = index(s, "}}")
        if (p == 0) { out = out " " s; open = 1; break }
        out = out " " substr(s, 1, p - 1); s = substr(s, p + 2)
      }
      return out
    }
    # scan <line> <job> <lim> <inblock>: reads the line'"'"'s references. When an
    # expression stays open, or a plain if: value may go on, the lines deeper
    # than lim (the key'"'"'s column, or the block scalar'"'"'s) carry it on.
    function scan(s, job, lim, inblock,   was) {
      was = open
      s = exprs(s)
      if (open && !was) { olim = lim; ojob = job }
      if (iflast && !inblock && s !~ /^[ \t]*[|>]/) { ifc = 1; olim = lim; ojob = job }
      if (s != "") { refs(s, job); dynamic(s, job) }
    }
    # col <line>: the column of its key, after any "- ".
    function col(s,   t) { t = s; sub(/^[ \t]*(-[ \t]+)*/, "", t); return length(s) - length(t) }
    function refs(s, job,   m, kind, name) {
      s = " " s
      while (match(s, /[^A-Za-z0-9_.](secrets|vars)[ ]*(\.[A-Za-z_][A-Za-z0-9_]*|\[[ ]*["\047][^"\047]+["\047][ ]*\])/)) {
        m = substr(s, RSTART + 1, RLENGTH - 1)
        s = substr(s, RSTART + RLENGTH - 1)
        kind = m; sub(/[^a-z].*/, "", kind)
        name = m; sub(/^(secrets|vars)[ ]*/, "", name)
        gsub(/\[/, "", name); gsub(/\]/, "", name); gsub(/[."\047 ]/, "", name)
        print "R\t" job "\t" kind "\t" name
      }
    }
    function dynamic(s, job) {
      if (s ~ /(^|[^A-Za-z0-9_.])(secrets|vars)[ ]*\[[ ]*[^"\047 ]/ || s ~ /\([ ]*(secrets|vars)[ ]*\)/)
        print "Q\t" job "\treads " (s ~ /secrets/ ? "secrets" : "variables") " by a name worked out at run time"
    }
    BEGIN { top = ""; oi = -1; ji = -1; ev = ""; job = ""; jpi = -1; inenv = 0; insec = 0; bi = -1; bif = 0; bjif = 0; open = 0; ifc = 0 }
    {
      line = $0
      sub(/\r$/, "", line)
      # A block scalar (run: |) is text to the end of its deeper lines: a #
      # there is no comment, and no line of it is a key.
      if (bi >= 0) {
        if (line ~ /^[ \t]*$/) next
        if (ind(line) > bi) {
          bj = (top == "jobs" && ji >= 0 && ind(line) > ji) ? (bjif ? job ":if" : job) : ""
          if (bif) { refs(line, bj); dynamic(line, bj) } else scan(line, bj, bi, 1)
          next
        }
        bi = -1; open = 0
      }
      line = strip(line)
      if (line ~ /^[ \t]*$/ || line ~ /^(---|\.\.\.)/) next
      i = ind(line)
      # A plain value goes on over the lines deeper than its key: the rest of
      # an expression left open, or of an if: written without ${{ }}.
      if (open || ifc) {
        if (i > olim) {
          if (ifc) { refs(line, ojob); dynamic(line, ojob) } else scan(line, ojob, olim, 0)
          next
        }
        open = 0; ifc = 0
      }
      if (line ~ /(^[ \t]*-|:)[ \t]+[|>][-+0-9]*[ \t]*$/ || line ~ /^[ \t]*[|>][-+0-9]*[ \t]*$/) {
        # Its text is deeper than its key, which for "- run: |" sits after
        # the dash; a bare "- |" item is deeper than its dash. if: | holds an
        # expression without ${{ }}.
        t = line; sub(/^[ \t]*(-[ \t]+)*/, "", t)
        bi = (t ~ /^[|>]/) ? i : length(line) - length(t)
        bif = (key(line) == "if" && index(line, "${{") == 0); bjif = 0
      }
      if (i == 0) {
        top = key(line); v = val(line)
        if (top == "true") top = "on"
        if (top == "name") print "N\t" unq(v)
        if (top == "on" && v != "") {
          if (v ~ /^\{/) { gsub(/[{}]/, "", v); n = split(v, parts, ","); for (k = 1; k <= n; k++) if (parts[k] ~ /:/) print "T\t" key(parts[k]); else items("T", parts[k]) }
          else items("T", v)
        }
        scan(line, "", 0, 0)
        next
      }
      if (top == "on") {
        if (oi < 0) oi = i
        if (i == oi) {
          ev = key(line); print "T\t" ev; pkey = ""
        } else if (i > oi && ev == "push") {
          t = trim(line)
          if (t ~ /^- /) {
            if (pkey != "") { sub(/^- */, "", t); print pkey "\t" unq(t) }
          } else {
            k = key(t); pkey = ""
            if (k == "branches") pkey = "B"
            else if (k == "branches-ignore") pkey = "I"
            else if (k == "tags" || k == "tags-ignore") pkey = "G"
            if (pkey == "G") print "G\t*"
            else if (pkey != "") items(pkey, val(t))
          }
        }
      } else if (top == "jobs") {
        if (ji < 0) ji = i
        if (i == ji) {
          job = key(line); jpi = -1; inenv = 0; print "J\t" job
          # A job written on one line ({runs-on: ..., steps: [...]}) keeps
          # its references on this line.
          scan(line, job, ji, 0)
          next
        }
        if (i > ji && job != "") {
          if (jpi < 0) jpi = i
          if (i == jpi) {
            inenv = 0; insec = 0; spi = -1; k = key(line); v = val(line)
            if (k == "environment") {
              if (v ~ /^\{/) { if (match(v, /name[ ]*:[ ]*[^,}]+/)) { v = substr(v, RSTART, RLENGTH); sub(/^name[ ]*:/, "", v); print "E\t" job "\t" unq(v) } }
              else if (v != "") print "E\t" job "\t" unq(v)
              else inenv = 1
            } else if (k == "uses") print "U\t" job "\t" unq(v)
            else if (k == "secrets") {
              if (unq(v) == "inherit") print "H\t" job
              else if (v ~ /^\{/) {
                # secrets: { A: ..., B: ... }: each key is a name it passes.
                v = substr(v, 2); sub(/\}[ \t]*$/, "", v)
                n = split(v, parts, ",")
                for (k = 1; k <= n; k++) if (parts[k] ~ /:/) print "P\t" job "\t" key(parts[k])
              } else if (v == "") insec = 1
            }
          } else if (inenv && i > jpi && key(line) == "name") {
            print "E\t" job "\t" unq(val(line))
          } else if (insec && i > jpi) {
            if (spi < 0) spi = i
            if (i == spi) print "P\t" job "\t" key(line)
          }
        }
      }
      # GitHub reads the if: of a job before the job takes its environment,
      # so its references count for the repository (job:if).
      j = (top == "jobs" && i > ji) ? job : ""
      if (j != "" && i == jpi && key(line) == "if") { j = job ":if"; if (bi >= 0) bjif = 1 }
      scan(line, j, col(line), 0)
    }
  ' "$1"
}

# field <records> <code> [n]: the nth field (default 2) of each record of a code.
field() { printf '%s\n' "$1" | awk -F'\t' -v c="$2" -v n="${3:-2}" '$1 == c { print $n }'; }

# main_reason <records> <file>: why the workflow runs on main, or nothing.
main_reason() {
  local recs=$1 file=$2 events ev why="" pat on name branches ignores
  events=$(field "$recs" T)
  while IFS= read -r ev; do
    case "$ev" in
      push)
        branches=$(field "$recs" B)
        ignores=$(field "$recs" I)
        on=0
        if [ -z "$branches" ] && [ -z "$ignores" ]; then
          # tags alone run the workflow on tag pushes only.
          if [ -z "$(field "$recs" G)" ]; then on=1; fi
        elif [ -n "$branches" ]; then
          while IFS= read -r pat; do
            [ -n "$pat" ] || continue
            case "$pat" in
              !*) # shellcheck disable=SC2254 # the pattern is a glob on purpose
                  case "$BRANCH" in ${pat#!}) on=0 ;; esac ;;
              *) # shellcheck disable=SC2254
                 case "$BRANCH" in $pat) on=1 ;; esac ;;
            esac
          done <<EOF
$branches
EOF
        else
          on=1
          while IFS= read -r pat; do
            # shellcheck disable=SC2254
            [ -n "$pat" ] && case "$BRANCH" in $pat) on=0 ;; esac
          done <<EOF
$ignores
EOF
        fi
        if [ "$on" = 1 ]; then why="$why, push to $BRANCH"
        elif [ -n "$(field "$recs" G)" ]; then why="$why, push of a tag"; fi
        ;;
      workflow_run|schedule|release|deployment|deployment_status|repository_dispatch)
        why="$why, $ev" ;;
      workflow_dispatch)
        name="$(field "$recs" N) $(basename "$file")"
        if [ -n "$(field "$recs" E)" ] || printf '%s\n' "$name" | grep -Eiq 'deploy|release|publish|upload|ship|distribut|testflight|store|prod'; then
          why="$why, workflow_dispatch"
        fi ;;
    esac
  done <<EOF
$events
EOF
  printf '%s' "${why#, }"
}

# add_refs <records> <job> <scope> <where> <with-secrets> <passed>: appends
# the job's references (the top level's for job "") to $TMP/req as kind,
# scope, NAME, where and only, and the ones it can't read by name to
# $TMP/ask. Without the caller's secrets, a job still reads its environment's
# own: a secret the caller doesn't pass by name (passed, space-separated) is
# needed there, with only 1, since no repository or organization secret
# reaches it.
add_refs() {
  local recs=$1 job=$2 scope=$3 where=$4 with_secrets=$5 passed=$6 kind name text only
  printf '%s\n' "$recs" | awk -F'\t' -v j="$job" '$1 == "R" && $2 == j { print $3 "\t" $4 }' |
    while IFS="$TAB" read -r kind name; do
      [ -n "$name" ] || continue
      name=$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')
      [ "$kind:$name" != secrets:GITHUB_TOKEN ] || continue
      only=0
      if [ "$kind" = secrets ] && [ "$with_secrets" != 1 ]; then
        [ "$scope" != - ] || continue
        case " $passed " in *" $name "*) continue ;; esac
        only=1
      fi
      printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$scope" "$name" "$where" "$only"
    done >> "$TMP/req"
  printf '%s\n' "$recs" | awk -F'\t' -v j="$job" '$1 == "Q" && $2 == j { print $3 }' | sort -u |
    while IFS= read -r text; do printf '%s %s\n' "$where" "$text"; done >> "$TMP/ask"
}

# collect <file> <label> <with-secrets> <depth> [passed]: appends what the
# workflow needs to $TMP/req and $TMP/ask (add_refs). The scope is "-" for
# the repository, otherwise the environment the job names. passed names the
# secrets its caller passes by name when it doesn't pass them all.
collect() {
  local file=$1 label=$2 with_secrets=$3 depth=$4 passed=${5:-} recs jobs job env where uses callee inherit give
  recs=$(parse "$file")
  # The workflow's top-level references (env:, run-name:) count for the
  # repository: no environment's secrets reach them.
  add_refs "$recs" "" - "$label" "$with_secrets" "$passed"
  jobs=$(field "$recs" J)
  while IFS= read -r job; do
    [ -n "$job" ] || continue
    env=$(printf '%s\n' "$recs" | awk -F'\t' -v j="$job" '$1 == "E" && $2 == j { e = $3 } END { print e }')
    [ -n "$env" ] || env=-
    where="$label: $job"
    add_refs "$recs" "$job" "$env" "$where" "$with_secrets" "$passed"
    # The job's own if: is read before the job takes its environment: only
    # the repository's and organization's names reach it.
    add_refs "$recs" "$job:if" - "$where" "$with_secrets" "$passed"
    case "$env" in
      *\$\{\{*) printf '%s picks its environment at run time (%s)\n' "$where" "$env" >> "$TMP/ask" ;;
    esac
    uses=$(printf '%s\n' "$recs" | awk -F'\t' -v j="$job" '$1 == "U" && $2 == j { print $3; exit }')
    [ -n "$uses" ] || continue
    inherit=0
    [ -z "$(printf '%s\n' "$recs" | awk -F'\t' -v j="$job" '$1 == "H" && $2 == j')" ] || inherit=1
    # The names it passes one by one, plus, when it passes on all it has but
    # wasn't given all, the ones its own caller passed.
    give=$(printf '%s\n' "$recs" | awk -F'\t' -v j="$job" '$1 == "P" && $2 == j { printf " %s", toupper($3) }')
    if [ "$with_secrets" != 1 ]; then
      [ "$inherit" = 0 ] || give="$give $passed"
      inherit=0
    fi
    case "$uses" in
      ./*)
        callee="$DIR/${uses#./}"
        callee=${callee%@*}
        if [ ! -f "$callee" ]; then
          printf "%s calls %s, which isn't in this checkout\n" "$where" "$uses" >> "$TMP/ask"
        elif [ "$depth" -lt 4 ]; then
          collect "$callee" "$where > $(basename "$callee")" "$inherit" $((depth + 1)) "$give"
        fi ;;
      *)
        if [ "$inherit" = 1 ]; then
          printf "%s passes every secret to %s, which can't be read here: which names does it need?\n" "$where" "$uses" >> "$TMP/ask"
        fi ;;
    esac
  done <<EOF
$jobs
EOF
}

# --- which workflows --------------------------------------------------------

if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || die "can't tell which repo; pass --repo owner/repo"
fi
if [ -z "$BRANCH" ]; then
  BRANCH=$(git -C "$DIR" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null) && BRANCH=${BRANCH#origin/}
  [ -n "$BRANCH" ] || BRANCH=$(gh api "repos/$REPO" --jq .default_branch 2>/dev/null) || BRANCH=""
  [ -n "$BRANCH" ] || BRANCH=main
fi

FILES=""
if [ -n "$WORKFLOWS" ]; then
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    case "$w" in /*) f=$w ;; *) f="$DIR/${w#./}" ;; esac
    [ -f "$f" ] || die "no workflow file $w"
    FILES="$FILES${FILES:+$NL}$f"
  done <<EOF
$WORKFLOWS
EOF
else
  for f in "$DIR"/.github/workflows/*.yml "$DIR"/.github/workflows/*.yaml; do
    [ -f "$f" ] && FILES="$FILES${FILES:+$NL}$f"
  done
fi

: > "$TMP/req"
: > "$TMP/ask"
CHECKED=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  rel=${f#"$DIR"/}
  recs=$(parse "$f")
  why=$(main_reason "$recs" "$f")
  if [ -z "$why" ]; then
    if [ "$(field "$recs" T | sort -u)" = workflow_call ]; then
      echo "skipped: $rel (only other workflows call it: read through the ones that run on $BRANCH)"
    elif [ -n "$WORKFLOWS" ]; then
      why="named with --workflow"
    else
      echo "skipped: $rel (doesn't run on $BRANCH outside a pull request)"
    fi
  fi
  [ -n "$why" ] || continue
  echo "checked: $rel ($why)"
  CHECKED=$((CHECKED + 1))
  collect "$f" "$(basename "$f")" 1 0
done <<EOF
$FILES
EOF

if [ "$CHECKED" = 0 ]; then
  echo "no workflow here runs on $BRANCH outside a pull request: nothing to check"
  exit 0
fi

# --- what the repo host has -------------------------------------------------

PERMS='A fine-grained token needs "Secrets: Read", "Variables: Read" and "Environments: Read" on the repo, a GitHub App the same read permissions, and a classic token the repo scope with write access to the repo.'

# names <endpoint> <array> <prefix>: every name the list holds, upper case,
# each after the prefix, one a line. Exit 1, with the error in $TMP/err, when
# the read fails.
names() {
  gh api --paginate "$1" --jq ".$2[].name" 2>"$TMP/err" | tr '[:lower:]' '[:upper:]' |
    awk -v p="$3" '{ print p $0 }'
  return "${PIPESTATUS[0]}"
}
plural() { if [ "$1" = secrets ]; then echo secrets; else echo variables; fi; }
needs() { awk -F'\t' -v k="$1" '$1 == k { found = 1 } END { exit !found }' "$TMP/req"; }

NOTES=""
: > "$TMP/have-repo"
: > "$TMP/have-env"
for kind in secrets vars; do
  needs "$kind" || continue
  a=$(plural "$kind")
  if ! names "repos/$REPO/actions/$a?per_page=30" "$a" "$kind$TAB" >> "$TMP/have-repo"; then
    die "can't read the names of $REPO's $a: $(tr '\n' ' ' < "$TMP/err")
$PERMS"
  fi
  # The organization's, where it shares them with the repo. A repo with no
  # organization answers 404; any other failure leaves them out, with a note.
  if ! names "repos/$REPO/actions/organization-$a?per_page=30" "$a" "$kind$TAB" >> "$TMP/have-repo"; then
    grep -q 'HTTP 404' "$TMP/err" || NOTES="$NOTES  couldn't read the organization $a shared with $REPO, so a name set only there shows as missing$NL"
  fi
done

ENVS=$(awk -F'\t' '$2 != "-" && index($2, "${{") == 0 { print $2 }' "$TMP/req" | sort -u)
while IFS= read -r env; do
  [ -n "$env" ] || continue
  enc=$(jq -rn --arg v "$env" '$v | @uri')
  for kind in secrets vars; do
    needs "$kind" || continue
    a=$(plural "$kind")
    if ! names "repos/$REPO/environments/$enc/$a?per_page=30" "$a" "$kind$TAB$env$TAB" >> "$TMP/have-env"; then
      grep -q 'HTTP 404' "$TMP/err" || die "can't read the names of the $a of $REPO's environment \"$env\": $(tr '\n' ' ' < "$TMP/err")
$PERMS"
      case "$NOTES" in *"environment \"$env\" doesn't exist"*) ;; *)
        NOTES="$NOTES  environment \"$env\" doesn't exist yet: GitHub makes it, empty, on the first run that names it$NL" ;;
      esac
    fi
  done
done <<EOF
$ENVS
EOF

# --- what's missing ---------------------------------------------------------

# Each reference whose name isn't set where its job can read it, grouped by
# where it must be set. A name the repository lacks is listed there once,
# with every job that needs it, since setting it there serves every job.
# A secret only an environment's own list can serve (only 1) is listed under
# that environment, with every job there that needs it. An environment picked
# at run time can't be read, so its names become questions.
awk -F'\t' -v hr="$TMP/have-repo" -v he="$TMP/have-env" -v ask="$TMP/ask" -v out="$TMP/count" '
  function add(g, n, w) {
    if (!((g, n) in where)) { where[g, n] = w; list[g] = list[g] (list[g] == "" ? "" : "\n") n }
    else if (index(", " where[g, n] ", ", ", " w ", ") == 0) where[g, n] = where[g, n] ", " w
  }
  function group(g, heading,   n, items, i) {
    if (list[g] == "") return
    print heading
    n = split(list[g], items, "\n")
    for (i = 1; i <= n; i++) { print "  " items[i] " (" where[g, items[i]] ")"; count++ }
  }
  function word(k) { return k == "secrets" ? "secrets" : "variables" }
  BEGIN { while ((getline l < hr) > 0) repo[l] = 1; while ((getline l < he) > 0) envh[l] = 1 }
  {
    if ($5 != 1 && (($1 "\t" $3) in repo)) next
    if ($2 != "-" && (($1 "\t" $2 "\t" $3) in envh)) next
    row[++rows] = $0
    if ($2 == "-") inrepo[$1, $3] = 1
    else {
      if (!($2 in seen)) { seen[$2] = 1; envs[++nenv] = $2 }
      if ($5 == 1) inenvonly[$1, $2, $3] = 1
    }
  }
  END {
    for (r = 1; r <= rows; r++) {
      split(row[r], f, "\t")
      if (f[5] == 1 || (f[1], f[2], f[3]) in inenvonly) add("O\t" f[1] "\t" f[2], f[3], f[4])
      else if ((f[1], f[3]) in inrepo) add("R\t" f[1], f[3], f[4])
      else add("E\t" f[1] "\t" f[2], f[3], f[4])
    }
    count = 0
    group("R\tsecrets", "missing repository secrets:")
    group("R\tvars", "missing repository variables:")
    for (e = 1; e <= nenv; e++) for (k = 1; k <= 3; k++) {
      kind = (k == 3 ? "vars" : "secrets"); g = (k == 2 ? "O" : "E") "\t" kind "\t" envs[e]
      if (index(envs[e], "${{") == 0) {
        if (k == 2) group(g, "missing secrets of environment \"" envs[e] "\" (only there: a called workflow\047s job given no inherited secrets reads that environment\047s alone):")
        else group(g, "missing " word(kind) " of environment \"" envs[e] "\" (or the repository\047s):")
      } else if (list[g] != "") {
        l = list[g]; gsub(/\n/, ", ", l)
        if (k == 2) print "are these secrets set in every environment " envs[e] " can pick: " l "?" >> ask
        else print "are these " word(kind) " set in every environment " envs[e] " can pick, or in the repository: " l "?" >> ask
      }
    }
    print count > out
  }
' "$TMP/req"
COUNT=$(cat "$TMP/count")

if [ -s "$TMP/ask" ] || [ -n "$NOTES" ]; then
  echo "check by hand:"
  sort -u "$TMP/ask" | sed 's/^/  /'
  printf '%s' "$NOTES"
fi
if [ "$COUNT" = 0 ]; then
  echo "nothing missing: every secret and variable these workflows name is set (names only; values weren't read)"
  exit 0
fi
echo "$COUNT missing: set each where its heading says, then run this again (names only; values weren't read)"
exit 1
