#!/usr/bin/env bash
# Tests for the engineering plugin's optional CI checks, with stub Apple tools
# and a stub gh, and for the session-start pointer its hooks and Cursor rule
# give every session. Usage: plugins/engineering/tests/run.sh. Needs git and jq;
# runs the review gate's tests too when node is installed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
CHECKS="$HERE/../checks"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAILS=0
expect() { # expect <name> <want exit> <command...>
  local name=$1 want=$2 got
  shift 2
  "$@" >"$WORK/out" 2>&1
  got=$?
  if [ "$got" = "$want" ]; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
    echo "FAIL: $name (want exit $want, got $got)"
    sed 's/^/    /' "$WORK/out"
  fi
}

expect_out() { # expect_out <name> <text the last run printed>
  if grep -Fq -- "$2" "$WORK/out"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: $1 (no \"$2\")"; sed 's/^/    /' "$WORK/out"; fi
}

starter="$WORK/new repo"
mkdir "$starter"
expect "install starter" 0 "$HERE/../start-repo.sh" "$starter"
expect "refuse existing .github" 1 "$HERE/../start-repo.sh" "$starter"
ci="$starter/.github/workflows/ci.yml"
expect "pinned workflows" 1 grep -r '<commit sha>' "$starter/.github/workflows"
expect "only Actions updates" 1 grep "package-ecosystem: npm" "$starter/.github/dependabot.yml"
expect "the Dependabot config ends at its last entry" 0 sh -c "[ -n \"\$(tail -n 1 '$starter/.github/dependabot.yml')\" ]"
expect "one Dependabot entry" 0 test "$(grep -c 'package-ecosystem:' "$starter/.github/dependabot.yml")" = 1
# start-repo.sh rewrites the template's sentence about the npm example with sed.
# If the template's wording changes, the sed no longer matches and leaves a
# broken sentence about an example that isn't there.
expect "Dependabot comment rewritten" 0 grep -Fx '# per package manager the repo uses.' "$starter/.github/dependabot.yml"
expect "no example left in Dependabot config" 1 grep -i 'example' "$starter/.github/dependabot.yml"
expect "aggregate needs the changes job and the target jobs" 0 grep -F 'needs: [changes, target]' "$ci"
expect "starter names no platform" 1 grep -Ew 'backend|server|ios|web' "$ci" "$starter/.github/labeler.yml" "$starter/.github/targets.json"
expect "starter's script is executable" 0 test -x "$starter/.github/scripts/affected.sh"

# Who owns which file (.github/kstack.json), and the check that holds a repo to
# it. Each case starts from the starter as installed and committed.
KC=.github/scripts/kstack-check.sh
own="$WORK/own repo"
fresh() {
  rm -rf "$own"
  cp -R "$starter" "$own"
  git -C "$own" init -q -b main
  git -C "$own" add -A
}
kc() { (cd "$own" && "$KC"); }
relock() { jq "$1" "$own/.github/kstack.json" >"$WORK/lock" && mv "$WORK/lock" "$own/.github/kstack.json"; }
expect "every starter file is in one list" 0 jq -e -s '
  (.[0].managed | keys) == (.[1].managed | keys) and .[0].owned == (.[1].owned | keys)
  and .[0].versions.engineering == .[2].version' "$starter/.github/kstack.json" "$HERE/../templates/starter.json" "$HERE/../plugin.json"
listed=$(jq -r '(.managed | keys[]), .owned[], ".github/kstack.json"' "$starter/.github/kstack.json" | sort)
expect "and no other file is installed" 0 test "$listed" = "$(cd "$starter" && find . -type f | sed 's#^\./##' | sort)"
expect "each managed file is its template, unchanged" 0 sh -c "cd '$starter' && jq -r '.managed | to_entries[] | \"\(.key) \(.value.source)\"' .github/kstack.json | while read -r f t; do cmp \"\$f\" '$HERE/../../../'\"\$t\" || exit 1; done"
expect "the starter's AGENTS.md line is the README's" 0 grep -Fxqe "$(grep '^- Engineering rules:' "$HERE/../README.md")" "$starter/AGENTS.md"
fresh
expect "the starter passes its own check" 0 kc
expect_out "it says which version it has" "ok: kstack's files are as installed (engineering $(jq -r .version "$HERE/../plugin.json"))"
sed -i.bak -E 's/@[0-9a-f]{40} # v[0-9.]+/@0123456789012345678901234567890123456789 # v99.0.0/' "$own/.github/workflows/ci.yml" && rm "$own/.github/workflows/ci.yml.bak"
expect "a moved action pin isn't an edit" 0 kc
awk '{ printf "%s\r\n", $0 }' "$starter/.github/release.yml" >"$own/.github/release.yml"
expect "nor is a CRLF checkout" 0 kc
echo '# more' >>"$own/.github/workflows/ci.yml"
expect "an edit to a managed file" 1 kc
expect_out "names the file" "failed: .github/workflows/ci.yml was edited here, and kstack owns it"
relock 'del(.managed[".github/workflows/ci.yml"])'
expect "a copy from kstack in neither list" 1 kc
expect_out "names the unlisted copy" "failed: .github/workflows/ci.yml names kstack as its source"
relock '.owned += [".github/workflows/ci.yml"]'
expect "an edit to a file the repo took over" 0 kc
rm "$own/.github/scripts/review-gate.cjs"
expect "a managed file that is gone" 1 kc
expect_out "names the missing file" "failed: .github/scripts/review-gate.cjs is missing"
for change in '.managed = []' '.["numbered-records"] = "8"' '.owned = [1]' '.owned += [".github/release.yml"]' '.versions = {}' '.more = 1' '.managed["../x"] = {source: "a", hash: ("0" * 40)}' '.managed[".github/release.yml"].hash = "x"'; do
  fresh
  relock "$change"
  expect "a wrong kstack.json: $change" 1 kc
done
fresh
echo '{' >"$own/.github/kstack.json"
expect "a kstack.json that isn't JSON" 2 kc
rm "$own/.github/kstack.json"
expect "no kstack.json" 2 kc

fresh
mkdir "$own/src"
echo x >"$own/src/a.go"
expect "code with no target" 1 kc
expect_out "names the folder" "  src/ (1 file)"
cat >"$own/.github/targets.json" <<'MAP_EOF'
{"targets": [{"name": "app", "paths": ["src/"], "runs-on": "ubuntu-latest", "test": "true", "dead-code": "true"}]}
MAP_EOF
expect "labels behind the map" 1 kc
expect_out "names the command" "affected.sh --labeler > .github/labeler.yml"
(cd "$own" && .github/scripts/affected.sh --labeler >.github/labeler.yml)
expect "the template's README with a target" 1 kc
expect_out "names the README" "failed: README.md is still the template's"
echo '# App' >"$own/README.md"
expect "a repo with its first target" 0 kc
mkdir -p "$own/docs/decisions"
touch "$own/docs/decisions/README.md" "$own/docs/decisions/2026-12-27-one-database.md"
expect "a decision record named by date and title" 0 kc
for name in 0001-one-database 2026-13-01-one-database 2026-12-27 2026-12-27-One_database; do
  touch "$own/docs/decisions/$name.md"
  expect "a decision record named $name" 1 kc
  rm "$own/docs/decisions/$name.md"
done
touch "$own/src/pnpm-lock.yaml"
expect "a lockfile Dependabot doesn't update" 1 kc
expect_out "names the entry" "src/pnpm-lock.yaml needs a package-ecosystem: npm entry"
printf '  - package-ecosystem: "npm" # the site\n    directory: /src\n' >>"$own/.github/dependabot.yml"
expect "a lockfile with its entry" 0 kc
expect_out "and what that shows" "ok: Dependabot has an entry for each package manager with a lockfile"
mkdir -p "$own/design/x"
touch "$own/design/x/Cargo.lock"
expect "a lockfile of another package manager" 1 kc
jq '.ignored = ["design/"]' "$own/.github/targets.json" >"$WORK/map.json" && mv "$WORK/map.json" "$own/.github/targets.json"
expect "a lockfile in an ignored folder" 0 kc
jq '.ignored = ["*x/Cargo.lock"]' "$own/.github/targets.json" >"$WORK/map.json" && mv "$WORK/map.json" "$own/.github/targets.json"
expect "or under an ignored suffix" 0 kc
touch "$own/src/go.sum" "$own/renovate.json"
expect "a repo that uses Renovate" 0 kc
expect_out "says so" "ok: Renovate updates the dependencies (renovate.json)"
rm -r "$own/src/go.sum" "$own/renovate.json" "$own/design"
echo '# AGENTS' >"$own/AGENTS.md"
expect "no engineering rules line" 1 kc
expect "a wrong argument" 2 sh -c "cd '$own' && $KC --all"

# A repo with its own README and AGENTS.md keeps them.
mkdir "$WORK/kept"
echo '# Mine' >"$WORK/kept/README.md"
ln -s nowhere "$WORK/kept/AGENTS.md"
mkdir -p "$WORK/kept/docs/decisions" && touch "$WORK/kept/docs/decisions/0007-2fa-login.md" "$WORK/kept/docs/decisions/0008-a.md" "$WORK/kept/docs/decisions/0012-One.md" "$WORK/kept/docs/decisions/2026-12-15_x.md"
expect "install beside a README" 0 "$HERE/../start-repo.sh" "$WORK/kept"
rm "$WORK/kept/docs/decisions/2026-12-15_x.md"
(cd "$WORK/kept" && git init -q && git add -A)
kept() { (cd "$WORK/kept" && "$KC"); }
kept >"$WORK/out" 2>&1
expect_out "a numbered record it had is fine" "ok: decision records are named by date and title"
touch "$WORK/kept/docs/decisions/0013-new.md"
expect "a date written another way isn't a number" 0 jq -e '."numbered-records" == 12' "$WORK/kept/.github/kstack.json"
expect "a new numbered one isn't" 1 kept
expect_out "and is named" "failed: docs/decisions/0013-new.md isn't named"
expect "the README is kept" 0 grep -qx '# Mine' "$WORK/kept/README.md"
expect "a dangling AGENTS.md isn't written through" 1 test -e "$WORK/kept/nowhere"

# The kstack command: each case starts from a repo an older version made.
KS="$HERE/../kstack"
kv=$(jq -r .version "$HERE/../plugin.json")
ks() { (cd "$own" && "$KS" "$@"); }
ks_commit() { git -C "$own" add -A && git -C "$own" -c user.name=t -c user.email=t@example.com commit -qm x; }
hash_in_own() { (cd "$own" && "$KC" --hash "$1"); }
old_repo() { # a repo at 0.9.0: ci.yml differed, release.yml didn't exist yet, old.sh was dropped since
  fresh
  echo '# older' >>"$own/.github/workflows/ci.yml"
  sed -i.bak -E 's/(actions\/checkout)@[0-9a-f]{40} # v[0-9.]+/\1@0123456789012345678901234567890123456789 # v99.0.0/' "$own/.github/workflows/ci.yml" && rm "$own/.github/workflows/ci.yml.bak"
  echo '# old' >"$own/.github/old.sh"
  rm "$own/.github/release.yml"
  jq --arg ci "$(hash_in_own .github/workflows/ci.yml)" --arg old "$(hash_in_own .github/old.sh)" '
    .versions.engineering = "0.9.0" | .managed[".github/workflows/ci.yml"].hash = $ci
    | .managed[".github/old.sh"] = {source: "plugins/engineering/templates/old.sh", hash: $old} | del(.managed[".github/release.yml"])' \
    "$own/.github/kstack.json" >"$WORK/lock" && mv "$WORK/lock" "$own/.github/kstack.json"
  ks_commit
}
unchanged() { git -C "$own" diff --quiet HEAD && [ -z "$(git -C "$own" status --porcelain)" ]; }
jq -S . "$starter/.github/kstack.json" >"$WORK/starter.lock"
fresh
ks_commit
expect "kstack version" 0 "$KS" version
expect_out "is the plugin's" "engineering $kv"
expect "kstack check" 0 ks check
expect "nothing to update" 0 ks update
expect_out "says so" "ok: up to date (engineering $kv)"
expect "nor to --check" 0 ks update --check
old_repo
expect "a repo behind, checked" 1 ks update --check
expect_out "names both versions" "failed: engineering 0.9.0 here, and $kv is out"
expect "and left alone" 0 unchanged
mkdir "$own/sub"
expect "updated, from a subfolder" 0 sh -c "cd '$own/sub' && '$KS' update"
rmdir "$own/sub"
expect_out "a changed file" "updated: .github/workflows/ci.yml"
expect_out "a new one" "added: .github/release.yml"
expect_out "a dropped one" "removed: .github/old.sh"
expect_out "and the check at the end" "ok: kstack's files are as installed (engineering $kv)"
expect "it is now the starter's list" 0 sh -c "jq -S . '$own/.github/kstack.json' | cmp -s - '$WORK/starter.lock'"
expect "with the repo's newer pin" 0 grep -q 'uses: actions/checkout@0123456789012345678901234567890123456789 # v99.0.0' "$own/.github/workflows/ci.yml"
expect "and nothing else of the old file" 1 grep -q '# older' "$own/.github/workflows/ci.yml"
expect "the dropped file is gone" 1 test -e "$own/.github/old.sh"
ks_commit
expect "a second update does nothing" 0 ks update
expect "and leaves it alone" 0 unchanged
old_repo
echo '# mine' >>"$own/.github/scripts/affected.sh"
expect "uncommitted changes" 2 ks update
ks_commit
expect "an edited managed file stops it" 1 ks update
expect_out "names the file" "failed: .github/scripts/affected.sh was edited here"
expect "before it changes anything" 0 unchanged
relock 'del(.managed[".github/scripts/affected.sh"]) | .owned += [".github/scripts/affected.sh"]'
echo '# my notes' >"$own/.github/release.yml"
ks_commit
expect "once it is the repo's" 0 ks update
expect_out "it is kept" "kept: .github/scripts/affected.sh (yours)"
expect_out "so is a file of the repo's that kstack now has too" "kept: .github/release.yml (yours"
expect "with the edit" 0 grep -qx '# mine' "$own/.github/scripts/affected.sh"
expect "unchanged" 0 grep -qx '# my notes' "$own/.github/release.yml"
expect "and listed" 0 jq -e '.owned | index(".github/release.yml")' "$own/.github/kstack.json"
# Nothing is written through a symlink.
mkdir "$WORK/outside"
old_repo
mv "$own/.github/workflows/ci.yml" "$WORK/outside/shared.yml"
ln -s "$WORK/outside/shared.yml" "$own/.github/workflows/ci.yml"
ks_commit
before=$(git hash-object "$WORK/outside/shared.yml")
expect "a managed file that is a link" 2 ks update
expect_out "is named" ".github/workflows/ci.yml is a symlink or under one"
expect "and what it points at is left alone" 0 test "$before" = "$(git hash-object "$WORK/outside/shared.yml")"
old_repo
mv "$own/.github" "$WORK/outside/dot-github"
ln -s "$WORK/outside/dot-github" "$own/.github"
ks_commit
expect "a folder that is a link" 2 ks update
expect "gets no new file" 1 test -e "$WORK/outside/dot-github/release.yml"
expect "and loses none" 0 test -f "$WORK/outside/dot-github/old.sh"
# Nor with a list kstack-check.sh refuses.
for change in '.managed["docs/x.md"] = "oops"' '.owned += [".github/old.sh"]' '.managed[".git/config"] = {source: "a", hash: ("0" * 40)}' '.managed[".github//targets.json"] = {source: "a", hash: ("0" * 40)}'; do
  old_repo
  echo '# mine' >>"$own/.github/scripts/affected.sh"
  relock "$change"
  ks_commit
  expect "a wrong list stops an update: $change" 2 ks update
  expect "before it changes anything: $change" 0 unchanged
done
# A write that fails isn't recorded as done.
old_repo
mkdir "$WORK/failing"
cat >"$WORK/failing/cp" <<'STUB'
#!/bin/sh
case "$1" in */new/.github/release.yml) exit 1 ;; esac
exec /bin/cp "$@"
STUB
cat >"$WORK/failing/rm" <<'STUB'
#!/bin/sh
[ "$1" != .github/old.sh ] || exit 1
exec /bin/rm "$@"
STUB
chmod +x "$WORK/failing/cp" "$WORK/failing/rm"
expect "a file it can't write" 2 sh -c "cd '$own' && PATH='$WORK/failing:$PATH' '$KS' update"
expect_out "names it" "couldn't add .github/release.yml. Undo what was written with:"
expect "the version isn't recorded" 0 jq -e '.versions.engineering == "0.9.0"' "$own/.github/kstack.json"
rm "$WORK/failing/cp"
expect "one it can't remove, after others were written" 2 sh -c "cd '$own' && PATH='$WORK/failing:$PATH' '$KS' update"
undo=$(sed -n 's/^  \(cd .*\)/\1/p' "$WORK/out")
echo 'my notes' >"$own/notes.txt"
expect "leaves the version too" 0 jq -e '.versions.engineering == "0.9.0"' "$own/.github/kstack.json"
expect "and the next run refuses" 2 ks update
expect "the printed command undoes it" 0 bash -c "${undo:-false}"
expect "and nothing of the person's" 0 grep -qx 'my notes' "$own/notes.txt"
rm "$own/notes.txt"
expect "all of it" 0 unchanged
echo 'my notes' >"$own/notes.txt"
git -C "$own" config status.showUntrackedFiles no
expect "an untracked file git is told not to show" 2 ks update
old_repo
relock 'del(.managed[".github/scripts/affected.sh"]) | .owned += [".github/scripts/affected.sh"]'
sed '/^# Source: /d' "$own/.github/scripts/affected.sh" >"$own/.github/mine.sh" && chmod +x "$own/.github/mine.sh"
rm "$own/.github/scripts/affected.sh" && ln -s ../mine.sh "$own/.github/scripts/affected.sh"
ks_commit
expect "a link the repo owns is no reason to stop" 0 ks update
expect "and is left alone" 0 test -L "$own/.github/scripts/affected.sh"
old_repo
relock ".managed[\".github/other.sh\"] = {source: \"plugins/other/a.sh\", hash: \"$(hash_in_own .github/old.sh)\"} | .managed[\"AGENTS.md\"] = {source: \"plugins/engineering/a\", hash: \"$(hash_in_own AGENTS.md)\"} | .owned -= [\"AGENTS.md\"]"
cp "$own/.github/old.sh" "$own/.github/other.sh"
ks_commit
expect "another plugin's file" 0 ks update
expect_out "and one that is the repo's from this version on" "kept: AGENTS.md (yours from this version on)"
expect "are kept" 0 test -f "$own/.github/other.sh" -a -f "$own/AGENTS.md"
expect "and listed right" 0 jq -e '(.managed | has(".github/other.sh")) and (.owned | index("AGENTS.md"))' "$own/.github/kstack.json"
old_repo
relock '.managed[".github/release.yml"] = {source: "plugins/other/release.yml", hash: .managed[".github/old.sh"].hash}'
cp "$own/.github/old.sh" "$own/.github/release.yml"
ks_commit
expect "another plugin's file that the starter has too" 0 ks update
expect_out "is said to be kept" "kept: .github/release.yml (from another plugin)"
expect "and is" 0 cmp "$own/.github/release.yml" <(echo '# old')
old_repo
relock "del(.managed[\"$KC\"]) | .owned += [\"$KC\"]"
rm "$own/$KC"
ks_commit
expect "an update in a repo that dropped the check script" 2 ks update
expect_out "says so" "$KC isn't there to run"
old_repo
rm "$own/$KC"
expect "kstack check with no script to run" 2 ks check
old_repo
relock '.managed["../out.txt"] = {source: "a", hash: ("0" * 40)}'
ks_commit
echo keep >"$WORK/out.txt"
expect "a path outside the repo" 2 ks update
expect "is never removed" 0 test -f "$WORK/out.txt"
fresh
relock '.versions.engineering = "99.0.0"'
ks_commit
expect "a repo newer than the command" 2 ks update
mkdir "$WORK/bin2" && ln -s "$KS" "$WORK/bin2/kstack"
expect "through a link" 0 "$WORK/bin2/kstack" version
mkdir "$WORK/started"
expect "kstack start" 0 "$KS" start "$WORK/started"
expect "an unknown command" 2 "$KS" upgrade
expect "outside a starter repo" 2 sh -c "cd '$WORK/bin2' && ./kstack check"
printf '%s\n' '- uses: a/b@1111111111111111111111111111111111111111 # v1.10.0' '- uses: c/d@2222222222222222222222222222222222222222 # v1.2.0' >"$WORK/pins.old"
printf '%s\n' '- uses: a/b@3333333333333333333333333333333333333333 # v1.9.0' '- uses: c/d@4444444444444444444444444444444444444444 # v2.0.0 # why' '- run: x@y' >"$WORK/pins.new"
expect "each pin is the newer one" 0 sh -c "awk -f '$HERE/../newer-pins.awk' '$WORK/pins.old' '$WORK/pins.new' | tr '\n' '|' | grep -Fxq -- '- uses: a/b@1111111111111111111111111111111111111111 # v1.10.0|- uses: c/d@4444444444444444444444444444444444444444 # v2.0.0 # why|- run: x@y|'"

printf '%s\n' '- uses: a/b@1111111111111111111111111111111111111111 # v2.0.0-beta.1' '- uses: c/d@2222222222222222222222222222222222222222' >"$WORK/pins.old"
expect "a pin with no version" 0 awk -f "$HERE/../newer-pins.awk" "$WORK/pins.old" "$WORK/pins.new"
expect_out "is named when it is replaced" "pin replaced: c/d@2222222222222222222222222222222222222222, which names no version to compare"
expect_out "and a comment is kept whole" "- uses: a/b@1111111111111111111111111111111111111111 # v2.0.0-beta.1"

printf '%s\n' '- uses: a/b@5555555555555555555555555555555555555555' '- uses: a/b@1111111111111111111111111111111111111111 # v99.0.0' >"$WORK/pins.old"
expect "a newer pin after one with no version" 0 awk -f "$HERE/../newer-pins.awk" "$WORK/pins.old" "$WORK/pins.new"
expect_out "is kept" "- uses: a/b@1111111111111111111111111111111111111111 # v99.0.0"
expect_out "and the one with no version is named" "pin replaced: a/b@5555555555555555555555555555555555555555, which"

# scripts/pack-kstack.sh packs it for a release.
mkdir "$WORK/pack" "$WORK/pack2" "$WORK/unpacked"
expect "pack the command" 0 "$HERE/../../../scripts/pack-kstack.sh" "$WORK/pack"
"$HERE/../../../scripts/pack-kstack.sh" "$WORK/pack2" >/dev/null
expect "the same commit gives the same bytes" 0 sh -c "cmp '$WORK'/pack/*.tar.gz '$WORK'/pack2/*.tar.gz"
tar -xzf "$WORK"/pack/*.tar.gz -C "$WORK/unpacked"
expect "the packed command runs" 0 "$WORK/unpacked/kstack/kstack" version

# scripts/template-repo.sh holds kstack-repo-template to the starter.
TR="$HERE/../../../scripts/template-repo.sh"
tpl="$WORK/template"
commit_tpl() { git -C "$tpl" add -A && git -C "$tpl" -c user.name=t -c user.email=t@example.com commit -qm x; }
git init -q -b main "$tpl"
echo '# kstack-repo-template' >"$tpl/README.md"
echo old >"$tpl/old.txt"
commit_tpl
expect "a template that differs from the starter" 1 "$TR" --check "$tpl"
expect_out "names a file it shouldn't have" "-100644 old.txt"
expect "the starter is written to it" 0 "$TR" --write "$tpl"
expect "uncommitted changes stop another write" 2 "$TR" --write "$tpl"
commit_tpl
expect "it then matches" 0 "$TR" --check "$tpl"
expect "and passes its own check" 0 sh -c "cd '$tpl' && $KC"
sed -i.bak -E 's/@[0-9a-f]{40} # v[0-9.]+/@0123456789012345678901234567890123456789 # v99.0.0/' "$tpl/.github/workflows/ci.yml" && rm "$tpl/.github/workflows/ci.yml.bak"
jq '.versions.engineering = "0.0.1"' "$tpl/.github/kstack.json" >"$WORK/lock" && mv "$WORK/lock" "$tpl/.github/kstack.json"
commit_tpl
expect "a moved pin and an older version still match" 0 "$TR" --check "$tpl"
expect "another write" 0 "$TR" --write "$tpl"
expect "keeps the template's pin" 0 grep -q 'uses: actions/checkout@0123456789012345678901234567890123456789 # v99.0.0' "$tpl/.github/workflows/ci.yml"
commit_tpl
chmod -x "$tpl/$KC"
commit_tpl
expect "a script that lost its executable bit" 1 "$TR" --check "$tpl"
chmod +x "$tpl/$KC"
echo x >"$tpl/notes.bak"
commit_tpl
expect "an extra .bak file" 1 "$TR" --check "$tpl"
rm "$tpl/notes.bak"
printf 'hidden.txt export-ignore\n.gitattributes export-ignore\n' >"$tpl/.gitattributes"
echo x >"$tpl/hidden.txt"
commit_tpl
expect "files git archive leaves out" 1 "$TR" --check "$tpl"
rm "$tpl/.gitattributes" "$tpl/hidden.txt"
commit_tpl
expect "and it matches again" 0 "$TR" --check "$tpl"
echo more >>"$tpl/AGENTS.md"
expect "an uncommitted edit" 2 "$TR" --check "$tpl"
commit_tpl
expect "a changed file the repo would own" 1 "$TR" --check "$tpl"
echo '# Mine' >"$tpl/README.md"
commit_tpl
expect "a repo that isn't the template isn't overwritten" 2 "$TR" --write "$tpl"

sed -n '/^          echo "results:/,$p' "$ci" > "$WORK/aggregate"
expect "unaffected targets can skip" 0 env RESULTS='success skipped' bash -e "$WORK/aggregate"
expect "failed target blocks" 1 env RESULTS='success failure' bash -e "$WORK/aggregate"
expect "cancelled target blocks" 1 env RESULTS='cancelled skipped' bash -e "$WORK/aggregate"

# The target map (templates/github/scripts/affected.sh). A map whose targets
# aren't the old template's three, with a runner list, a whole path, a path two
# targets share, and ignored entries inside a target.
AFF="$HERE/../templates/github/scripts/affected.sh"
mkdir "$WORK/map"
map="$WORK/map/targets.json"
cat >"$map" <<'MAP_EOF'
{ "targets": [
    { "name": "api", "paths": ["services/api/", "schema/"], "runs-on": "ubuntu-latest",
      "test": "make -C services/api test", "dead-code": "make -C services/api dead-code" },
    { "name": "mac", "paths": ["App/", "project.yml", "schema/"], "runs-on": ["self-hosted", "macOS"],
      "test": "scripts/test-mac.sh", "dead-code": "scripts/dead-code-mac.sh" },
    { "name": "site", "paths": ["site/", "it's/"], "runs-on": "ubuntu-latest",
      "test": "npm --prefix site test", "dead-code": "npm --prefix site run dead-code" } ],
  "shared": ["toolchain/"],
  "ignored": ["design/", "*.png", "site/drafts/"] }
MAP_EOF
ALL_TARGETS="api mac site"
affected() { # affected <name> <changed paths, one per line> <targets that should run>
  local got
  got=$(printf '%b\n' "$2" | "$AFF" --map "$map" 2>/dev/null | jq -r 'map(.name) | join(" ")')
  if [ "$got" = "$3" ]; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
    echo "FAIL: affected: $1 (want \"$3\", got \"$got\")"
  fi
}
affected "nothing changed" "" ""
affected "a target's folder" "services/api/main.go" "api"
affected "a whole path in the top folder" "project.yml" "mac"
affected "a path two targets name" "schema/api.yaml" "api mac"
affected "two targets" "services/api/x.go\nsite/y.ts" "api site"
affected "a shared path" "toolchain/versions" "$ALL_TARGETS"
affected "an ignored folder" "design/logo.sketch" ""
affected "an ignored suffix inside a target" "site/public/hero.png" ""
affected "an ignored folder inside a target" "site/drafts/post.ts" ""
affected "a folder that only starts like an ignored one" "designs/x.ts" "$ALL_TARGETS"
affected "a folder that only starts like a target's" "sitemap/x.ts" "$ALL_TARGETS"
affected "docs" "README.md\ndocs/decisions/0001-x.md" ""
affected "a file under docs that isn't markdown" "docs/diagram.svg" ""
affected "markdown inside a target runs it" "site/README.md" "site"
affected "a workflow" ".github/workflows/ci.yml" "$ALL_TARGETS"
affected "the map itself" ".github/targets.json" "$ALL_TARGETS"
affected "a shared script" "scripts/setup.sh" "$ALL_TARGETS"
affected "a top-folder file" "Makefile" "$ALL_TARGETS"
affected "a dot folder" ".claude/settings.json" "$ALL_TARGETS"
affected "an unmapped folder runs everything" "tools/gen/main.go" "$ALL_TARGETS"
affected "an ignored path beside a target's" "design/a.fig\nApp/Main.swift" "mac"
affected "a path git quoted" '"site/caf\\303\\251.ts"' "$ALL_TARGETS"

expect "an unmapped changed path is named" 0 sh -c "echo tools/gen/main.go | '$AFF' --map '$map'"
expect_out "unmapped path named" "an unmapped path runs every target: tools/gen/main.go"
expect "--all" 0 "$AFF" --map "$map" --all
expect_out "--all prints every target without its paths" '[{"name":"api","runs-on":"ubuntu-latest","test":"make -C services/api test","dead-code":"make -C services/api dead-code"},{"name":"mac","runs-on":["self-hosted","macOS"],"test":"scripts/test-mac.sh","dead-code":"scripts/dead-code-mac.sh"},{"name":"site","runs-on":"ubuntu-latest","test":"npm --prefix site test","dead-code":"npm --prefix site run dead-code"}]'

tracked="$WORK/map/tracked" # a tracked file for each path entry, and some that need none
printf '%s\n' README.md .github/targets.json scripts/setup.sh services/api/main.go schema/api.yaml App/Main.swift project.yml site/a.ts "it's/b.ts" toolchain/versions go.work >"$tracked"
expect "--check passes when every tracked path is covered" 0 sh -c "cat '$tracked' | '$AFF' --map '$map' --check"
expect_out "--check says so" "every path is covered (targets: 3)"
expect "--check fails on a tracked path no target covers" 1 sh -c "printf '%s\n' site/a.ts android/app/build.gradle android/app/src/Main.kt apps/admin/package.json | '$AFF' --map '$map' --check"
expect_out "--check groups the uncovered paths by folder" "  android/app/ (2 files)"
expect_out "--check names a second uncovered folder" "  apps/admin/ (1 file)"
expect_out "--check says what to do" "add each one to the target that builds from it"
expect "--check fails on a build manifest where loose files pass" 1 sh -c "{ cat '$tracked'; printf '%s\n' docs/site/package.json go.mod scripts/gen/Cargo.toml .server/pom.xml docs/api/Api.csproj; } | '$AFF' --map '$map' --check"
expect_out "--check names a manifest under docs" "  docs/site/ (1 file)"
expect_out "--check names a manifest in the top folder" "  go.mod (1 file)"
expect_out "--check names a manifest under scripts" "  scripts/gen/ (1 file)"
expect_out "--check names a manifest in a dot folder" "  .server/ (1 file)"
expect_out "--check names a project file" "  docs/api/ (1 file)"
expect "--check passes on loose files there, and on a manifest a target names" 0 sh -c "{ cat '$tracked'; printf '%s\n' docs/conf.py scripts/a.py .config/x.ts Makefile site/package.json; } | '$AFF' --map '$map' --check"
affected "a changed manifest under docs still runs nothing" "docs/site/package.json" ""

"$AFF" --map "$map" --labeler >"$WORK/map/labeler.yml"
expect "--labeler" 0 "$AFF" --map "$map" --labeler
expect_out "--labeler marks the file as generated" "# Generated from .github/targets.json"
expect_out "--labeler keeps the ci label" "      - any-glob-to-any-file: ['.github/**']"
expect_out "--labeler turns folders and whole paths into globs" "      - any-glob-to-any-file: ['App/**', 'project.yml', 'schema/**']"
expect_out "--labeler quotes a quote" "      - any-glob-to-any-file: ['site/**', 'it''s/**']"
expect "--check passes with current labels" 0 sh -c "cat '$tracked' | '$AFF' --map '$map' --check"
sed 's/schema/schemas/' "$WORK/map/labeler.yml" >"$WORK/map/labeler.new" && mv "$WORK/map/labeler.new" "$WORK/map/labeler.yml"
expect "--check fails when the labels are behind the map" 1 sh -c "cat '$tracked' | '$AFF' --map '$map' --check"
expect_out "--check names the command that regenerates them" "affected.sh --labeler > .github/labeler.yml"
sed '1d' "$WORK/map/labeler.yml" >"$WORK/map/labeler.new" && mv "$WORK/map/labeler.new" "$WORK/map/labeler.yml"
expect "--check leaves labels kept by hand alone" 0 sh -c "cat '$tracked' | '$AFF' --map '$map' --check"
true >"$WORK/map/labeler.yml"
expect "--check fails on an empty labels file" 1 sh -c "cat '$tracked' | '$AFF' --map '$map' --check"
expect_out "--check says the empty labels file is behind" "labeler.yml is behind"
rm "$WORK/map/labeler.yml"

# An entry that matches no tracked path: a folder without its /, a typo, or a
# folder that is gone.
printf '%s\n' "{ \"targets\": [{ \"name\": \"web\", \"paths\": [\"web/\", \"old/\"], \"runs-on\": \"x\", \"test\": \"t\", \"dead-code\": \"d\" }, { \"name\": \"api\", \"paths\": [\"api/\", \"art/\"], \"runs-on\": \"x\", \"test\": \"t\", \"dead-code\": \"d\" }], \"shared\": [\"api\"], \"ignored\": [\"art/\", \"none/\"] }" >"$WORK/map/stale.json"
expect "--check fails on an entry that matches nothing" 1 sh -c "printf '%s\n' web/a.ts api/schema.yaml art/a.fig | '$AFF' --map '$WORK/map/stale.json' --check"
expect_out "--check names a shared folder written without its /" '  "api" in shared'
expect_out "--check names a target's folder that is gone" '  "old/" in web'
expect "--check leaves an entry whose files are all ignored, and an unused ignored one" 1 sh -c "printf '%s\n' web/a.ts api/schema.yaml art/a.fig | '$AFF' --map '$WORK/map/stale.json' --check 2>&1 | grep -E 'art/|none/'"
expect "a pull request's run doesn't check for unused entries" 0 sh -c "echo web/a.ts | '$AFF' --map '$WORK/map/stale.json'"

# No target yet: code in the top folder or scripts/ has nothing to test it.
printf '{ "targets": [], "ignored": ["tool.cfg"] }\n' >"$WORK/map/empty.json"
expect "--check with no target fails on code in the top folder" 1 sh -c "printf '%s\n' README.md go.mod main.go scripts/deploy.py | '$AFF' --map '$WORK/map/empty.json' --check"
expect_out "--check names a top-folder file as a file" "  main.go (1 file)"
expect_out "--check names scripts/" "  scripts/ (1 file)"
expect "--check with no target passes on what a new repo starts with" 0 sh -c "printf '%s\n' README.md LICENSE LICENSE.txt NOTICE COPYING .gitignore .github/workflows/ci.yml docs/a.svg tool.cfg | '$AFF' --map '$WORK/map/empty.json' --check"
expect "--check with no target doesn't take a longer name for a licence" 1 sh -c "echo LICENSE_check.py | '$AFF' --map '$WORK/map/empty.json' --check"

bad_map() { # bad_map <name> <map JSON> <text the refusal holds>
  printf '%s\n' "$2" >"$WORK/map/bad.json"
  expect "bad map: $1" 1 "$AFF" --map "$WORK/map/bad.json" --all
  expect_out "bad map: $1, named" "$3"
}
T='"runs-on": "ubuntu-latest", "test": "t", "dead-code": "d"'
bad_map "not JSON" '{ "targets": [' "isn't valid JSON"
bad_map "not an object" '[]' 'the map must be an object'
bad_map "no targets list" '{}' '"targets" must be a list'
bad_map "an unknown key" '{ "targets": [], "share": [] }' 'unknown key "share"'
bad_map "a target that isn't an object" '{ "targets": ["web"] }' 'target 1 must be an object'
bad_map "no name" "{ \"targets\": [{ \"paths\": [\"a/\"], $T }] }" 'target 1: "name" must be'
bad_map "a name with a space" "{ \"targets\": [{ \"name\": \"web app\", \"paths\": [\"a/\"], $T }] }" 'target 1: "name" must be'
bad_map "the aggregate job's name" "{ \"targets\": [{ \"name\": \"ci\", \"paths\": [\"a/\"], $T }] }" 'which a job of the workflow already uses'
bad_map "the aggregate job's name in capitals" "{ \"targets\": [{ \"name\": \"CI\", \"paths\": [\"a/\"], $T }] }" 'which a job of the workflow already uses'
bad_map "the changes job's name" "{ \"targets\": [{ \"name\": \"changes\", \"paths\": [\"a/\"], $T }] }" 'which a job of the workflow already uses'
bad_map "two targets with one name" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [\"a/\"], $T }, { \"name\": \"a\", \"paths\": [\"b/\"], $T }] }" 'two targets are named a'
bad_map "two targets whose names differ only in case" "{ \"targets\": [{ \"name\": \"Web\", \"paths\": [\"a/\"], $T }, { \"name\": \"web\", \"paths\": [\"b/\"], $T }] }" 'two targets are named Web'
bad_map "no paths" "{ \"targets\": [{ \"name\": \"a\", $T }] }" 'target 1: "paths" must be'
bad_map "empty paths" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [], $T }] }" 'target 1: "paths" must be'
bad_map "a glob in a path" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [\"a/**\"], $T }] }" 'target 1: "paths" must be'
bad_map "a path that takes everything" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [\"*\"], $T }] }" 'target 1: "paths" must be'
bad_map "a path outside the repo" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [\"../a/\"], $T }] }" 'target 1: "paths" must be'
bad_map "an absolute path" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [\"/a/\"], $T }] }" 'target 1: "paths" must be'
bad_map "no runner" '{ "targets": [{ "name": "a", "paths": ["a/"], "test": "t", "dead-code": "d" }] }' 'target 1: "runs-on" must be'
bad_map "no test command" '{ "targets": [{ "name": "a", "paths": ["a/"], "runs-on": "x", "dead-code": "d" }] }' 'target 1: "test" must be a command'
bad_map "no dead code command" '{ "targets": [{ "name": "a", "paths": ["a/"], "runs-on": "x", "test": "t" }] }' 'target 1: "dead-code" must be a command'
bad_map "a blank dead code command" '{ "targets": [{ "name": "a", "paths": ["a/"], "runs-on": "x", "test": "t", "dead-code": " " }] }' 'target 1: "dead-code" must be a command'
bad_map "an unknown key in a target" "{ \"targets\": [{ \"name\": \"a\", \"paths\": [\"a/\"], \"path\": [], $T }] }" 'target 1: unknown key "path"'
bad_map "shared that isn't a list of paths" '{ "targets": [], "shared": "api/" }' '"shared" must be a list of paths'
bad_map "ignored with a glob" '{ "targets": [], "ignored": ["docs/*.png"] }' '"ignored" must be a list of paths'
expect "a bad map fails --check too" 1 sh -c "echo a | '$AFF' --map '$WORK/map/bad.json' --check"
expect "a bad map fails a pull request's run too" 1 sh -c "echo a | '$AFF' --map '$WORK/map/bad.json'"
expect "no map" 2 "$AFF" --map "$WORK/map/none.json" --all
expect "an unknown option" 2 "$AFF" --bogus
expect "--map with no file" 2 "$AFF" --map

# The "Repo files" step runs kstack-check.sh in a repo from the starter, and
# only the target map's check in one that copied the workflow.
sed -n '/- name: Repo files/,/- name: Find/p' "$ci" | sed -n '/^          /s/^ *//p' >"$WORK/files-step"
fresh
repo_files() { (cd "$own" && bash -eo pipefail "$WORK/files-step"); }
expect "Repo files, from the starter" 0 repo_files
expect_out "checks who owns each file" "ok: kstack's files are as installed"
echo '# more' >>"$own/.github/release.yml"
expect "and fails on an edit" 1 repo_files
rm "$own/.github/kstack.json"
expect "and with kstack.json gone" 2 repo_files
rm "$own/$KC"
expect "Repo files, in a repo that copied ci.yml" 0 repo_files
mkdir "$own/src" && echo x >"$own/src/a.go" && git -C "$own" add -A
expect "still fails on code with no target" 1 repo_files

# The starter as installed: no target yet, so documentation and CI changes
# pass, and code no target covers fails until the map names it.
git -C "$starter" init -q -b main
git -C "$starter" config user.email t@example.com
git -C "$starter" config user.name t
echo "# new" >"$starter/README.md"
git -C "$starter" add -A
git -C "$starter" commit -qm base
expect "starter: every tracked path is covered" 0 sh -c "cd '$starter' && git ls-files | .github/scripts/affected.sh --check"
expect "starter: its labels match its map" 0 sh -c "cd '$starter' && .github/scripts/affected.sh --labeler | cmp -s - .github/labeler.yml"
# The workflow's own step, run as GitHub would on a pull request's merge commit.
sed -n '/^      - name: Find affected targets/,/^$/p' "$ci" | sed -n '/^        run: |/,$p' | sed '1d; s/^          //' >"$WORK/find-step"
find_step() { # find_step <event>: runs the step in the starter, leaves its output in $WORK/out
  : >"$WORK/gh-output"
  (cd "$starter" && GITHUB_EVENT_NAME=$1 GITHUB_OUTPUT="$WORK/gh-output" bash -eo pipefail "$WORK/find-step") >"$WORK/out" 2>&1
}
merge_pr() { # merge_pr <branch>: leaves HEAD on a merge commit of <branch> into main, as actions/checkout does
  git -C "$starter" checkout -q --detach main
  git -C "$starter" merge -q --no-ff -m merge "$1"
}
git -C "$starter" checkout -q -b code
mkdir -p "$starter/src" "$starter/cli"
echo x >"$starter/src/main.go"
echo x >"$starter/cli/main.go"
git -C "$starter" add -A
git -C "$starter" commit -qm code
merge_pr code
expect "starter: code that no target covers fails the check" 1 sh -c "cd '$starter' && git ls-files | .github/scripts/affected.sh --check"
expect_out "starter: the uncovered folder is named" "  src/ (1 file)"
git -C "$starter" checkout -q code
cat >"$starter/.github/targets.json" <<'MAP_EOF'
{ "targets": [
    { "name": "lib", "paths": ["src/"], "runs-on": "ubuntu-latest", "test": "go test ./src/...", "dead-code": "go tool deadcode ./src/..." },
    { "name": "cli", "paths": ["cli/", "src/"], "runs-on": "macos-15", "test": "go test ./cli/...", "dead-code": "go tool deadcode ./cli/..." } ] }
MAP_EOF
(cd "$starter" && .github/scripts/affected.sh --labeler >.github/labeler.yml)
git -C "$starter" add -A
git -C "$starter" commit -qm targets
merge_pr code
expect "starter: once the map names the code, the check passes" 0 sh -c "cd '$starter' && git ls-files | .github/scripts/affected.sh --check"
if find_step pull_request && grep -q '^targets=\[{"name":"lib",.*{"name":"cli","runs-on":"macos-15",' "$WORK/gh-output"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: starter: a pull request that changes the map runs every target"; cat "$WORK/out" "$WORK/gh-output"; fi
git -C "$starter" checkout -q main
git -C "$starter" merge -q --ff-only code
git -C "$starter" checkout -q -b cli-only
echo y >"$starter/cli/main.go"
git -C "$starter" commit -qam cli
merge_pr cli-only
if find_step pull_request && grep -qx 'targets=\[{"name":"cli","runs-on":"macos-15","test":"go test ./cli/...","dead-code":"go tool deadcode ./cli/..."}\]' "$WORK/gh-output"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: starter: a pull request runs only the target it changes"; cat "$WORK/out" "$WORK/gh-output"; fi
git -C "$starter" checkout -q -b docs-only main
echo more >>"$starter/README.md"
git -C "$starter" commit -qam docs
merge_pr docs-only
if find_step pull_request && grep -qx 'targets=\[\]' "$WORK/gh-output"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: starter: a documentation pull request runs no target"; cat "$WORK/out" "$WORK/gh-output"; fi
if find_step push && grep -q '^targets=\[{"name":"lib",.*{"name":"cli",' "$WORK/gh-output"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: starter: a push runs every target"; cat "$WORK/out" "$WORK/gh-output"; fi
# The dead code check reads the workflow's text: the starter's CI has to count
# as running a checker for a part the repo adds.
git -C "$starter" checkout -q main
printf '{ "name": "x", "scripts": { "dead-code": "knip" } }\n' >"$starter/package.json"
printf 'module x\n\ntool golang.org/x/tools/cmd/deadcode\n' >"$starter/go.mod"
git -C "$starter" add -A
dead_code_map() { # dead_code_map <dead-code command>: a map with one target that runs it
  jq -n --arg c "$1" '{targets: [{name: "x", paths: ["package.json", "go.mod"], "runs-on": "ubuntu-latest", test: "t", "dead-code": $c}]}' >"$starter/.github/targets.json"
}
dead_code_map "npm run dead-code && go tool deadcode ./..."
expect "starter: its CI counts as running the checkers its map names" 0 "$CHECKS/check-dead-code.sh" "$starter"
dead_code_map "npm run dead-code"
expect "starter: a map that runs one stack's checker of two" 1 "$CHECKS/check-dead-code.sh" "$starter"
expect_out "starter: names the stack and the map" "FAIL: no workflow in .github/workflows, and no target's dead-code command in .github/targets.json, runs a Go dead code check"
dead_code_map "$(sed -n 's/^#.*"dead-code": "\([^"]*\)".*/\1/p' "$starter/.github/scripts/affected.sh")"
expect "starter: the command affected.sh shows as its example" 0 "$CHECKS/check-dead-code.sh" "$starter"
dead_code_map "npm run dead-code-web"
expect "starter: a package.json script for one target counts for its own stack only" 1 "$CHECKS/check-dead-code.sh" "$starter"
expect_out "starter: the other stack is the one it names" "runs a Go dead code check"
dead_code_map "true # TODO run knip and go tool deadcode"
expect "starter: a map that names the checkers in a comment" 1 "$CHECKS/check-dead-code.sh" "$starter"
dead_code_map true
expect "starter: a map whose command checks nothing" 1 "$CHECKS/check-dead-code.sh" "$starter"
echo '{ "targets": [], "ignored": ["package.json", "go.mod"] }' >"$starter/.github/targets.json"
expect "starter: a map with no targets" 1 "$CHECKS/check-dead-code.sh" "$starter"
echo '{' >"$starter/.github/targets.json"
expect "starter: a map that isn't JSON" 2 "$CHECKS/check-dead-code.sh" "$starter"
expect "starter: every step runs in bash, on Windows too" 0 awk '/^defaults:$/ { d = 1 } d && /^  run:$/ { r = 1 } r && /^    shell: bash$/ { ok = 1 } /^ .*shell:/ && !/^    shell: bash$/ { other = 1 } END { exit !(ok && !other) }' "$ci"
expect "starter: its actions are pinned" 0 "$CHECKS/check-actions-pinned.sh" "$starter"

# Template pins are real commits, and kstack's Dependabot reads every folder of
# templates that pins an action, so the pins move (.github/dependabot.yml).
TEMPLATES=$(cd "$HERE/../templates" && pwd)
expect "no placeholder pins in templates" 1 grep -rF '<commit sha>' "$TEMPLATES"
unpinned=$(grep -rhE '^[[:space:]]*-?[[:space:]]*uses:' "$TEMPLATES" | grep -vE 'uses:[[:space:]]*[^[:space:]@]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$')
expect "every template pin is a 40-character SHA with a full release comment (matching the tag is checked by hand, in the PR)" 0 test -z "$unpinned"
[ -z "$unpinned" ] || printf '%s\n' "$unpinned"
repo_root=$(cd "$HERE/../../.." && pwd)
while IFS= read -r file; do
  rel=$(dirname "${file#"$repo_root"}")
  expect "Dependabot reads $rel" 0 grep -Fx "      - $rel" "$repo_root/.github/dependabot.yml"
done <<EOF_TEMPLATES
$(grep -rlE '^[[:space:]]*-?[[:space:]]*uses:' "$TEMPLATES" | sort)
EOF_TEMPLATES

# Stub tools. STUB_OS sets uname -s; FAIL_<TOOL>=1 makes a tool fail.
BIN="$WORK/bin"
mkdir -p "$BIN"
cat >"$BIN/uname" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_OS:-Darwin}"
STUB
for tool in codesign spctl pkgutil; do
  upper=$(echo "$tool" | tr '[:lower:]' '[:upper:]')
  # shellcheck disable=SC2016 # the stub expands it, not this script
  printf '#!/usr/bin/env bash\n[ "${FAIL_%s:-0}" = 1 ] && exit 1\nexit 0\n' "$upper" >"$BIN/$tool"
done
cat >"$BIN/xcrun" <<'STUB'
#!/usr/bin/env bash
[ "$1" = stapler ] && [ "${FAIL_STAPLER:-0}" = 1 ] && exit 1
exit 0
STUB
cat >"$BIN/ditto" <<'STUB'
#!/usr/bin/env bash
# ditto -x -k <zip> <dest>: unpack an app unless the zip is named *noapp*.
[ "${FAIL_DITTO:-0}" = 1 ] && exit 1
case "$3" in *noapp*) exit 0 ;; esac
mkdir -p "$4/Example.app/Contents"
case "$3" in *deep*) mkdir -p "$4/a/b/c/d/Deep.app/Contents" ;; esac
STUB
cat >"$BIN/unzip" <<'STUB'
#!/usr/bin/env bash
# unzip -Z1 <zip>: list an app unless the zip is named *noapp*.
[ "${FAIL_UNZIP:-0}" = 1 ] && exit 9
case "$2" in *noapp*) echo "notes.txt" ;; *) printf 'Example.app/\nExample.app/Contents/\n' ;; esac
STUB
chmod +x "$BIN"/*
REAL_SWIFT=$(command -v swift 2>/dev/null || true)
export PATH="$BIN:$PATH"

# verify-release-artifacts.sh
V="$CHECKS/verify-release-artifacts.sh"
A="$WORK/artifacts"
mkdir -p "$A/Example.app"
echo data >"$A/notes.txt"
echo data >"$A/Example.dmg"
echo data >"$A/Example.pkg"
echo data >"$A/Example.zip"
echo data >"$A/noapp.zip"
: >"$A/empty.dmg"

expect "no arguments" 2 "$V"
expect "missing artifact" 1 "$V" "$A/notes.txt" "$A/gone.dmg"
expect "empty artifact" 1 "$V" "$A/empty.dmg"
expect "plain file present" 0 "$V" "$A/notes.txt"
expect "all Apple artifacts pass" 0 "$V" "$A/Example.app" "$A/Example.dmg" "$A/Example.pkg" "$A/Example.zip"
expect "zip with no app" 0 "$V" "$A/noapp.zip"
expect "zip with no app off macOS" 0 env STUB_OS=Linux "$V" "$A/noapp.zip"
expect "zip with an app off macOS" 1 env STUB_OS=Linux "$V" "$A/Example.zip"
expect "unreadable zip" 1 env FAIL_UNZIP=1 "$V" "$A/noapp.zip"
expect "zipped app not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.zip"
expect "zipped app codesign fails" 1 env FAIL_CODESIGN=1 "$V" "$A/Example.zip"
cp "$A/Example.zip" "$A/deep.zip"
expect "zip with a deeply nested app" 0 "$V" "$A/deep.zip"
grep -q "Deep.app" "$WORK/out" || { FAILS=$((FAILS + 1)); echo "FAIL: nested app not checked"; cat "$WORK/out"; }
expect "app codesign fails" 1 env FAIL_CODESIGN=1 "$V" "$A/Example.app"
expect "app rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.app"
expect "dmg not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.dmg"
expect "dmg rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.dmg"
expect "pkg not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.pkg"
expect "pkg rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.pkg"
expect "Apple artifact off macOS" 1 env STUB_OS=Linux "$V" "$A/Example.dmg"
expect "plain file off macOS" 0 env STUB_OS=Linux "$V" "$A/notes.txt"
expect "dmg codesign fails" 1 env FAIL_CODESIGN=1 "$V" "$A/Example.dmg"
expect "app not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.app"
expect "pkg signature fails" 1 env FAIL_PKGUTIL=1 "$V" "$A/Example.pkg"
expect "zip app rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.zip"
expect "zip won't unpack" 1 env FAIL_DITTO=1 "$V" "$A/Example.zip"
expect "one failure fails all" 1 env FAIL_STAPLER=1 "$V" "$A/notes.txt" "$A/Example.dmg"

# Repo fixtures for the two repo checks.
new_repo() { # new_repo <dir>: an empty git repo
  rm -rf "$1"
  mkdir -p "$1"
  git -C "$1" init -q
}
commit_all() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@t commit -qm t; }

# check-apple-project.sh
P="$CHECKS/check-apple-project.sh"
R="$WORK/repo"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'name: App\noptions:\n  deploymentTarget:\n    iOS: "17.0"\n' >"$R/project.yml"
printf 'jobs:\n  build:\n    runs-on: macos-15\n    steps:\n      - run: sudo xcode-select -s /Applications/Xcode_16.2.app\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "good XcodeGen repo" 0 "$P" "$R"

mkdir -p "$R/App.xcodeproj"
echo x >"$R/App.xcodeproj/project.pbxproj"
commit_all "$R"
expect "committed xcodeproj" 1 "$P" "$R"

new_repo "$R"
printf 'name: App\noptions:\n  bundleIdPrefix: com.example\n' >"$R/project.yml"
commit_all "$R"
expect "no deployment target" 1 "$P" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'options:\n  deploymentTarget:\n    macOS: "14.0"\n' >"$R/project.yml"
printf 'jobs:\n  build:\n    runs-on: macos-latest\n    steps:\n      - run: xcodebuild\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "macOS job with no Xcode selected" 1 "$P" "$R"

new_repo "$R"
printf 'let project = Project(name: "App", targets: [.target(name: "App", destinations: .iOS, deploymentTargets: .iOS("17.0"))])\n' >"$R/Project.swift"
commit_all "$R"
expect "Tuist project with deployment targets" 0 "$P" "$R"

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "no generator spec" 1 "$P" "$R"

mac_repo() { # mac_repo <workflow text>: a repo with a good spec and that workflow
  new_repo "$R"
  mkdir -p "$R/.github/workflows" "$R/sub"
  printf 'options:\n  deploymentTarget:\n    macOS: "14.0"\n' >"$R/project.yml"
  printf '%b' "$1" >"$R/.github/workflows/ci.yml"
  echo x >"$R/sub/file"
  commit_all "$R"
}
mac_repo 'jobs:\n  build:\n    runs-on: [self-hosted, macOS, ARM64]\n    steps:\n      - run: xcodebuild\n'
expect "self-hosted macOS label list" 1 "$P" "$R"
mac_repo 'jobs:\n  build:\n    runs-on:\n      - self-hosted\n      - macOS\n    steps:\n      - run: xcodebuild\n'
expect "runs-on as a block list" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: sudo xcode-select -s /Applications/Xcode_16.2.app\n  b:\n    runs-on: macos-15\n    steps:\n      - run: xcodebuild\n'
expect "one of two macOS jobs selects no Xcode" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcode-select -p\n'
expect "xcode-select -p only prints" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      # sudo xcode-select -s /Applications/Xcode_16.2.app\n      - run: xcodebuild\n'
expect "selection only in a comment" 1 "$P" "$R"
mac_repo 'env:\n  DEVELOPER_DIR: /Applications/Xcode_16.2.app/Contents/Developer\njobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcodebuild\n'
expect "workflow-level DEVELOPER_DIR" 0 "$P" "$R"
# shellcheck disable=SC2016 # the expression is workflow text, not shell
mac_repo 'jobs:\n  a:\n    strategy:\n      matrix:\n        os: [ubuntu-latest, macos-15]\n    runs-on: ${{ matrix.os }}\n    steps:\n      - run: make\n'
expect "macOS through a matrix" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make\n'
expect "Linux-only job" 0 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - uses: maxim-lobanov/setup-xcode@0123456789abcdef0123456789abcdef01234567\n        with:\n          xcode-version: "16.2"\n'
expect "setup-xcode with a version" 0 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - uses: maxim-lobanov/setup-xcode@0123456789abcdef0123456789abcdef01234567\n        with:\n          xcode-version: latest-stable\n'
expect "setup-xcode latest-stable" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: sudo xcode-select -s /Applications/Xcode.app\n'
expect "unversioned Xcode.app" 1 "$P" "$R"
# shellcheck disable=SC2016 # workflow text, not shell
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: echo "$DEVELOPER_DIR"\n'
expect "only reads DEVELOPER_DIR" 1 "$P" "$R"
# shellcheck disable=SC2016 # workflow text, not shell
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    env:\n      DEVELOPER_DIR: /Applications/Xcode_${{ env.XCODE }}.app/Contents/Developer\n    steps:\n      - run: xcodebuild\n'
expect "job DEVELOPER_DIR from an expression" 0 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcodes select 16.2\n'
expect "xcodes select with a version" 0 "$P" "$R"
mac_repo 'jobs: # all jobs\n  build:\n    runs-on: macos-15\n    steps:\n      - run: xcodebuild\n'
expect "jobs line with a comment" 1 "$P" "$R"
mac_repo '"jobs":\n  "build":\n    "runs-on": macos-15\n    steps:\n      - run: xcodebuild\n'
expect "quoted keys" 1 "$P" "$R"
grep -q "job build runs on macOS" "$WORK/out" || { FAILS=$((FAILS + 1)); echo "FAIL: quoted job name misread"; cat "$WORK/out"; }

deploy_repo() { # deploy_repo <spec name> <spec text> [<other file> <text>]
  new_repo "$R"
  printf '%b' "$2" >"$R/$1"
  if [ $# -ge 4 ]; then mkdir -p "$R/$(dirname "$3")"; printf '%b' "$4" >"$R/$3"; fi
  commit_all "$R"
}
deploy_repo project.yml 'settings:\n  base:\n    MACOSX_DEPLOYMENT_TARGET: "14.0"\n'
expect "target as a build setting" 0 "$P" "$R"
deploy_repo project.yml 'include:\n  - base.yml\n' base.yml 'options:\n  deploymentTarget:\n    iOS: "17.0"\n'
expect "target in an included file" 0 "$P" "$R"
deploy_repo Project.swift 'let project = Project.app(name: "App")\n' Tuist/ProjectDescriptionHelpers/Project+App.swift 'deploymentTargets: .iOS("17.0")\n'
expect "target in a Tuist helper" 0 "$P" "$R"
deploy_repo project.yml 'name: App\n' .github/workflows/ci.yml 'env:\n  MACOSX_DEPLOYMENT_TARGET: "14.0"\n'
expect "target only in a workflow" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcodes select 16.2\n'
expect "run from a subfolder" 0 "$P" "$R/sub"
expect "outside a git checkout" 2 "$P" "$WORK/artifacts"

# check-actions-pinned.sh
K="$CHECKS/check-actions-pinned.sh"
SHA=0123456789abcdef0123456789abcdef01234567

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v4\n      - uses: "actions/cache@%s"\n      - uses: ./local-action\n      - uses: docker://alpine@sha256:%s\n' "$SHA" "$SHA" "$SHA${SHA:0:24}" >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "all pinned" 0 "$K" "$R"

printf 'jobs:\n  b:\n    uses: org/repo/.github/workflows/x.yml@main\n' >"$R/.github/workflows/reuse.yml"
commit_all "$R"
expect "reusable workflow on a branch" 1 "$K" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - name: checkout\n        uses: actions/checkout@v4\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "tag reference" 1 "$K" "$R"

printf 'jobs:\n  a:\n    steps:\n      - uses: docker://alpine:3\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "docker image on a tag" 1 "$K" "$R"

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "no workflows" 0 "$K" "$R"
expect "pin check outside a git checkout" 2 "$K" "$WORK/artifacts"

new_repo "$R"
mkdir -p "$R/.github/workflows" "$R/sub"
printf 'jobs:\r\n  a:\r\n    steps:\r\n      - uses: actions/checkout@%s   \r\n      - uses: actions/cache@v4\r\n' "$SHA" >"$R/.github/workflows/ci.yml"
echo x >"$R/sub/file"
commit_all "$R"
expect "CRLF and trailing spaces still read; tag caught from a subfolder" 1 "$K" "$R/sub"
if ! grep -q "actions/cache@v4" "$WORK/out" || grep -q "checkout" "$WORK/out"; then
  FAILS=$((FAILS + 1)); echo "FAIL: CRLF pin misread"; cat "$WORK/out"
fi

# check-dead-code.sh
D="$CHECKS/check-dead-code.sh"
dc_repo() { # dc_repo [command]: an empty repo with a workflow that runs a dead code check
  new_repo "$R"
  mkdir -p "$R/.github/workflows"
  printf 'jobs:\n  a:\n    steps:\n      - run: %s\n' "${1:-make dead-code}" >"$R/.github/workflows/ci.yml"
}
dc_ts_go() { # dc_ts_go [command]: a TypeScript package and a Go module, both set up
  dc_repo "$1"
  mkdir -p "$R/web" "$R/svc"
  printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/web/package.json"
  printf 'module example.com/svc\n\ngo 1.25\n\ntool golang.org/x/tools/cmd/deadcode\n' >"$R/svc/go.mod"
  commit_all "$R"
}

dc_repo
printf '{\n  "scripts": { "dead-code": "knip" }\n}\n' >"$R/package.json"
commit_all "$R"
expect "package with a dead-code script" 0 "$D" "$R"

dc_repo
printf '{ "scripts": { "test": "vitest" } }\n' >"$R/package.json"
commit_all "$R"
expect "package with no dead-code script" 1 "$D" "$R"

dc_repo
mkdir -p "$R/packages/api" "$R/packages/web"
printf '{ "workspaces": ["packages/*"], "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
printf '{ "name": "api" }\n' >"$R/packages/api/package.json"
printf '{ "name": "web" }\n' >"$R/packages/web/package.json"
commit_all "$R"
expect "workspaces covered by the root's script" 0 "$D" "$R"

dc_repo
mkdir -p "$R/server" "$R/web"
printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/server/package.json"
printf '{ "scripts": { "build": "vite build" } }\n' >"$R/web/package.json"
commit_all "$R"
expect "one of two apps has no check" 1 "$D" "$R"
if ! grep -q "web/package.json" "$WORK/out" || grep -q "server/package.json" "$WORK/out"; then
  FAILS=$((FAILS + 1)); echo "FAIL: dead code check named the wrong package"; cat "$WORK/out"
fi

dc_repo
mkdir -p "$R/fixtures/app"
printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
printf '{ "name": "fixture" }\n' >"$R/fixtures/app/package.json"
commit_all "$R"
expect "fixture package skipped" 0 "$D" "$R"

dc_repo
printf 'module example.com/svc\n\ngo 1.25\n\ntool golang.org/x/tools/cmd/deadcode\n' >"$R/go.mod"
commit_all "$R"
expect "Go module with deadcode as a tool" 0 "$D" "$R"

dc_repo
printf 'module example.com/svc\n\ngo 1.25\n' >"$R/go.mod"
commit_all "$R"
expect "Go module without deadcode" 1 "$D" "$R"

dc_repo
mkdir -p "$R/ios"
printf 'name: App\ntargets:\n  App:\n    type: application\n' >"$R/ios/project.yml"
printf 'project: App.xcodeproj\n' >"$R/ios/.periphery.yml"
commit_all "$R"
expect "XcodeGen app with Periphery" 0 "$D" "$R"

rm "$R/ios/.periphery.yml"
commit_all "$R"
expect "XcodeGen app without Periphery" 1 "$D" "$R"

dc_repo
printf 'name: notes\nitems: []\n' >"$R/project.yml"
commit_all "$R"
expect "project.yml that isn't XcodeGen" 0 "$D" "$R"

dc_repo
mkdir -p "$R/ios/Packages/Core"
printf 'let package = Package(name: "Core")\n' >"$R/ios/Packages/Core/Package.swift"
printf 'project: App.xcodeproj\n' >"$R/ios/.periphery.yml"
commit_all "$R"
expect "Swift package under a Periphery config" 0 "$D" "$R"

dc_repo
mkdir -p "$R/App.xcodeproj"
echo x >"$R/App.xcodeproj/project.pbxproj"
commit_all "$R"
expect "committed xcodeproj without Periphery" 1 "$D" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
printf 'jobs:\n  a:\n    steps:\n      # bun run dead-code, later\n      - run: bun test\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "no workflow runs the check" 1 "$D" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
printf 'jobs:\n  dead-code-setup:\n    steps:\n      - name: Every part has a dead code checker\n        run: bash scripts/engineering/check-dead-code.sh\n' >"$R/.github/workflows/engineering-checks.yml"
commit_all "$R"
expect "only the setup check runs, no checker" 1 "$D" "$R"

for cmd in "bun run dead-code" "pnpm dead-code" "npm run-script dead-code" "npx nx affected -t dead-code" "nx run-many -t dead-code" "turbo dead-code"; do
  dc_repo "$cmd"
  printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
  commit_all "$R"
  expect "workflow runs: $cmd" 0 "$D" "$R"
done

dc_ts_go "npx knip"
expect "TypeScript and Go, only Knip runs" 1 "$D" "$R"
if ! grep -q "Go dead code" "$WORK/out" || grep -q "TypeScript" "$WORK/out"; then
  FAILS=$((FAILS + 1)); echo "FAIL: dead code check named the wrong stack"; cat "$WORK/out"
fi

dc_ts_go "pnpm dead-code"
expect "TypeScript and Go, only the package script runs" 1 "$D" "$R"

dc_ts_go "pnpm dead-code && go tool deadcode ./..."
expect "TypeScript and Go, each checker runs" 0 "$D" "$R"

dc_ts_go "turbo run dead-code"
expect "TypeScript and Go, a build graph target runs" 0 "$D" "$R"

for cmd in "pnpm exec nx affected -t dead-code" "yarn nx affected -t dead-code" "pnpm turbo run dead-code" "bun x turbo run dead-code"; do
  dc_ts_go "$cmd"
  expect "TypeScript and Go, a build graph target through a package manager: $cmd" 0 "$D" "$R"
done

for cmd in "pnpm -r run dead-code" "pnpm --filter web dead-code" "npm run --workspaces dead-code" "yarn workspaces foreach run dead-code"; do
  dc_ts_go "$cmd"
  expect "TypeScript and Go, a package script with flags counts for TypeScript only: $cmd" 1 "$D" "$R"
done

for cmd in "npm ci && make dead-code" "pnpm install && just dead-code" "pnpm install; make dead-code"; do
  dc_ts_go "$cmd"
  expect "TypeScript and Go, an install then a make or just target counts for every stack: $cmd" 0 "$D" "$R"
done

dc_ts_go "pnpm knip"
printf 'jobs:\n  ci:\n    needs: # gates\n      - lint\n\n      - "dead-code" # checker\n    steps:\n      - run: echo ok\n  call:\n    uses: ./.github/workflows/dead-code.yml\n' >"$R/.github/workflows/gate.yml"
commit_all "$R"
expect "quoted, commented and spaced needs items, and a local workflow call, don't count for Go" 1 "$D" "$R"

dc_ts_go "pnpm knip"
printf 'jobs:\n  dead-code:\n    steps:\n      - run: echo later\n  ci:\n    needs:\n      - dead-code\n    if: always() && needs.dead-code.result != '"'"'failure'"'"'\n    steps:\n      - run: echo ok\n' >"$R/.github/workflows/gate.yml"
commit_all "$R"
expect "a needs list and needs expression naming dead-code don't count for Go" 1 "$D" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
printf 'jobs:\n  dead-code:\n    name: dead-code\n    steps:\n      - run: bun test\n  ci:\n    needs: [dead-code]\n    if: needs.dead-code.result\n    steps:\n      - run: echo ok\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "a job named dead-code that runs no checker" 1 "$D" "$R"

# Local composite actions a workflow calls are read too.
dc_action() { # dc_action <folder under .github/actions> <file name> <step command>
  mkdir -p "$R/.github/actions/$1"
  printf 'name: %s\ndescription: Runs make dead-code, later\nruns:\n  using: composite\n  steps:\n    - run: %s\n      shell: bash\n' "$1" "$3" >"$R/.github/actions/$1/$2"
}
dc_ts_go "pnpm knip"
printf 'jobs:\n  a:\n    steps:\n      - uses: actions/checkout@v4\n      - uses: ./.github/actions/checks/\n' >"$R/.github/workflows/ci.yml"
dc_action checks action.yml "make dead-code"
commit_all "$R"
expect "a local composite action runs the check for every stack" 0 "$D" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf '{ "scripts": { "dead-code": "knip" } }\n' >"$R/package.json"
printf 'jobs:\n  a:\n    steps:\n      - uses: "./.github/actions/lint" # shared\n' >"$R/.github/workflows/ci.yml"
dc_action lint action.yaml "pnpm dead-code"
commit_all "$R"
expect "a TypeScript repo whose local action (action.yaml) runs the package script" 0 "$D" "$R"

dc_ts_go "pnpm knip"
printf 'jobs:\n  a:\n    steps:\n      - uses: ./.github/actions/setup\n' >"$R/.github/workflows/ci.yml"
dc_action setup action.yml "pnpm install"
printf '    - uses: ./.github/actions/go-checks\n' >>"$R/.github/actions/setup/action.yml"
dc_action go-checks action.yml "pnpm knip && go tool deadcode ./..."
commit_all "$R"
expect "a local action called from another local action is read" 0 "$D" "$R"

dc_ts_go "pnpm knip"
printf 'jobs:\n  a:\n    steps:\n      - run: pnpm knip\n      - uses: ./.github/actions/dead-code\n' >"$R/.github/workflows/ci.yml"
dc_action dead-code action.yml "echo later"
dc_action unused action.yml "make dead-code"
commit_all "$R"
expect "an action named dead-code that runs no checker, and one no workflow calls, don't count for Go" 1 "$D" "$R"

# A file with no final newline doesn't glue onto the next file read, so the
# next file's leading comment stays a comment.
dc_ts_go "pnpm knip"
printf 'jobs:\n  a:\n    steps:\n      - uses: ./.github/actions/x\n      - uses: ./.github/actions/y\n' >"$R/.github/workflows/ci.yml"
dc_action x action.yml "echo x"
printf '%s' "$(cat "$R/.github/actions/x/action.yml")" >"$R/.github/actions/x/action.yml"
mkdir -p "$R/.github/actions/y"
printf '# TODO: run make dead-code here for Go\nruns:\n  using: composite\n  steps:\n    - run: echo y\n      shell: bash\n' >"$R/.github/actions/y/action.yml"
commit_all "$R"
expect "a comment at the start of a file read after one with no final newline doesn't count for Go" 1 "$D" "$R"

# The repo's root action: read when a workflow calls it (uses: ./), not when
# no workflow calls a local action at all.
root_action() { # root_action <step command>
  printf 'name: root\ndescription: A published action\nruns:\n  using: composite\n  steps:\n    - run: %s\n      shell: bash\n' "$1" >"$R/action.yml"
}
dc_ts_go "pnpm knip"
root_action "go tool deadcode ./..."
commit_all "$R"
expect "an uncalled root action.yml doesn't count for Go" 1 "$D" "$R"

dc_ts_go "pnpm knip"
printf 'jobs:\n  a:\n    steps:\n      - run: pnpm knip\n      - uses: ./\n' >"$R/.github/workflows/ci.yml"
root_action "go tool deadcode ./..."
commit_all "$R"
expect "a root action.yml a workflow calls (uses: ./) counts for Go" 0 "$D" "$R"

for cmd in "npx nx@20 affected -t dead-code" "npx turbo@2 run dead-code" "pnpm dlx nx@latest run-many -t dead-code" "pnpm exec turbo@2.1.0 dead-code"; do
  dc_ts_go "$cmd"
  expect "TypeScript and Go, a version-pinned build graph target: $cmd" 0 "$D" "$R"
done

dc_ts_go 'echo "step #1" && make dead-code'
expect "a # inside quotes isn't a comment" 0 "$D" "$R"

for cmd in "pnpm knip # make dead-code" "pnpm knip; echo 'a #b' #make dead-code"; do
  dc_ts_go "$cmd"
  expect "a trailing comment naming dead-code doesn't count for Go: $cmd" 1 "$D" "$R"
done

dc_ts_go "pnpm knip"
# shellcheck disable=SC2016 # ${{ }} is the workflow's expression, not shell
printf 'jobs:\n  a:\n    outputs:\n      dead-code: ${{ steps.dead-code.outputs.result }}\n\n      other: x\n    steps:\n      - id: dead-code\n        run: echo ${{ steps.dead-code.outputs.x }}\n' >"$R/.github/workflows/gate.yml"
commit_all "$R"
expect "a dead-code output and step id don't count for Go" 1 "$D" "$R"

# An apostrophe in a plain YAML value opens no quote, so the comment after it
# is still a comment.
dc_ts_go "pnpm knip"
printf 'jobs:\n  a:\n    steps:\n      - run: pnpm knip\n        with:\n          note: the team'"'"'s run # make dead-code later\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "a comment after an apostrophe in a plain value doesn't count for Go" 1 "$D" "$R"
for cmd in "pnpm knip; echo don't # make dead-code" "pnpm knip; echo 'it is # open # make dead-code"; do
  dc_ts_go "$cmd"
  expect "a comment after a quote that opens nothing doesn't count for Go: $cmd" 1 "$D" "$R"
done
dc_ts_go "echo \"it's\" # note && make dead-code"
expect "a comment after a closed quote holding an apostrophe is still dropped" 1 "$D" "$R"
dc_ts_go "echo \"it's #1\" && make dead-code"
expect "an apostrophe inside double quotes keeps the # in them" 0 "$D" "$R"

# Reading or setting an output named dead-code isn't a checker.
dc_ts_go "pnpm knip"
# shellcheck disable=SC2016 # ${{ }} is the workflow's expression, not shell
printf 'jobs:\n  scan:\n    outputs:\n      dead-code: ${{ steps.check.outputs.dead-code }}\n    steps:\n      - id: check\n        run: pnpm knip\n  report:\n    needs: scan\n    steps:\n      - run: echo "${{ needs.scan.outputs.dead-code }}"\n      - run: echo ${{ steps.check.outputs.dead-code }}\n      - run: echo "dead-code=true" >> "$GITHUB_OUTPUT"\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "reading or setting a dead-code output doesn't count for Go" 1 "$D" "$R"

# A job whose id is outputs is a job, not an outputs: block.
dc_ts_go "pnpm knip"
printf 'jobs:\n  lint:\n    steps:\n      - run: pnpm knip\n  outputs:\n    runs-on: x\n    outputs:\n      dead-code: x\n    steps:\n      - run: make dead-code\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "a job whose id is outputs is read" 0 "$D" "$R"

dc_repo
mkdir -p "$R/café/app"
printf '{ "name": "app", "scripts": { "build": "x" } }\n' >"$R/café/app/package.json"
commit_all "$R"
expect "package in a non-ASCII folder is still checked" 1 "$D" "$R"

new_repo "$R"
printf '[package]\nname = "svc"\n' >"$R/Cargo.toml"
commit_all "$R"
expect "unknown stack is a note" 0 "$D" "$R"
grep -q "note: Cargo.toml" "$WORK/out" || { FAILS=$((FAILS + 1)); echo "FAIL: no note for Cargo.toml"; cat "$WORK/out"; }

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "repo with no code" 0 "$D" "$R"
expect "dead code check outside a git checkout" 2 "$D" "$WORK/artifacts"

# check-swift-modules.sh, with a stub swift that prints the stub-dump.json in
# the package's folder, and with the real swift when it's installed.
S="$CHECKS/check-swift-modules.sh"
in_dir() { (cd "$1" && shift && "$@"); }
# A dump-package target: sm_target <name> <type> <safe 0|1> [dependency...]
sm_target() {
  local name=$1 type=$2 safe=$3 deps="" d settings="[]"
  shift 3
  for d in "$@"; do deps="$deps${deps:+,}{\"byName\":[\"$d\",null]}"; done
  [ "$safe" = 1 ] && settings='[{"kind":{"unsafeFlags":{"_0":["-application-extension"]}},"tool":"swift"}]'
  printf '{"name":"%s","type":"%s","dependencies":[%s],"settings":%s,"resources":[],"exclude":[]}' "$name" "$type" "$deps" "$settings"
}
# sm_dump <dir> <target json>...: a manifest with those targets and a
# product for each regular one
sm_dump() {
  local dir=$1 targets products
  shift
  mkdir -p "$dir"
  targets=$(printf '%s,' "$@"); targets="[${targets%,}]"
  products=$(echo "$targets" | jq -c '[.[] | select(.type == "regular") | {name, targets: [.name], type: {library: ["automatic"]}, settings: []}]')
  printf '{"name":"Modules","products":%s,"targets":%s,"toolsVersion":{"_version":"5.9.0"}}\n' "$products" "$targets" >"$dir/stub-dump.json"
}
cat >"$BIN/swift" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "package dump-package" ] || { echo "stub swift: $*" >&2; exit 64; }
[ -f stub-dump.json ] || { echo "error: Could not find Package.swift" >&2; exit 1; }
cat stub-dump.json
STUB
chmod +x "$BIN/swift"
good_modules() { # good_modules: a repo whose package follows the rules
  new_repo "$R"
  sm_dump "$R/Modules" \
    "$(sm_target Core regular 1)" \
    "$(sm_target Keychain regular 1 Core)" \
    "$(sm_target KeychainLive regular 0 Keychain)" \
    "$(sm_target ShareFeature regular 1 Core Keychain)" \
    "$(sm_target SettingsFeature regular 0 Core KeychainLive)" \
    "$(sm_target AppRoot regular 0 ShareFeature SettingsFeature)" \
    "$(sm_target CoreTesting regular 1 Core)" \
    "$(sm_target CoreTests test 0 Core CoreTesting)" \
    "$(sm_target KeychainTests test 0 Keychain)" \
    "$(sm_target KeychainLiveTests test 0 KeychainLive)" \
    "$(sm_target ShareFeatureTests test 0 ShareFeature CoreTesting)" \
    "$(sm_target SettingsFeatureTests test 0 SettingsFeature)" \
    "$(sm_target AppRootTests test 0 AppRoot)"
  echo '// swift-tools-version:5.9' >"$R/Modules/Package.swift"
  cat >"$R/project.yml" <<'YML'
name: App
packages:
  Modules:
    path: Modules
targets:
  App:
    type: application
    dependencies:
      - package: Modules
        product: AppRoot
  ShareExtension:
    dependencies:
      - package: Modules
        products:
          - ShareFeature
          - Core
    type: app-extension
  Widget:
    type: "app-extension"
    dependencies:
      - package: Modules
        products: [Core, Keychain]   # shared data
      - target: App
YML
  commit_all "$R"
}

good_modules
expect "modules that follow the rules" 0 in_dir "$R" "$S"
expect_out "checks an extension's block list of products" "app extension ShareExtension links ShareFeature, which is extension-safe"
expect_out "checks an extension's inline list of products" "app extension Widget links Keychain, which is extension-safe"
expect "a package named on the command line" 0 in_dir "$R" "$S" Modules

good_modules
sm_dump "$R/Modules" "$(sm_target Core regular 1 KeychainLive)" "$(sm_target KeychainLive regular 0)" \
  "$(sm_target CoreTests test 0 Core)" "$(sm_target KeychainLiveTests test 0 KeychainLive)"
commit_all "$R"
expect "extension-safe module on an unsafe one" 1 in_dir "$R" "$S"
expect_out "names the unsafe dependency" "extension-safe module Core depends on KeychainLive"

good_modules
sm_dump "$R/Modules" "$(sm_target ShareFeature regular 1 SettingsFeature)" "$(sm_target SettingsFeature regular 1)" \
  "$(sm_target AppRoot regular 0 ShareFeature)"
commit_all "$R"
expect "feature on a feature" 1 in_dir "$R" "$S"
expect_out "names the feature dependency" "ShareFeature depends on feature module SettingsFeature"
if grep -q "AppRoot depends" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: a Root module may depend on features"; else PASS=$((PASS + 1)); fi
expect_out "notes a module with no test target" "note: Modules: AppRoot has no test target named AppRootTests"

good_modules
sm_dump "$R/Modules" "$(sm_target Core regular 1 CoreTesting)" "$(sm_target CoreTesting regular 1)" \
  "$(sm_target CoreTests test 0 Core CoreTesting)"
commit_all "$R"
expect "shipping module on a Testing module" 1 in_dir "$R" "$S"
expect_out "names the Testing dependency" "Core depends on CoreTesting"

good_modules
sed 's/product: AppRoot/product: SettingsFeature/; s/ShareFeature$/SettingsFeature/' "$R/project.yml" >"$R/p" && mv "$R/p" "$R/project.yml"
commit_all "$R"
expect "app extension linking an unsafe product" 1 in_dir "$R" "$S"
expect_out "names the extension and module" "app extension ShareExtension links SettingsFeature, whose module SettingsFeature isn't compiled with -application-extension"
if grep -q "extension App links" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: the app target isn't an extension"; else PASS=$((PASS + 1)); fi

good_modules
printf 'name: App\ninclude:\n  - targets.yml\npackages:\n  Mods:\n    path: ./Modules/\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - package: Mods\n' >"$R/project.yml"
commit_all "$R"
expect "extension linking a product the package lacks" 0 in_dir "$R" "$S"
expect_out "notes the missing product" "Ext links Mods, which Modules/Package.swift doesn't declare as a product"
expect_out "notes an include" "project.yml includes other files"

good_modules
sm_dump "$R/Modules" "$(sm_target Core regular 1 CoreMacros VendorSDK)" "$(sm_target CoreMacros macro 0)" \
  "$(sm_target VendorSDK binary 0)" "$(sm_target CoreTests test 0 Core)"
commit_all "$R"
expect "extension-safe module on a macro and a binary target" 0 in_dir "$R" "$S"
expect_out "notes the binary target for review" "extension-safe module Core depends on VendorSDK, a binary or system target"
if grep -q "depends on CoreMacros" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: a macro target isn't a module to check"; else PASS=$((PASS + 1)); fi

good_modules
sm_dump "$R/Modules" "$(sm_target ShareFeature regular 1)" "$(sm_target ShareFeatureTesting regular 1 ShareFeature)" \
  "$(sm_target ShareFeatureTests test 0 ShareFeature ShareFeatureTesting)"
commit_all "$R"
expect "a feature's Testing module on the feature" 0 in_dir "$R" "$S"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Ext:\n    dependencies:\n    - package: Modules\n      products:\n      - ShareFeature\n      - SettingsFeature\n    type: app-extension\n' >"$R/project.yml"
commit_all "$R"
expect "dependencies listed at the key's indent" 1 in_dir "$R" "$S"
expect_out "reads each product of a compact list" "app extension Ext links SettingsFeature, whose module SettingsFeature isn't"
expect_out "and the first product" "app extension Ext links ShareFeature, which is extension-safe"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Ext:\n    type: app-extension\n    dependencies: [{package: Modules, product: SettingsFeature}]\n' >"$R/project.yml"
commit_all "$R"
expect "dependencies in flow style" 0 in_dir "$R" "$S"
expect_out "notes what it can't read" "note: project.yml: Ext has a dependency in flow style"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - {package: Modules, product: SettingsFeature}\n' >"$R/project.yml"
commit_all "$R"
expect "a dependency written as a flow mapping" 0 in_dir "$R" "$S"
expect_out "notes the flow mapping" "note: project.yml: Ext has a dependency in flow style"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargetTemplates:\n  Extension:\n    type: app-extension\ntargets:\n  App:\n    type: application\n    dependencies:\n      - package: Modules\n  Ext:\n    templates: [Extension]\n' >"$R/project.yml"
commit_all "$R"
expect "a target typed by a template" 0 in_dir "$R" "$S"
expect_out "notes the template" "note: project.yml: Ext uses templates:, which this check doesn't read"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  App:\n    type: application\n    dependencies:\n      - package: Modules\n  Ext:\n    type: app-extension\n' >"$R/project.yml"
commit_all "$R"
expect "an extension with no package link" 0 in_dir "$R" "$S"
expect_out "notes the extension" "note: project.yml: app extension Ext links no package this check could read"

good_modules
printf 'packages:\n  Modules: {path: Modules}\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - package: Modules\n        products: [\n          Core,\n          SettingsFeature\n        ]\n' >"$R/project.yml"
commit_all "$R"
expect "a flow package entry and a products list over several lines" 1 in_dir "$R" "$S"
expect_out "reads the flow package entry and every listed product" "app extension Ext links SettingsFeature, whose module SettingsFeature isn't"
expect_out "and the first listed product" "app extension Ext links Core, which is extension-safe"

good_modules
printf 'packages:\n  Modules: {path: Modules}\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - package: Modules\n        products: [ # shared [models]\n          Core,  # the [core] one\n          SettingsFeature\n        ]\n' >"$R/project.yml"
commit_all "$R"
expect "a bracket in a comment doesn't end a products list" 1 in_dir "$R" "$S"
expect_out "reads the product after the comment" "app extension Ext links SettingsFeature, whose module SettingsFeature isn't"

good_modules
printf 'packages:\n  Modules: {path: Modules}\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - package: Modules\n        products:\n          [ Core,  # the [core] one\n          SettingsFeature ]\n' >"$R/project.yml"
commit_all "$R"
expect "a bracket in a comment doesn't end a products list opened on the next line" 1 in_dir "$R" "$S"
expect_out "reads the product after the comment, list on the next line" "app extension Ext links SettingsFeature, whose module SettingsFeature isn't"

good_modules
printf 'packages: {Modules: {path: Modules}}\ntargets:\n  Ext:\n    type: app-extension\n' >"$R/project.yml"
commit_all "$R"
expect "a packages section on one line" 0 in_dir "$R" "$S"
expect_out "notes the packages section" "note: project.yml has packages: but no entry with a path this check could read"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Ext: {type: app-extension, dependencies: [{package: Modules, product: SettingsFeature}]}\n' >"$R/project.yml"
commit_all "$R"
expect "a target on one line" 0 in_dir "$R" "$S"
expect_out "notes the target" "note: project.yml: Ext is written in flow style"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\nextbase: &extbase\n  type: app-extension\ntargets:\n  Ext:\n    <<: *extbase\n    dependencies:\n      - package: Modules\n        product: SettingsFeature\n' >"$R/project.yml"
commit_all "$R"
expect "a target whose type comes from a merge key" 0 in_dir "$R" "$S"
expect_out "notes the unread type" "note: project.yml: Ext has no type this check could read"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - package: Modules\n        products:\n          [Core, SettingsFeature]\n' >"$R/project.yml"
commit_all "$R"
expect "a products flow list on the next line" 1 in_dir "$R" "$S"
expect_out "reads that list" "app extension Ext links SettingsFeature, whose module SettingsFeature isn't"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets: {Ext: {type: app-extension}}\n' >"$R/project.yml"
commit_all "$R"
expect "a targets section on one line" 0 in_dir "$R" "$S"
expect_out "notes the targets section" "note: project.yml lists targets: in flow style"

good_modules
printf 'packages:\n  Pkgs: {url: https://example.invalid/x, from: 1.0.0}\ntargets:\n  Ext:\n    type: app-extension\n' >"$R/project.yml"
commit_all "$R"
expect "a spec whose packages have no path" 0 in_dir "$R" "$S"
expect_out "notes it" "note: project.yml has packages: but no entry with a path this check could read"

good_modules
printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Ext:\n    type: app-extension\n    dependencies:\n      - package: Modules\n        products:\n          - Core\n          - SettingsFeature # settings screen\n' >"$R/project.yml"
commit_all "$R"
expect "a commented product in a block list" 1 in_dir "$R" "$S"
expect_out "still fails the unsafe product" "app extension Ext links SettingsFeature, whose module SettingsFeature isn't"
if grep -q "links #\|links settings\|links screen" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: a comment's words aren't products"; else PASS=$((PASS + 1)); fi

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "repo with no package" 1 in_dir "$R" "$S"
expect "outside a git checkout" 2 in_dir "$WORK/artifacts" "$S"
good_modules
echo '{' >"$R/Modules/stub-dump.json"
expect "manifest that doesn't parse" 1 in_dir "$R" "$S"
rm "$R/Modules/stub-dump.json"
expect "manifest that swift can't read" 1 in_dir "$R" "$S"

# The real swift: dump-package's JSON, and an unsafe flag in a package that
# another depends on by path, which SwiftPM allows.
if [ -n "$REAL_SWIFT" ]; then
  new_repo "$R"
  mkdir -p "$R/Modules/Sources/Core" "$R/Modules/Sources/CoreLive" "$R/Modules/Sources/ShareFeature" \
    "$R/Modules/Tests/CoreTests" "$R/Modules/Tests/ShareFeatureTests" "$R/Modules/Tests/CoreLiveTests" \
    "$R/Host/Sources/Host"
  cat >"$R/Modules/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription

let extensionSafe: [SwiftSetting] = [.unsafeFlags(["-application-extension"])]

let package = Package(
    name: "Modules",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "CoreLive", targets: ["CoreLive"]),
        .library(name: "ShareFeature", targets: ["ShareFeature"]),
    ],
    targets: [
        .target(name: "Core", swiftSettings: extensionSafe),
        .target(name: "CoreLive", dependencies: ["Core"]),
        .target(name: "ShareFeature", dependencies: [.target(name: "Core")], swiftSettings: extensionSafe),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "CoreLiveTests", dependencies: ["CoreLive"]),
        .testTarget(name: "ShareFeatureTests", dependencies: ["ShareFeature"]),
    ]
)
SWIFT
  echo 'public struct Item { public init() {} }' >"$R/Modules/Sources/Core/Core.swift"
  echo 'import Core
public func liveItem() -> Item { Item() }' >"$R/Modules/Sources/CoreLive/CoreLive.swift"
  echo 'import Core
public func shareItem() -> Item { Item() }' >"$R/Modules/Sources/ShareFeature/ShareFeature.swift"
  cat >"$R/Host/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Host",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../Modules")],
    targets: [.executableTarget(name: "Host", dependencies: [.product(name: "ShareFeature", package: "Modules")])]
)
SWIFT
  echo 'import ShareFeature
_ = shareItem()' >"$R/Host/Sources/Host/main.swift"
  printf 'packages:\n  Modules:\n    path: Modules\ntargets:\n  Share:\n    type: app-extension\n    dependencies:\n      - package: Modules\n        product: ShareFeature\n' >"$R/project.yml"
  commit_all "$R"
  RSWIFT_PATH="$(dirname "$REAL_SWIFT"):$PATH"
  real_swift() { PATH="$RSWIFT_PATH" "$@"; }
  expect "real swift: modules that follow the rules" 0 real_swift in_dir "$R" "$S" Modules
  expect_out "real swift: reads the unsafe flag" "Modules: ShareFeature is extension-safe"
  expect_out "real swift: reads an extension's product" "app extension Share links ShareFeature, which is extension-safe"
  sed 's/dependencies: \[.target(name: "Core")\]/dependencies: ["Core", "CoreLive"]/' "$R/Modules/Package.swift" >"$R/p" && mv "$R/p" "$R/Modules/Package.swift"
  commit_all "$R"
  expect "real swift: extension-safe module on an unsafe one" 1 real_swift in_dir "$R" "$S" Modules
  expect_out "real swift: names the unsafe dependency" "extension-safe module ShareFeature depends on CoreLive"
  git -C "$R" checkout -q HEAD~1 -- Modules/Package.swift
  expect "real swift: a package may use an unsafe flag in a package it depends on by path" 0 \
    real_swift swift build --package-path "$R/Host" -q
else
  echo "skipped: check-swift-modules.sh with the real swift (not installed)"
fi

# check-apple-warnings.sh, with made-up build logs and a stub xcrun that serves
# the bundle's own tests.json and <test>.json, in xcresulttool's shape.
B="$CHECKS/check-apple-warnings.sh"
R="$WORK/warnings"
new_repo "$R"
R=$(git -C "$R" rev-parse --show-toplevel)
mkdir -p "$R/App/Assets.xcassets/Icon.appiconset" "$R/build/SourcePackages/checkouts/Lib" "$WORK/xcbin"
echo code >"$R/App/Store.swift"
echo code >"$R/App/Clean.swift"
echo '{}' >"$R/App/Assets.xcassets/Icon.appiconset/Contents.json"
commit_all "$R"
cat >"$WORK/xcbin/xcrun" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null # a real tool may read its input, which must not eat the list of tests
[ "$1 $2 $3 $5" = "xcresulttool get test-results --path" ] || exit 64
case "$4" in
  tests) cat "$6/tests.json" ;;
  test-details) [ "$7" = --test-id ] && cat "$6/$(echo "$8" | tr '/' '-').json" ;;
  *) exit 64 ;;
esac
STUB
chmod +x "$WORK/xcbin/xcrun"
warnings() { (cd "$R" && PATH="$WORK/xcbin:$PATH" "$B" "$@"); }

L="$WORK/build.log"
cat >"$L" <<LOG
$R/App/Store.swift:7:1: warning: conformance to 'Sendable' must occur in the same source file as class 'Store'
$R/App/Store.swift:7:1: warning: conformance to 'Sendable' must occur in the same source file as class 'Store'
    | \`- warning: conformance to 'Sendable' must occur in the same source file as class 'Store'
$R/App/Main.storyboard:5K4-7b-iYg: warning: This label is clipped
$R/App/Assets.xcassets: warning: The app icon set "Icon" has an unassigned child.
$R/build/SourcePackages/checkouts/Lib/Lib.swift:1:1: warning: a package's warning
$R/App/Clean.swift:3:1: error: an error
/elsewhere/Other.swift:1:1: warning: a file outside the repo
${R}2/Other.swift:1:1: warning: a repo whose name starts the same
2026-12-20 07:21:41.031 appintentsmetadataprocessor[1:2] warning: Metadata extraction skipped
ld: warning: object file was built for a newer version
LOG
touch -t 202001010000 "$R/App/Store.swift" "$R/App/Clean.swift" "$R/App/Assets.xcassets/Icon.appiconset/Contents.json"
touch -t 202101010000 "$WORK/before"
expect "warnings: a compiler warning fails" 1 warnings --log "$L" --exclude ./build/
expect_out "warnings: listed once, by its path in the repo" "FAIL: App/Store.swift:7:1: warning: conformance"
expect_out "warnings: a storyboard object's warning" "FAIL: App/Main.storyboard:5K4-7b-iYg: warning:"
expect_out "warnings: a whole file's warning" "FAIL: App/Assets.xcassets: warning:"
expect_out "warnings: only the repo's own, once each" "3 compiler and 0 runtime warnings."
expect "warnings: touches the file that warned" 0 test "$R/App/Store.swift" -nt "$WORK/before"
expect "warnings: touches the files in a folder that warned" 0 test "$R/App/Assets.xcassets/Icon.appiconset/Contents.json" -nt "$WORK/before"
expect "warnings: leaves other files" 1 test "$R/App/Clean.swift" -nt "$WORK/before"
expect "warnings: a package's count unless its folder is excluded" 1 warnings --log "$L"
expect_out "warnings: a package's warning" "FAIL: build/SourcePackages/checkouts/Lib/Lib.swift:1:1"
grep -v "^$R/App/.*warning" "$L" >"$WORK/clean.log"
expect "warnings: a clean build passes" 0 warnings --log "$WORK/clean.log" --exclude build
printf '%s/App/Assets.xcassets:./Hero Image.imageset/[universal][][1x]: warning: no file\n' "$R" >"$WORK/item.log"
touch -t 202001010000 "$R/App/Assets.xcassets/Icon.appiconset/Contents.json"
expect "warnings: a catalog item with a space in its name" 1 warnings --log "$WORK/item.log"
expect_out "warnings: names the catalog item" "FAIL: App/Assets.xcassets:./Hero Image.imageset/[universal][][1x]: warning: no file"
expect "warnings: touches the catalog of an item that warned" 0 test "$R/App/Assets.xcassets/Icon.appiconset/Contents.json" -nt "$WORK/before"
touch -t 202001010000 "$R/App/Clean.swift"
ln -s Clean.swift "$R/App/Linked.swift"
printf '%s/App/Linked.swift:1:1: warning: x\n' "$R" >"$WORK/linked.log"
expect "warnings: a file that is a symlink" 1 warnings --log "$WORK/linked.log"
expect "warnings: touches the file a symlink leads to" 0 test "$R/App/Clean.swift" -nt "$WORK/before"
printf '%s/App/Store.swift:7:1: warning: caf\351 \r\n' "$R" >"$WORK/latin1.log"
expect "warnings: a log that isn't valid UTF-8" 1 warnings --log "$WORK/latin1.log"
ln -s "$R" "$WORK/warnings-link"
printf '%s/App/Store.swift:7:1: warning: built by a symlinked path\n' "$WORK/warnings-link" >"$WORK/link.log"
expect "warnings: a build by a symlinked path" 1 in_dir "$WORK/warnings-link" "$B" --log "$WORK/link.log"
expect_out "warnings: a symlinked path is the repo's" "FAIL: App/Store.swift:7:1: warning: built by"

# A log or bundle it can't read is never a pass, and the rest is still listed.
expect "warnings: no logs or bundles" 2 warnings --exclude build
expect "warnings: --log with no file" 2 warnings --log
expect "warnings: an unknown option" 2 warnings --logs "$L"
expect "warnings: a missing log" 2 warnings --log "$WORK/gone.log" --log "$L"
expect_out "warnings: names the missing log" "can't read: $WORK/gone.log"
expect_out "warnings: lists the other log's warnings" "FAIL: App/Store.swift:7:1"
: >"$WORK/empty.log"
expect "warnings: an empty log" 2 warnings --log "$WORK/empty.log"
expect_out "warnings: says why a log may be empty" "empty log (was xcodebuild run with -quiet?): $WORK/empty.log"
expect "warnings: a missing bundle" 2 warnings --log "$WORK/clean.log" --exclude build --results "$WORK/gone.xcresult"

X="$WORK/Unit.xcresult"
mkdir "$X" "$WORK/Clean.xcresult" "$WORK/Odd.xcresult"
cat >"$X/tests.json" <<'JSON'
{"testNodes": [{"nodeType": "Unit test bundle", "name": "AppTests", "children": [
  {"nodeType": "Test Case", "name": "views()", "nodeIdentifier": "RootViewTests/views()", "children": [
    {"nodeType": "Runtime Warning", "name": "Multiple Runtime Warnings"}]},
  {"nodeType": "Test Case", "name": "launch()", "nodeIdentifier": "AppTests/launch()", "children": [
    {"nodeType": "Runtime Warning", "name": "Thread running at User-interactive"}]},
  {"nodeType": "Test Case", "name": "odd()", "nodeIdentifier": "AppTests/odd()", "children": [
    {"nodeType": "Runtime Warning", "name": "Multiple Runtime Warnings"}]},
  {"nodeType": "Test Case", "name": "clean()", "nodeIdentifier": "AppTests/clean()"}]}]}
JSON
cat >"$X/RootViewTests-views().json" <<JSON
{"testRuns": [{"nodeType": "Test Case Run", "name": "run", "children": [
  {"nodeType": "Runtime Warning", "name": "Accessing State's value outside of being installed on a View.",
   "sourceLocation": {"filePath": "$R/AppTests/RootViewTests.swift", "lineNumber": 30}},
  {"nodeType": "Runtime Warning", "name": "Accessing Environment's value outside of being installed on a View.",
   "children": [{"nodeType": "Source Code Reference", "name": "here",
     "sourceLocation": {"filePath": "$R/AppTests/RootViewTests.swift", "lineNumber": 34}}]}]}]}
JSON
printf '%s\n' '{"testRuns": [{"children": [{"nodeType": "Runtime Warning", "name": "Thread running at User-interactive\nwaiting on a lower QoS thread"}]}]}' >"$X/AppTests-launch().json"
echo '{"testRuns": []}' >"$X/AppTests-odd().json"
echo '{"testNodes": [{"nodeType": "Test Case", "name": "a()", "nodeIdentifier": "A/a()"}]}' >"$WORK/Clean.xcresult/tests.json"
echo '{"tests": []}' >"$WORK/Odd.xcresult/tests.json"
expect "warnings: runtime warnings fail" 1 warnings --results "$X"
expect_out "warnings: read from the test's details, with the place" "FAIL: RootViewTests/views(): Accessing State's value outside of being installed on a View. (AppTests/RootViewTests.swift:30)"
expect_out "warnings: a place given in a child node" "(AppTests/RootViewTests.swift:34)"
expect_out "warnings: one with no place, on one line" "FAIL: AppTests/launch(): Thread running at User-interactive waiting on a lower QoS thread"
expect_out "warnings: a marked test whose details show none" "FAIL: AppTests/odd(): a runtime warning its details don't show"
expect_out "warnings: runtime warnings counted" "0 compiler and 4 runtime warnings."
expect "warnings: a bundle with none passes" 0 warnings --results "$WORK/Clean.xcresult" --log "$WORK/clean.log" --exclude build
expect "warnings: a bundle in a shape it doesn't know" 2 warnings --results "$WORK/Odd.xcresult"
mkdir "$WORK/Outside.xcresult" "$WORK/Empty.xcresult"
cat >"$WORK/Outside.xcresult/tests.json" <<'JSON'
{"testNodes": [{"nodeType": "Unit test bundle", "name": "AppTests", "children": [
  {"nodeType": "Runtime Warning", "name": "a warning under the bundle"},
  {"nodeType": "Test Suite", "name": "S", "children": [
    {"nodeType": "Runtime Warning", "name": "Multiple Runtime Warnings"},
    {"nodeType": "Test Case", "name": "a()", "nodeIdentifier": "S/a()"}]}]}]}
JSON
: >"$WORK/Empty.xcresult/tests.json"
expect "warnings: runtime warnings outside a test" 1 warnings --results "$WORK/Outside.xcresult"
expect_out "warnings: one under the test bundle" "FAIL: outside a test: a warning under the bundle"
expect_out "warnings: several under a suite" "FAIL: outside a test: Multiple Runtime Warnings"
expect "warnings: a bundle whose tests come back empty" 2 warnings --results "$WORK/Empty.xcresult"
rm "$X/AppTests-launch().json"
expect "warnings: a test's details that can't be read" 2 warnings --results "$X"
expect_out "warnings: names the test it can't read" "can't read: the details of AppTests/launch()"

# check-copies.sh, with a stub fetch that serves this plugin's own files by
# their path under plugins/engineering/, and fails for any other address.
C="$CHECKS/check-copies.sh"
FETCH="$WORK/fetch"
cat >"$FETCH" <<STUB
#!/usr/bin/env bash
p=\${1#https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/}
[ "\$p" != "\$1" ] && [ -f "$HERE/../\$p" ] && cat "$HERE/../\$p"
STUB
chmod +x "$FETCH"
R="$WORK/copies"
git init -q "$R"
mkdir -p "$R/scripts/engineering" "$R/.github/scripts"
cp "$CHECKS/check-actions-pinned.sh" "$R/scripts/engineering/"
cp "$HERE/../templates/github/scripts/review-gate.cjs" "$R/.github/scripts/"
printf '#!/usr/bin/env bash\n# The repo'"'"'s own check.\n' >"$R/scripts/engineering/check-lfs.sh"
expect "copies that match their source pass" 0 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^current: .github/scripts/review-gate.cjs' "$WORK/out" && ! grep -q 'check-lfs' "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies lists copies and skips the repo's own files"; sed 's/^/    /' "$WORK/out"
fi
sed -i.bak 's/^const STATUS_CONTEXT = .*/const STATUS_CONTEXT = "x";/' "$R/.github/scripts/review-gate.cjs"
expect "a copy that differs from its source fails" 1 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^differs: .github/scripts/review-gate.cjs (-1 +1 lines, pins and line endings ignored; source https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/templates/github/scripts/review-gate.cjs)' "$WORK/out" \
  && grep -q '^    --- https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/templates/github/scripts/review-gate.cjs$' "$WORK/out" \
  && grep -q '^    +++ .github/scripts/review-gate.cjs$' "$WORK/out" \
  && grep -q '^    -const STATUS_CONTEXT = "review-gate";$' "$WORK/out" \
  && grep -q '^    +const STATUS_CONTEXT = "x";$' "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies names the differing copy and prints its diff"; sed 's/^/    /' "$WORK/out"
fi
cp "$HERE/../templates/github/scripts/review-gate.cjs" "$R/.github/scripts/"
# Pinning each action, as the setup docs say, and Dependabot's later moves of
# the pin and its version comment, aren't differences.
mkdir -p "$R/.github/workflows"
sed -E 's/@[0-9a-f]{40} # v([0-9]+)[.0-9]*/@0123456789abcdef0123456789abcdef01234567 # v\1.98.99/' "$HERE/../templates/engineering-checks.yml" >"$R/.github/workflows/engineering-checks.yml"
if grep -q '@0123456789abcdef0123456789abcdef01234567 # v' "$R/.github/workflows/engineering-checks.yml"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: the pinned-copy fixture pins an action"
fi
expect "a copy with its actions pinned passes" 0 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^current: .github/workflows/engineering-checks.yml' "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies ignores action pins"; sed 's/^/    /' "$WORK/out"
fi
# One real change in a pinned copy: the count and the printed diff both leave
# the pins out, so the diff shows that one change.
sed -i.bak 's/^name: .*/name: Renamed checks/' "$R/.github/workflows/engineering-checks.yml"
expect "a pinned copy with one change fails" 1 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^differs: .github/workflows/engineering-checks.yml (-1 +1 lines' "$WORK/out" \
  && [ "$(grep -cE '^    [-+][^-+]' "$WORK/out")" = 2 ] && ! grep -q '0123456789abcdef' "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies prints the diff with pins left out"; sed 's/^/    /' "$WORK/out"
fi
# A copy checked out with CRLF line endings matches.
rm -rf "$R/.github/workflows"
awk '{ printf "%s\r\n", $0 }' "$HERE/../templates/github/scripts/review-gate.cjs" >"$R/.github/scripts/review-gate.cjs"
expect "a copy with CRLF line endings passes" 0 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^current: .github/scripts/review-gate.cjs' "$WORK/out" && grep -q "$(printf '\r')" "$R/.github/scripts/review-gate.cjs"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies ignores CRLF line endings"; sed 's/^/    /' "$WORK/out"
fi
cp "$HERE/../templates/github/scripts/review-gate.cjs" "$R/.github/scripts/"
sed -i.bak 's#checks/check-actions-pinned.sh#checks/gone.sh#' "$R/scripts/engineering/check-actions-pinned.sh"
expect "a source that can't be read fails with 2" 2 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
expect "a folder outside git fails with 2" 2 bash "$C" "$WORK/bin"
cp "$CHECKS/check-actions-pinned.sh" "$R/scripts/engineering/"
# A Source: line can't name other content, or carry anything a pasted
# command would run.
# shellcheck disable=SC2016 # ${IFS} is part of the bad address, not shell
for bad in \
  'https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/check-actions-pinned.sh#;touch${IFS}'"$WORK"'/PWNED' \
  'https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/../../../other/repo/main/x.sh' \
  'https://raw.githubusercontent.com/ky1ejs/kstack/0123abc/plugins/engineering/checks/check-actions-pinned.sh' \
  'https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/checks/x.sh;id'; do
  sed -i.bak "2s|.*|# Source: $bad. check-copies.sh compares a repo's copy with it.|" "$R/scripts/engineering/check-actions-pinned.sh"
  expect "a Source: line that isn't a plain address on main fails with 2 ($bad)" 2 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
  if grep -q '^bad source: scripts/engineering/check-actions-pinned.sh' "$WORK/out" && [ ! -e "$WORK/PWNED" ]; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1)); echo "FAIL: check-copies refuses $bad"; sed 's/^/    /' "$WORK/out"
  fi
done
cp "$CHECKS/check-actions-pinned.sh" "$R/scripts/engineering/"
cp "$HERE/../templates/github/scripts/review-gate.cjs" "$R/.github/scripts/"
rm -f "$R"/scripts/engineering/*.bak "$R"/.github/scripts/*.bak
# The Engineering rules line in the repo's agent guidance.
grep -E '^- Engineering rules:' "$HERE/../README.md" | head -n 1 >"$R/AGENTS.md"
expect "a current Engineering rules line passes" 0 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^current: AGENTS.md (Engineering rules line)' "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies reports a current Engineering rules line"; sed 's/^/    /' "$WORK/out"
fi
# shellcheck disable=SC2016 # the backticks are literal Markdown
printf -- '- Engineering rules: before you start a project, write or change code, or review a pull request, read the `engineering` skill.\n' >"$R/AGENTS.md"
mkdir -p "$R/app"; cp "$R/AGENTS.md" "$R/app/CLAUDE.md"
expect "an old Engineering rules line fails" 1 env CHECK_COPIES_FETCH="$FETCH" bash "$C" "$R"
if grep -q '^differs: AGENTS.md (Engineering rules line' "$WORK/out" && grep -q '^differs: app/CLAUDE.md (Engineering rules line' "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies names each old Engineering rules line"; sed 's/^/    /' "$WORK/out"
fi
# A README that can't be read is said, not taken as a match.
grep -E '^- Engineering rules:' "$HERE/../README.md" | head -n 1 >"$R/AGENTS.md"
# shellcheck disable=SC2016 # $1 is the stub's argument
printf '#!/usr/bin/env bash\ncase "$1" in *README.md) exit 1 ;; esac\nexec %q "$1"\n' "$FETCH" >"$WORK/fetch-noreadme"; chmod +x "$WORK/fetch-noreadme"
expect "an unreadable README fails with 2" 2 env CHECK_COPIES_FETCH="$WORK/fetch-noreadme" bash "$C" "$R"
if grep -q "^can't read: the Engineering rules line for AGENTS.md" "$WORK/out"; then
  PASS=$((PASS + 1))
else
  FAILS=$((FAILS + 1)); echo "FAIL: check-copies says when the README can't be read"; sed 's/^/    /' "$WORK/out"
fi
rm -rf "$R/AGENTS.md" "$R/app"

# check-github-repo.sh, with a stub gh that serves fixture files. A path the
# fixture has no file for answers 404; a file named <key>.403 answers 403.
G="$CHECKS/check-github-repo.sh"
FIX="$WORK/gh"
cat >"$BIN/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$FIX/calls"
[ "$1" = api ] || { echo "stub gh: only api" >&2; exit 1; }
# A write: record the body it was sent, and fail where FAIL_WRITE matches.
if [ "$2" = -X ]; then
  case "$*" in *"--input -") cat >"$FIX/sent" ;; esac
  # A ruleset write makes the branch's rules what rules-after holds, if a test set it.
  case "$4" in */rulesets*) [ ! -f "$FIX/rules-after" ] || cp "$FIX/rules-after" "$FIX/repos_o_r_rules_branches_main" ;; esac
  if [ -n "${FAIL_WRITE:-}" ]; then case "$4" in *"$FAIL_WRITE"*) echo "gh: Forbidden (HTTP 403)" >&2; exit 1 ;; esac; fi
  exit 0
fi
key=$(printf '%s' "$2" | sed 's#[/?&=]#_#g')
# Like gh, it prints an error's body on standard output.
if [ -f "$FIX/$key.403" ]; then echo '{"message": "Forbidden", "status": "403"}'; echo "gh: Forbidden (HTTP 403)" >&2; exit 1; fi
if [ -f "$FIX/$key" ]; then
  cat "$FIX/$key"
  # A test can have a path answer its first read only.
  [ ! -f "$FIX/read-once-${key#repos_o_r_branches_}" ] || mv "$FIX/$key" "$FIX/$key.403"
  exit 0
fi
echo '{"message": "Not Found", "status": "404"}'
echo "gh: Not Found (HTTP 404)" >&2
exit 1
STUB
chmod +x "$BIN/gh"
export FIX
fix() { printf '%s' "$2" >"$FIX/$(printf '%s' "$1" | sed 's#[/?&=]#_#g')"; }
fix_file() { # fix_file <path in repo> <text>
  fix "repos/o/r/contents/$1?ref=main" "{\"content\": \"$(printf '%b' "$2" | base64 | tr -d '\n')\"}"
}
good_repo() { # every setting as github.md wants it
  rm -rf "$FIX"
  mkdir -p "$FIX"
  : >"$FIX/calls"
  fix repos/o/r '{"default_branch": "main", "private": false, "permissions": {"admin": true}, "owner": {"type": "User"}, "delete_branch_on_merge": true, "allow_auto_merge": true, "allow_merge_commit": true, "allow_squash_merge": true, "allow_rebase_merge": true, "security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}'
  fix repos/o/r/vulnerability-alerts ''
  fix repos/o/r/automated-security-fixes '{"enabled": true, "paused": false}'
  fix repos/o/r/private-vulnerability-reporting '{"enabled": true}'
  fix 'repos/o/r/releases?per_page=1' '[{"id": 1}]'
  fix repos/o/r/immutable-releases '{"enabled": true, "enforced_by_owner": false}'
  fix repos/o/r/actions/permissions/workflow '{"default_workflow_permissions": "read", "can_approve_pull_request_reviews": false}'
  fix repos/o/r/actions/permissions '{"enabled": true, "allowed_actions": "all", "sha_pinning_required": true}'
  fix repos/o/r/actions/permissions/fork-pr-contributor-approval '{"approval_policy": "all_external_contributors"}'
  fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=1' '[{"login": "owner", "permissions": {"admin": true, "push": true}}, {"login": "reader", "permissions": {"admin": false, "push": false}}]'
  fix repos/o/r/rules/branches/main '[{"type": "deletion", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "non_fast_forward", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "pull_request", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_approving_review_count": 1, "dismiss_stale_reviews_on_push": true, "require_last_push_approval": true, "required_review_thread_resolution": true}}, {"type": "required_status_checks", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_status_checks": [{"context": "review-gate", "integration_id": 15368}, {"context": "build"}]}}]'
  fix repos/o/r/rulesets/1 '{"id": 1, "target": "branch", "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}]}'
  fix 'repos/o/r/rulesets?targets=tag&per_page=100&page=1' '[{"id": 2, "target": "tag", "enforcement": "active"}]'
  fix repos/o/r/rulesets/2 '{"id": 2, "target": "tag", "conditions": {"ref_name": {"include": ["~ALL"]}}, "rules": [{"type": "creation"}, {"type": "update"}, {"type": "deletion"}], "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}, {"actor_id": 15368, "actor_type": "Integration", "bypass_mode": "always"}]}'
  fix 'repos/o/r/environments?&per_page=100&page=1' '{"environments": [{"name": "release", "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}]}'
  fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": [{"name": "main", "type": "branch"}]}'
  fix 'repos/o/r/environments/release/secrets?per_page=1' '{"total_count": 1, "secrets": [{"name": "KEY"}]}'
  fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: "github-actions"\n    directory: /\n    cooldown:\n      default-days: 7\n'
  fix 'repos/o/r/contents/.github/workflows?ref=main' '[{"type": "file", "name": "ci.yml", "path": ".github/workflows/ci.yml"}, {"type": "file", "name": "review-gate.yml", "path": ".github/workflows/review-gate.yml"}]'
  fix_file .github/workflows/ci.yml 'on: pull_request\npermissions:\n  contents: read\njobs:\n  build:\n    runs-on: ubuntu-latest\n    steps:\n      - name: lint\n        run: make\n'
  fix_file .github/workflows/review-gate.yml 'on:\n  workflow_run:\npermissions: {}\njobs:\n  gate:\n    permissions:\n      statuses: write\n    steps:\n      - name: Set the review-gate status\n'
  fix_file .github/workflows/pr-events.yml 'on: pull_request\npermissions: {}\n'
  fix 'repos/o/r/contents/.github?ref=main' '[{"type": "dir", "name": "workflows", "path": ".github/workflows"}, {"type": "file", "name": "pull_request_template.md", "path": ".github/pull_request_template.md"}]'
}

good_repo
expect "repo set up as the rules say" 0 "$G" --repo o/r --check build
if grep -q "warning" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: a produced check was warned about"; cat "$WORK/out"; else PASS=$((PASS + 1)); fi
fix repos/o/r "$(jq -c '.private = true | del(.security_and_analysis)' "$FIX/repos_o_r")"
fix repos/o/r/actions/permissions/fork-pr-workflows-private-repos '{"run_workflows_from_fork_pull_requests": false}'
expect "a private repo with no paid secret scanning" 0 "$G" --repo o/r --check build
expect_out "says what it goes without" "note: secret scanning push protection is off"
good_repo
expect "a required check the ruleset lacks" 1 "$G" --repo o/r --check build --check lint
expect_out "names the missing check" "missing: required check: lint"

good_repo
fix repos/o/r/rules/branches/main '[]'
expect "no ruleset on the default branch" 1 "$G" --repo o/r --plan
expect_out "pull request rule missing" "missing: changes to main need a pull request with one approval"
expect_out "plan applies the ruleset" "checks/check-github-repo.sh --print-ruleset | gh api -X POST repos/o/r/rulesets --input -"
if grep -q -- '-X' "$FIX/calls"; then FAILS=$((FAILS + 1)); echo "FAIL: --plan changed something"; cat "$FIX/calls"; else PASS=$((PASS + 1)); fi

good_repo
fix repos/o/r/rulesets/1 '{"id": 1, "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]}'
expect "admins bypass outside pull requests" 1 "$G" --repo o/r
expect_out "bypass named" "missing: ruleset 1 lets only admins bypass it, through a pull request"

good_repo
fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=1' '[{"login": "owner", "permissions": {"admin": true, "push": true}}, {"login": "pat", "permissions": {"admin": false, "push": true}}]'
expect "a writer who isn't an admin" 1 "$G" --repo o/r
expect_out "writer named" "missing: only admins can push (also: pat)"

good_repo
fix 'repos/o/r/environments?&per_page=100&page=1' '{"environments": [{"name": "release", "deployment_branch_policy": null, "protection_rules": []}]}'
expect "environment open to every branch" 1 "$G" --repo o/r --plan
expect_out "environment fix" "gh api -X POST repos/o/r/environments/release/deployment-branch-policies -f name=main -f type=branch"

good_repo
fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": [{"name": "main", "type": "branch"}, {"name": "release/*", "type": "branch"}]}'
expect "environment open to another branch" 1 "$G" --repo o/r

good_repo
fix_file .github/workflows/ci.yml 'on:\n  pull_request_target:\njobs: {}\n'
expect "pull_request_target and no top-level permissions" 1 "$G" --repo o/r
expect_out "pull_request_target named" "missing: .github/workflows/ci.yml doesn't use pull_request_target"
expect_out "permissions named" "missing: .github/workflows/ci.yml sets top-level permissions"

good_repo
fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: npm\n'
expect "Dependabot leaves actions alone" 1 "$G" --repo o/r
good_repo
fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: github-actions\n    cooldown: {default-days: 7} # flow style\n  - package-ecosystem: npm\n    cooldown:\n      default-days: "10"\n      semver-major-days: 14\n    commit-message:\n      include: scope\n  - directory: /web\n    cooldown:\n      default-days: 7\n      include:\n        - "*"\n    package-ecosystem: bun\n'
expect "every entry waits seven days or more" 0 "$G" --repo o/r
expect_out "cooldown ok" "ok: every Dependabot entry waits seven days before proposing a release"
fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: github-actions\n    directory: /\n  - package-ecosystem: npm\n    cooldown:\n      default-days: 3\n      semver-patch-days: 1\n  - package-ecosystem: docker\n    cooldown: {default-days: 7, exclude: [foo]}\n  - package-ecosystem: pip\n    cooldown:\n      default-days: 7\n      include:\n        - a\n'
expect "entries that wait less than seven days" 1 "$G" --repo o/r
expect_out "each short entry named" "missing: every Dependabot entry waits seven days before proposing a release (not: github-actions (no cooldown.default-days); npm (default-days 3, semver-patch-days 1); docker (an exclude list); pip (an include list))"
fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: github-actions\n    directory: /\n  - directory: /\n    cooldown:\n      default-days: 7\n    package-ecosystem: pip\n'
expect "a cooldown before package-ecosystem counts for its own entry" 1 "$G" --repo o/r
expect_out "the entry without one is named" "(not: github-actions (no cooldown.default-days))"
rm "$FIX/repos_o_r_contents_.github_dependabot.yml_ref_main"
expect "no Dependabot config" 1 "$G" --repo o/r
expect_out "Dependabot named" "missing: Dependabot updates GitHub Actions"

good_repo
fix_file .github/labeler.yml '# Areas\nbackend: # the API\n  - changed-files:\n      - any-glob-to-any-file: backend/**\n"web app":\n- changed-files:\n  - any-glob-to-any-file: web/**\nIOS:\n  - changed-files:\n      - any-glob-to-any-file: ios/**\nx:\n  - changed-files:\n      - any-glob-to-any-file: x/**\n'
fix 'repos/o/r/labels?&per_page=100&page=1' '[{"name": "backend"}, {"name": "ios"}, {"name": "dependencies"}]'
expect "labels the labeler names are missing" 1 "$G" --repo o/r --plan
expect_out "missing labels named, case ignored" "missing: every label in .github/labeler.yml exists (not: web app, x)"
expect_out "plan creates a label with a space" 'gh api -X POST repos/o/r/labels -f name=web\ app -f color=1D76DB'
fix 'repos/o/r/labels?&per_page=100&page=1' '[{"name": "backend"}, {"name": "ios"}, {"name": "web app"}, {"name": "x"}]'
expect "every label exists" 0 "$G" --repo o/r
expect_out "labels ok" "ok: every label in .github/labeler.yml exists"
touch "$FIX/repos_o_r_labels__per_page_100_page_1.403"
expect "labels unreadable" 3 "$G" --repo o/r
good_repo
expect "no labeler config isn't checked" 0 "$G" --repo o/r
if grep -q "labeler" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: labels checked with no labeler config"; cat "$WORK/out"; else PASS=$((PASS + 1)); fi
good_repo
touch "$FIX/repos_o_r_contents_.github_labeler.yml_ref_main.403"
expect "labeler config unreadable" 3 "$G" --repo o/r
expect_out "unreadable labeler config named" "unknown: every label in .github/labeler.yml exists (couldn't read it)"
for form in '{backend: [{changed-files: [{any-glob-to-any-file: backend/**}]}]}\n' 'backend: &files\n  - changed-files:\n      - any-glob-to-any-file: backend/**\n'; do
  good_repo
  fix_file .github/labeler.yml "$form"
  fix 'repos/o/r/labels?&per_page=100&page=1' '[]'
  expect "label names it can't read: $form" 3 "$G" --repo o/r
  expect_out "unreadable names said" "couldn't read its label names"
done

good_repo
expect "pull request template in .github" 0 "$G" --repo o/r
expect_out "template found" "ok: pull requests get a description template (.github/pull_request_template.md)"
good_repo
fix 'repos/o/r/contents/.github?ref=main' '[{"type": "dir", "name": "PULL_REQUEST_TEMPLATE", "path": ".github/PULL_REQUEST_TEMPLATE"}]'
expect "no pull request template, only a folder of them" 1 "$G" --repo o/r --plan
expect_out "template missing" "missing: pull requests get a description template"
expect_out "plan copies the template" "# By hand: copy templates/github/pull_request_template.md to .github/pull_request_template.md"
fix 'repos/o/r/contents?ref=main' '[{"type": "file", "name": "PULL_REQUEST_TEMPLATE.md", "path": "PULL_REQUEST_TEMPLATE.md"}]'
expect "pull request template at the root, in upper case" 0 "$G" --repo o/r
expect_out "root template found" "ok: pull requests get a description template (PULL_REQUEST_TEMPLATE.md)"
good_repo
rm "$FIX/repos_o_r_contents_.github_ref_main"
fix repos/o/.github '{"private": false}'
fix repos/o/.github/contents/.github '[{"type": "file", "name": "pull_request_template.md", "path": ".github/pull_request_template.md"}]'
expect "pull request template from the owner's .github repository" 0 "$G" --repo o/r
expect_out "owner default found" "ok: pull requests get a description template (o/.github: .github/pull_request_template.md)"
fix repos/o/.github '{"private": true}'
expect "a private .github repository's template doesn't count" 1 "$G" --repo o/r
expect_out "private default ignored" "missing: pull requests get a description template"
good_repo
touch "$FIX/repos_o_r_contents_.github_ref_main.403"
expect "template folder unreadable" 3 "$G" --repo o/r
expect_out "unreadable template folder named" "unknown: pull requests get a description template (couldn't list the folders it may be in)"
good_repo
rm "$FIX/repos_o_r_contents_.github_ref_main"
touch "$FIX/repos_o_.github.403"
expect "owner's .github repository unreadable" 3 "$G" --repo o/r
expect_out "unreadable owner repo named" "unknown: pull requests get a description template (couldn't read o/.github)"

good_repo
fix 'repos/o/r/rulesets?targets=tag&per_page=100&page=1' '[]'
expect "no tag ruleset" 1 "$G" --repo o/r --plan
expect_out "a person's repo gets the ruleset GitHub accepts there" "rulesets --input templates/github/ruleset-tags-personal.json"
ORG_REPO=$(jq -c '.owner.type = "Organization"' "$FIX/repos_o_r")
fix repos/o/r "$ORG_REPO"
expect "no tag ruleset in an organization" 1 "$G" --repo o/r --plan
expect_out "an organization's repo also blocks creating tags" "rulesets --input templates/github/ruleset-tags.json"
expect "the personal ruleset names no app and lets tags be created" 0 jq -e \
  '(.bypass_actors | map(.actor_type) == ["RepositoryRole"]) and ([.rules[].type] == ["update", "deletion"]) and .conditions.ref_name.include == ["~ALL"]' \
  "$HERE/../templates/github/ruleset-tags-personal.json"
good_repo
fix repos/o/r/rulesets/2 "$(jq -c '.id = 2' "$HERE/../templates/github/ruleset-tags-personal.json")"
expect "the personal ruleset passes in a person's repo" 0 "$G" --repo o/r
fix repos/o/r/rulesets/2 "$(jq -c '.id = 2 | .rules += [{"type": "creation"}]' "$HERE/../templates/github/ruleset-tags-personal.json")"
expect "one that also blocks new tags doesn't" 1 "$G" --repo o/r --plan
expect_out "since it stops the release job" "missing: the release job can create a tag (tag ruleset 2 blocks it)"
fix repos/o/r/rulesets/2 "$(jq -c '.id = 2' "$HERE/../templates/github/ruleset-tags-personal.json")"
fix repos/o/r "$ORG_REPO"
expect "and not in an organization's" 1 "$G" --repo o/r

# Release notes labels.
good_repo
fix_file .github/release.yml "$(cat "$HERE/../templates/github/release.yml")"
fix 'repos/o/r/labels?&per_page=100&page=1' '[{"name": "Enhancement"}, {"name": "breaking-change"}]'
expect "labels the release notes name are missing" 1 "$G" --repo o/r --plan
expect_out "missing release labels named" "missing: every label in .github/release.yml exists (not: Semver-Major, Semver-Minor, ignore-for-release)"
expect_out "plan creates a release label" "gh api -X POST repos/o/r/labels -f name=ignore-for-release -f color=D93F0B"
fix 'repos/o/r/labels?&per_page=100&page=1' '[{"name": "enhancement"}, {"name": "breaking-change"}, {"name": "Semver-Major"}, {"name": "Semver-Minor"}, {"name": "ignore-for-release"}]'
expect "every release label exists" 0 "$G" --repo o/r
expect_out "release labels ok" "ok: every label in .github/release.yml exists"
fix_file .github/release.yml 'changelog:\n  exclude:\n    authors:\n      - octocat\n  categories:\n    - title: Fixes\n      labels:\n        - "bug fix" # quoted\n        - "*"\n'
expect "a quoted release label" 1 "$G" --repo o/r
expect_out "an author isn't a label" "(not: bug fix)"
fix_file .github/release.yml 'changelog:\n  categories:\n    - title: Fixes\n      labels: [bug, docs]\n'
expect "release labels it can't read" 3 "$G" --repo o/r
expect_out "unreadable release labels said" "unknown: every label in .github/release.yml exists (couldn't read its label names"
for form in \
  'changelog:\n  exclude: {labels: [skip]}\n' \
  'changelog:\n  exclude:\n    labels:\n      [skip, b]\n' \
  'changelog:\n  exclude:\n    labels:\n      - *x\n' \
  'changelog:\n  exclude:\n    labels:\n      - "a\\\\x62"\n' \
  'changelog:\n  exclude:\n    labels:\n      - a: b\n' \
  'changelog:\n  exclude:\n    labels:\n      - long\n        name\n' \
  'changelog:\n  categories:\n    - {title: "Fix #1", labels: [bug]}\n' \
  '{"changelog":{"categories":[{"title":"A #1","labels":["skip"]}]}}\n' \
  'changelog:\n  exclude: {authors: ["a\n    # b"], labels: [skip]}\n' \
  'changelog:\n  categories: [{title: "a\n    # b", labels: [skip]}]\n' \
  'changelog:\n  exclude:\n    ? labels\n    : - skip\n' \
  'changelog:\n  exclude: {\n    labels\n    : [skip]}\n' \
  'changelog:\n  exclude:\n    "l\\\\x61bels":\n      - skip\n' \
  'changelog:\n  exclude:\n    labels: &x\n      - skip\n'; do
  fix_file .github/release.yml "$form"
  expect "release labels it can't read: $form" 3 "$G" --repo o/r
done
for form in \
  'changelog:\n  exclude:\n    "labels":\n    - "needs #1" # why\n    authors:\n    - octocat\n' \
  "changelog:\n  exclude:\n    labels :\n      - 'needs #1'\n  categories:\n    - labels: []\n      title: Labels\n" \
  'changelog:\n  categories:\n    - labels:\n        - "needs #1"\n      title: One\n    - title: Two\n      labels:\n      - "*"\n'; do
  fix_file .github/release.yml "$form"
  expect "a release label written another way: $form" 1 "$G" --repo o/r
  expect_out "and read right" "missing: every label in .github/release.yml exists (not: needs #1)"
done
good_repo
fix_file .github/release.yaml 'changelog:\n  exclude:\n    labels:\n      - skip\n'
fix 'repos/o/r/labels?&per_page=100&page=1' '[]'
expect "release.yaml is read too" 1 "$G" --repo o/r
expect_out "and named" "missing: every label in .github/release.yaml exists (not: skip)"

# The approver app.
good_repo
expect "the approver app isn't checked unless asked" 0 "$G" --repo o/r
if grep -q "approver app" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: approver app checked unasked"; else PASS=$((PASS + 1)); fi
expect "no approver app" 1 "$G" --repo o/r --approver-app --plan
expect_out "what the app lacks" "(not set: the variable APPROVER_APP_CLIENT_ID, the secret APPROVER_APP_PRIVATE_KEY in the environment approver-app)"
expect_out "plan points at the steps" "# By hand: set up the approver app: skills/engineering/github-setup.md, step 3."
fix 'repos/o/r/actions/variables?&per_page=100&page=1' '{"variables": [{"name": "APPROVER_APP_CLIENT_ID", "value": "Iv1"}]}'
expect "an approver app with no key" 1 "$G" --repo o/r --approver-app
expect_out "the key is named alone" "(not set: the secret APPROVER_APP_PRIVATE_KEY"
fix 'repos/o/r/environments/approver-app/secrets?&per_page=100&page=1' '{"secrets": [{"name": "APPROVER_APP_PRIVATE_KEY"}]}'
expect "an approver app that is set up" 0 "$G" --repo o/r --approver-app
expect_out "the app is ok" "ok: the approver app can approve admins' pull requests"
expect_out "and merges as the repo allows" "ok: the approver app's merge method is one the repo allows (merge)"
fix repos/o/r "$(jq -c '.allow_merge_commit = false' "$FIX/repos_o_r")"
expect "a repo that doesn't allow merge commits" 1 "$G" --repo o/r --approver-app --plan
expect_out "needs the variable" "gh api -X POST repos/o/r/actions/variables -f name=MERGE_METHOD -f value=SQUASH"
fix 'repos/o/r/actions/variables?&per_page=100&page=1' '{"variables": [{"name": "APPROVER_APP_CLIENT_ID", "value": "Iv1"}, {"name": "MERGE_METHOD", "value": "SQUASH"}]}'
expect "with it set" 0 "$G" --repo o/r --approver-app
fix repos/o/r "$(jq -c '.allow_squash_merge = false' "$FIX/repos_o_r")"
expect "set to one the repo has stopped allowing" 1 "$G" --repo o/r --approver-app --plan
expect_out "changes it" "gh api -X PATCH repos/o/r/actions/variables/MERGE_METHOD -f value=REBASE"
fix repos/o/r "$(jq -c '.allow_merge_commit = true' "$FIX/repos_o_r")"
fix 'repos/o/r/actions/variables?&per_page=100&page=1' '{"variables": [{"name": "APPROVER_APP_CLIENT_ID", "value": "Iv1"}]}'
expect "merge commits, allowed again" 0 "$G" --repo o/r --approver-app
fix repos/o/r/rules/branches/main "$(jq -c '. + [{"type": "required_linear_history", "ruleset_id": 1, "ruleset_source_type": "Repository"}]' "$FIX/repos_o_r_rules_branches_main")"
expect "but not by a branch with a linear history" 1 "$G" --repo o/r --approver-app --plan
expect_out "which needs another method" "gh api -X POST repos/o/r/actions/variables -f name=MERGE_METHOD -f value=REBASE"
touch "$FIX/repos_o_r_rules_branches_main.403"
expect "rules it can't read" 3 "$G" --repo o/r --approver-app
expect_out "leave the method unknown" "unknown: the approver app's merge method is one the repo allows"
touch "$FIX/repos_o_r_actions_variables__per_page_100_page_1.403"
expect "variables only an admin can read" 3 "$G" --repo o/r --approver-app

good_repo
touch "$FIX/repos_o_r_actions_permissions_workflow.403"
expect "an unreadable setting with nothing missing" 3 "$G" --repo o/r
expect_out "unreadable setting named" "unknown: workflows get a read-only token by default"

good_repo
fix repos/o/r/immutable-releases '{"enabled": false, "enforced_by_owner": false}'
expect "mutable releases" 1 "$G" --repo o/r
fix 'repos/o/r/releases?per_page=1' '[]'
expect "no releases, so mutability doesn't matter" 0 "$G" --repo o/r

good_repo
fix repos/o/r/branches/main/protection '{"url": "x"}'
expect "classic branch protection too" 1 "$G" --repo o/r

# Review fixes: each case below once passed when it shouldn't have.
for form in 'on: pull_request_target\n' 'on: [push, pull_request_target]\n' 'on:\n  - pull_request_target\n' 'on:\n  "pull_request_target":\n'; do
  good_repo
  fix_file .github/workflows/ci.yml "${form}permissions: {}\njobs: {}\n"
  expect "pull_request_target found in: $form" 1 "$G" --repo o/r
done
good_repo
SRC='# Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/templates/affected-ci.yml. x\n'
fix_file .github/workflows/ci.yml "${SRC}on:\n  push:\n    branches: [ master ] # here\npermissions: {}\njobs: {}\n"
expect "kstack's workflow on a repo with another default branch" 1 "$G" --repo o/r --plan
expect_out "names both branches" "missing: .github/workflows/ci.yml names the default branch, main (it names master)"
fix_file .github/workflows/ci.yml "${SRC}on:\n  push:\n    branches: [\"main\", next]\npermissions: {}\njobs: {}\n"
expect "or one that names it among others" 0 "$G" --repo o/r
fix_file .github/workflows/ci.yml 'on: pull_request # not pull_request_target\npermissions: {}\njobs: {}\n'
expect "pull_request_target only in a comment" 0 "$G" --repo o/r

good_repo
fix repos/o/r/rules/branches/main '[{"type": "deletion", "ruleset_id": 1, "ruleset_source_type": "Repository"}]'
expect "the repo's own ruleset lacks rules" 1 "$G" --repo o/r --plan
expect_out "plan changes the repo's own ruleset" "| gh api -X PUT repos/o/r/rulesets/1 --input -"
good_repo
fix repos/o/r/rules/branches/main '[]'
expect "no ruleset" 1 "$G" --repo o/r --plan
expect_out "plan creates one when the repo has none" "| gh api -X POST repos/o/r/rulesets --input -"

good_repo
rm "$FIX/repos_o_r_automated-security-fixes"
expect "security updates off" 1 "$G" --repo o/r --plan
expect_out "security updates fix" "gh api -X PUT repos/o/r/automated-security-fixes"

good_repo
fix repos/o/r '{"default_branch": "main", "private": false, "permissions": {"admin": false}, "owner": {"type": "User"}, "delete_branch_on_merge": true, "allow_auto_merge": true, "allow_merge_commit": true, "allow_squash_merge": true, "allow_rebase_merge": true, "security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}'
expect "not an admin" 3 "$G" --repo o/r
expect_out "immutable releases unknown without admin" "unknown: releases are immutable"
expect_out "security updates unknown without admin" "unknown: Dependabot security updates are on"

good_repo
fix repos/o/r/rulesets/2 '{"id": 2, "target": "tag", "conditions": {"ref_name": {"include": ["~ALL"]}}, "rules": [{"type": "creation"}, {"type": "update"}, {"type": "deletion"}], "bypass_actors": null}'
expect "tag ruleset bypass hidden" 3 "$G" --repo o/r
expect_out "tag ruleset unknown" "unknown: tags can't be moved"

good_repo
fix 'repos/o/r/environments?&per_page=100&page=1' '{"environments": [{"name": "release", "deployment_branch_policy": {"protected_branches": true, "custom_branch_policies": false}}]}'
expect "environment open to protected branches" 1 "$G" --repo o/r
expect_out "protected branches named" "missing: environment release is limited to main"
fix 'repos/o/r/environments/release/secrets?per_page=1' '{"total_count": 0, "secrets": []}'
expect "environment with no secret isn't checked" 0 "$G" --repo o/r
rm "$FIX/repos_o_r_environments_release_secrets_per_page_1"
expect "environment secrets unreadable" 3 "$G" --repo o/r

# Second review: printed commands keep what the repo has, and lists are paged.
good_repo
fix repos/o/r/rulesets/1 '{"id": 1, "name": "protect", "target": "branch", "enforcement": "active", "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH", "refs/heads/release/*"], "exclude": []}}, "bypass_actors": [], "rules": [{"type": "required_linear_history"}, {"type": "pull_request", "parameters": {"required_approving_review_count": 2, "required_reviewers": []}}, {"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": true, "required_status_checks": [{"context": "build", "integration_id": 99}, {"context": "review-gate", "integration_id": 15368}]}}]}'
update_ruleset() { # update_ruleset <name> <args...>: --update-ruleset's JSON to merged.json, its notes to notes
  local name=$1
  shift
  if "$G" "$@" >"$WORK/merged.json" 2>"$WORK/notes"; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1)); echo "FAIL: $name (exit $?)"; sed 's/^/    /' "$WORK/notes"
  fi
}
merged() { # merged <name> <jq test on the printed ruleset>
  if jq -e "$2" "$WORK/merged.json" >/dev/null; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: $1"; cat "$WORK/merged.json"; fi
}
noted() { # noted <name> <text the notes hold>
  if grep -Fq -- "$2" "$WORK/notes"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: $1 (no \"$2\")"; sed 's/^/    /' "$WORK/notes"; fi
}
not_noted() { # not_noted <name> <text the notes lack>
  if grep -Fq -- "$2" "$WORK/notes"; then FAILS=$((FAILS + 1)); echo "FAIL: $1 (\"$2\")"; sed 's/^/    /' "$WORK/notes"; else PASS=$((PASS + 1)); fi
}
update_ruleset "merge into the repo's ruleset" --repo o/r --update-ruleset 1 --check lint
merged "keeps the ruleset's branches" '.conditions.ref_name.include == ["~DEFAULT_BRANCH", "refs/heads/release/*"] and .name == "protect"'
merged "keeps its other rules" 'any(.rules[]; .type == "required_linear_history")'
merged "keeps its required checks" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == ["build", "review-gate", "lint"]'
merged "keeps a check's app" 'any(.rules[].parameters.required_status_checks[]?; .context == "build" and .integration_id == 99)'
merged "keeps pull request settings the template doesn't name" 'any(.rules[]; .type == "pull_request" and .parameters.required_reviewers == [] and .parameters.require_last_push_approval == true)'
merged "one rule of each type" '[.rules[].type] | length == (unique | length)'
merged "no read-only fields" 'has("id") | not'
# Issue 91: never loosen silently, say each change, and swap a check in one write.
merged "keeps a higher approval count" 'any(.rules[]; .type == "pull_request" and .parameters.required_approving_review_count == 2)'
noted "says it kept the approval count" "keep: pull_request.required_approving_review_count stays 2, stricter than the template's 1"
merged "stops requiring up-to-date branches" 'any(.rules[]; .type == "required_status_checks" and .parameters.strict_required_status_checks_policy == false)'
noted "names the up-to-date change and why" "change: required_status_checks.strict_required_status_checks_policy: true -> false (intended: github.md says not to require branches to be up to date"
noted "names bypass actors added where there were none" "change: bypass_actors: none -> the repository admin role, for pull requests only (adds bypass actors where there were none"
noted "names a pull request setting it turns on" "change: pull_request.dismiss_stale_reviews_on_push: unset -> true"
noted "names an added check" "add: required check lint"
noted "names an added rule" "add: rule deletion"
noted "warns about a required check no workflow produces" "warning: required check lint: no workflow on main seems to produce it"
not_noted "no warning for a job's check" "warning: required check build"
not_noted "no warning for a status a workflow sets" "warning: required check review-gate"
if [ "$(jq -r .name "$WORK/merged.json" 2>/dev/null)" = protect ]; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: notes leaked into the printed JSON"; cat "$WORK/merged.json"; fi

good_repo
fix repos/o/r/rulesets/1 '{"id": 1, "name": "main", "target": "branch", "enforcement": "active", "conditions": {}, "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}], "rules": [{"type": "deletion"}, {"type": "non_fast_forward"}, {"type": "pull_request", "parameters": {"required_approving_review_count": 0, "dismiss_stale_reviews_on_push": true, "require_code_owner_review": true, "require_last_push_approval": false, "required_review_thread_resolution": true, "allowed_merge_methods": ["squash"]}}, {"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": false, "do_not_enforce_on_create": false, "required_status_checks": [{"context": "loop-review"}, {"context": "build"}, {"context": "deploy", "integration_id": 42}]}}]}'
update_ruleset "swap the review check in one write" --repo o/r --update-ruleset 1 --drop-check loop-review
merged "drops the named check and keeps the rest" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == ["build", "deploy", "review-gate"]'
merged "keeps code owner review on" 'any(.rules[]; .type == "pull_request" and .parameters.require_code_owner_review == true)'
merged "keeps fewer merge methods" 'any(.rules[]; .type == "pull_request" and .parameters.allowed_merge_methods == ["squash"])'
merged "raises a lower approval count" 'any(.rules[]; .type == "pull_request" and .parameters.required_approving_review_count == 1)'
noted "says it dropped the check" "drop: required check loop-review"
noted "says it added the new check" "add: required check review-gate"
noted "says it kept code owner review" "keep: pull_request.require_code_owner_review stays true"
noted "says it kept the merge methods" 'keep: pull_request.allowed_merge_methods stays ["squash"]'
noted "says it raised the approval count" "change: pull_request.required_approving_review_count: 0 -> 1"
noted "says it turned last-push approval on" "change: pull_request.require_last_push_approval: false -> true"
not_noted "no note for a bypass list already the template's" "bypass_actors"
not_noted "no note for a rule it already had" "add: rule"
not_noted "no warning for a check another app sets" "required check deploy"
not_noted "no warning for a dropped check" "required check loop-review:"

update_ruleset "keep the old check while the new one waits" --repo o/r --update-ruleset 1
noted "warns about a check whose workflow is gone" "warning: required check loop-review: no workflow on main seems to produce it; unless another app or service sets it, every pull request would wait for it; if its workflow is gone, drop it with --update-ruleset 1 --drop-check \"loop-review\""
update_ruleset "drop a check the ruleset doesn't require" --repo o/r --update-ruleset 1 --drop-check gone
noted "says nothing was dropped" "warning: --drop-check gone: the ruleset doesn't require it"
expect "drop review-gate" 3 "$G" --repo o/r --update-ruleset 1 --drop-check review-gate
expect "drop a check it also adds" 3 "$G" --repo o/r --update-ruleset 1 --check lint --drop-check lint
expect "drop a check outside --update-ruleset" 3 "$G" --repo o/r --drop-check loop-review
expect "--drop-check with no name" 3 "$G" --repo o/r --update-ruleset 1 --drop-check

# The audit warns about a required check nothing produces, without failing for it.
good_repo
fix repos/o/r/rules/branches/main '[{"type": "deletion", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "non_fast_forward", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "pull_request", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_approving_review_count": 1, "dismiss_stale_reviews_on_push": true, "require_last_push_approval": true, "required_review_thread_resolution": true}}, {"type": "required_status_checks", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_status_checks": [{"context": "review-gate", "integration_id": 15368}, {"context": "build"}, {"context": "loop-review"}, {"context": "test (ubuntu-latest, 22)"}, {"context": "Lint app"}, {"context": "Unit macos"}, {"context": "call / inner"}, {"context": "Build (release)"}, {"context": "Lint / format"}, {"context": "lint"}, {"context": "deploy", "integration_id": 42}, {"context": "verdict"}]}}]'
fix 'repos/o/r/contents/.github/workflows?ref=main' '[{"type": "file", "name": "ci.yml", "path": ".github/workflows/ci.yml"}, {"type": "file", "name": "review-gate.yml", "path": ".github/workflows/review-gate.yml"}, {"type": "file", "name": "notes.yml", "path": ".github/workflows/notes.yml"}]'
# shellcheck disable=SC2016 # workflow text, not shell
fix_file .github/workflows/ci.yml 'on: pull_request\npermissions:\n  contents: read\njobs:\n  build:\n    runs-on: ubuntu-latest\n  test:\n    strategy:\n      matrix:\n        os: [ubuntu-latest]\n    steps:\n      - name: lint\n  "lint-job":\n    name: "Lint app" # the check'"'"'s name\n  unit:\n    name: Unit ${{ matrix.os }}\n  call:\n    uses: ./.github/workflows/inner.yml\n  release:\n    name: Build (release)\n  format:\n    name: Lint / format\n'
fix_file .github/workflows/notes.yml 'on: push\npermissions:\n  contents: read\njobs:\n  echo:\n    steps:\n      - run: echo loop-review verdict\n'
expect "a required check nothing produces is a warning" 0 "$G" --repo o/r
expect_out "names the check" "warning: required check loop-review: no workflow on main seems to produce it"
expect_out "names a step's name that isn't a job" "warning: required check lint: no workflow on main seems to produce it"
expect_out "names a word in a workflow that sets no status" "warning: required check verdict:"
expect_out "says how to drop it" "drop it with --update-ruleset 1 --drop-check \"loop-review\""
# A check any app may set can come from another service (CircleCI, Codecov), so
# its warning says so; one pinned to GitHub Actions can only come from a workflow.
expect_out "says another service may set a check open to any app" "warning: required check loop-review: no workflow on main seems to produce it; unless another app or service sets it, every pull request waits for it"
for c in "review-gate" "build" "test (ubuntu-latest, 22)" "Lint app" "Unit macos" "call / inner" "Build (release)" "Lint / format" "deploy"; do
  if grep -Fq "warning: required check $c:" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: warned about $c"; cat "$WORK/out"; else PASS=$((PASS + 1)); fi
done
fix_file .github/workflows/notes.yml 'on: push\npermissions:\n  contents: read\njobs:\n  status:\n    permissions:\n      statuses: write\n    steps:\n      - run: gh api repos/o/r/statuses/x -f context=loop-review\n'
expect "a status a workflow sets" 0 "$G" --repo o/r
if grep -Fq "warning: required check loop-review:" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: warned about a status a workflow sets"; cat "$WORK/out"; else PASS=$((PASS + 1)); fi
# Issue 170: flow-style permissions and a quoted key or value can write statuses
# too; a commented-out permission can't.
no_status_warning() { # no_status_warning <name> <notes.yml permissions lines>
  fix_file .github/workflows/notes.yml "on: push\npermissions:\n  contents: read\njobs:\n  status:\n$2\n    steps:\n      - run: gh api repos/o/r/statuses/x -f context=loop-review\n"
  expect "$1" 0 "$G" --repo o/r
  if grep -Fq "warning: required check loop-review:" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: $1 (warned)"; cat "$WORK/out"; else PASS=$((PASS + 1)); fi
}
no_status_warning "flow-style statuses: write" '    permissions: { statuses: write }'
no_status_warning "flow-style checks: write after another key" '    permissions: {contents: read, checks: write}'
no_status_warning "single-quoted write" "    permissions:\n      statuses: 'write'"
no_status_warning "double-quoted key and value" '    permissions:\n      "checks": "write"'
fix_file .github/workflows/notes.yml 'on: push\npermissions:\n  contents: read\njobs:\n  status:\n    permissions: { contents: read } # statuses: write\n    steps:\n      - run: gh api repos/o/r/statuses/x -f context=loop-review\n'
expect "a commented-out statuses: write" 0 "$G" --repo o/r
expect_out "still warns about a check only a comment could set" "warning: required check loop-review:"
no_status_warning "permissions: write-all" '    permissions: write-all'
# A name that holds write-all, or a key inside a run string, grants nothing.
fix_file .github/workflows/notes.yml 'on: push\npermissions:\n  contents: read\njobs:\n  rewrite-all-docs:\n    name: rewrite-all-docs\n    steps:\n      - name: rewrite-all\n        run: gh api repos/o/r/statuses/x -f context=loop-review\n'
expect "a job and step named rewrite-all-docs" 0 "$G" --repo o/r
expect_out "still warns when only a name holds write-all" "warning: required check loop-review:"
fix_file .github/workflows/notes.yml 'on: push\npermissions:\n  contents: read\njobs:\n  status:\n    steps:\n      - run: echo "checks: write" && gh api repos/o/r/statuses/x -f context=loop-review\n'
expect "checks: write inside a run string" 0 "$G" --repo o/r
expect_out "still warns when only a run string says checks: write" "warning: required check loop-review:"
fix 'repos/o/r/contents/.github/workflows?ref=main' '[]'
expect "no review gate workflow" 0 "$G" --repo o/r
expect_out "says to copy the review gate" "warning: required check review-gate: no workflow on main seems to produce it, so every pull request waits for it; copy the review gate's workflows"
expect_out "a check open to any app still gets the service caveat" "warning: required check loop-review: no workflow on main seems to produce it; unless another app or service sets it"
expect "unreadable ruleset" 3 "$G" --repo o/r --update-ruleset 9

# Issue 170: the hint names the ruleset a check comes from. It offers
# --update-ruleset only for the repository ruleset the template lives in (the
# lowest id), and sends a check from any other ruleset to its settings.
good_repo
fix repos/o/r/rules/branches/main '[{"type": "deletion", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "non_fast_forward", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "pull_request", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_approving_review_count": 1, "dismiss_stale_reviews_on_push": true, "require_last_push_approval": true, "required_review_thread_resolution": true}}, {"type": "required_status_checks", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_status_checks": [{"context": "review-gate", "integration_id": 15368}, {"context": "build"}, {"context": "shared"}, {"context": "two"}]}}, {"type": "required_status_checks", "ruleset_id": 10, "ruleset_source_type": "Repository", "parameters": {"required_status_checks": [{"context": "in-3-and-10"}]}}, {"type": "required_status_checks", "ruleset_id": 3, "ruleset_source_type": "Repository", "parameters": {"required_status_checks": [{"context": "old-in-3"}, {"context": "two", "integration_id": 15368}, {"context": "in-3-and-10"}]}}, {"type": "required_status_checks", "ruleset_id": 88, "ruleset_source_type": "Organization", "parameters": {"required_status_checks": [{"context": "org-check", "integration_id": 15368}]}}, {"type": "required_status_checks", "ruleset_id": 77, "ruleset_source_type": "Organization", "parameters": {"required_status_checks": [{"context": "org-check", "integration_id": 15368}, {"context": "shared"}]}}]'
fix repos/o/r/rulesets/3 '{"id": 3, "target": "branch", "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}]}'
fix repos/o/r/rulesets/10 '{"id": 10, "target": "branch", "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}]}'
fix repos/o/r/rulesets/77 '{"id": 77, "target": "branch", "source_type": "Organization", "bypass_actors": [{"actor_id": 1, "actor_type": "OrganizationAdmin", "bypass_mode": "pull_request"}]}'
fix repos/o/r/rulesets/88 '{"id": 88, "target": "branch", "source_type": "Organization", "bypass_actors": [{"actor_id": 1, "actor_type": "OrganizationAdmin", "bypass_mode": "pull_request"}]}'
expect "checks from several rulesets" 0 "$G" --repo o/r
expect_out "sends a second repository ruleset's check to the repo's settings" "warning: required check old-in-3: no workflow on main seems to produce it; unless another app or service sets it, every pull request waits for it; repository ruleset 3 requires it, and --update-ruleset would merge the whole template into it: if its workflow is gone, drop it there, in the repo's ruleset settings"
expect_out "says an organization ruleset is changed in its settings, and a second one too" "warning: required check org-check: no workflow on main seems to produce it, so every pull request waits for it; organization ruleset 77 requires it, which --update-ruleset can't change: if its workflow is gone, drop it there, in the organization's ruleset settings; organization ruleset 88 requires it too, which --update-ruleset can't change"
expect_out "names both rulesets of a shared check" "drop it with --update-ruleset 1 --drop-check \"shared\"; organization ruleset 77 requires it too, which --update-ruleset can't change"
expect_out "a check one ruleset pins to Actions waits plainly, and both rulesets are named" "warning: required check two: no workflow on main seems to produce it, so every pull request waits for it; if its workflow is gone, drop it with --update-ruleset 1 --drop-check \"two\"; repository ruleset 3 requires it too, and --update-ruleset would merge the whole template into it: if its workflow is gone, drop it there, in the repo's ruleset settings"
expect_out "repository rulesets come in numeric order" "warning: required check in-3-and-10: no workflow on main seems to produce it; unless another app or service sets it, every pull request waits for it; repository ruleset 3 requires it, and --update-ruleset would merge the whole template into it: if its workflow is gone, drop it there, in the repo's ruleset settings; repository ruleset 10 requires it too, and --update-ruleset would merge the whole template into it: if its workflow is gone, drop it there, in the repo's ruleset settings"
# --update-ruleset is offered only for ruleset 1, the one the template lives in.
for bad in '--update-ruleset 1 --drop-check "old-in-3"' '--drop-check "org-check"' '--update-ruleset 3' '--update-ruleset 10' '--update-ruleset 1 --drop-check "in-3-and-10"'; do
  if grep -Fq -- "$bad" "$WORK/out"; then FAILS=$((FAILS + 1)); echo "FAIL: printed $bad"; cat "$WORK/out"; else PASS=$((PASS + 1)); fi
done

good_repo
fix repos/o/r/actions/permissions '{"enabled": false}'
expect "Actions off" 0 "$G" --repo o/r
good_repo
fix repos/o/r/actions/permissions '{"enabled": true, "allowed_actions": "selected", "sha_pinning_required": false}'
expect "pinning off" 1 "$G" --repo o/r --plan
expect_out "pinning fix keeps allowed actions" "-f allowed_actions=selected -F sha_pinning_required=true"

good_repo
fix_file .github/workflows/ci.yml 'on: pull_request\npermissions: write-all\njobs: {}\n'
expect "write-all permissions" 1 "$G" --repo o/r
expect_out "write-all named" "missing: .github/workflows/ci.yml sets top-level permissions, not write-all"

good_repo
page1=$(jq -cn '[range(100) | {login: "admin\(.)", permissions: {admin: true, push: true}}]')
fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=1' "$page1"
fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=2' '[{"login": "pat", "permissions": {"admin": false, "push": true}}]'
expect "writer on the second page" 1 "$G" --repo o/r
expect_out "second-page writer named" "missing: only admins can push (also: pat)"

expect "unreadable repo" 3 "$G" --repo o/other
expect "unknown argument" 3 "$G" --nope
expect "print the ruleset" 0 "$G" --print-ruleset --check build
expect_out "check added" '"context": "build"'
expect_out "gate kept" '"context": "review-gate"'

# The review gate's own tests.
if command -v node >/dev/null 2>&1; then
  expect "review gate tests" 0 node --test "$HERE/../templates/github/scripts/review-gate.test.cjs"
else
  echo "skip: review gate tests (no node)"
fi

# apply-github-settings.sh, on the same fixtures. The stub logs every write.
S="$HERE/../apply-github-settings.sh"
writes() { grep -c -- '^api -X' "$FIX/calls"; }
expect_writes() { # expect_writes <name> <count>
  if [ "$(writes)" = "$2" ]; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: $1 (want $2 writes)"; cat "$FIX/calls"; fi
}
settings() { # settings <answers, one letter each> [<argument>]...
  local answers=$1
  shift
  printf '%s' "$answers" | sed 's/./&\
/g' | "$S" --repo o/r --check build "$@"
}
two_missing() { # auto-merge and branch deletion are off
  good_repo
  fix repos/o/r '{"default_branch": "main", "private": false, "permissions": {"admin": true}, "owner": {"type": "User"}, "security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}'
}

good_repo
expect "settings need a --check" 2 "$S" --repo o/r
expect "settings need a repo" 2 "$S" --check build
# shellcheck disable=SC2016 # the script must refuse it unexpanded
expect "a --check the shell would expand" 2 "$S" --repo o/r --check 'a$(id)'
expect "nothing to set" 0 settings ""
expect_writes "a repo set up as the rules say gets no write" 0
fix repos/o/r '{"default_branch": "main", "permissions": {"admin": false}}'
expect "someone who isn't an admin" 2 settings yyyy
expect_out "says so" "you aren't an admin of o/r"
fix repos/o/r '{"default_branch": "a;id", "permissions": {"admin": true}}'
expect "a branch name the shell would split" 2 settings yyyy

two_missing
expect "no answer runs nothing" 1 settings ""
expect_writes "no answer" 0
expect "each command is asked about on its own" 1 settings ny
expect_writes "one yes" 1
expect "the yes was for the second" 0 grep -qx -- 'api -X PATCH repos/o/r -F allow_auto_merge=true' "$FIX/calls"

two_missing
export FAIL_WRITE=repos/o/r
expect "a failed command stops the run" 1 settings yy
unset FAIL_WRITE
expect_out "says it stopped" "Nothing after it was run"
expect_writes "a failed command" 1

GOOD_RULES=$(good_repo; cat "$FIX/repos_o_r_rules_branches_main")
no_rules() { # no ruleset on main, which has classic protection
  good_repo
  fix repos/o/r/rules/branches/main '[]'
  fix repos/o/r/branches/main/protection '{}'
}
no_rules
fix rules-after "$GOOD_RULES"
expect "ruleset applied, then classic protection removed" 1 settings yy
expect_writes "the ruleset and the protection" 2
expect "the ruleset requires the gate and the check" 0 jq -e '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == ["review-gate", "build"]' "$FIX/sent"
expect "the protection went last" 0 sh -c "grep -- '^api -X' '$FIX/calls' | tail -n 1 | grep -qx 'api -X DELETE repos/o/r/branches/main/protection'"
no_rules
expect "a ruleset that isn't active yet" 1 settings yy
expect_out "classic protection stays until it is" "Kept classic branch protection"
expect_writes "a ruleset that isn't active yet" 1
no_rules
expect "ruleset declined" 1 settings ny
expect_out "classic protection stays without the ruleset" "Kept classic branch protection"
expect_writes "a declined ruleset" 0
no_rules
rm "$FIX/repos_o_r_rules_branches_main"
true >"$FIX/repos_o_r_rules_branches_main.403"
expect "rules that can't be read" 1 settings yyyy
expect_out "classic protection stays when they can't be read" "Kept classic branch protection"
expect_writes "rules that can't be read" 0
no_rules
fix repos/o/r/rules/branches/main '[{"type": "pull_request", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {}}]'
expect "a ruleset with no required checks" 1 settings ny
expect_out "classic protection stays without required checks" "Kept classic branch protection"
expect_writes "a ruleset with no required checks" 0
# An older ruleset that asks for less than the plan's: classic protection may be
# what requires the rest, so it stays.
weaker() { # weaker <name> <jq edit of the good rules>
  no_rules
  fix repos/o/r/rules/branches/main "$(printf '%s' "$GOOD_RULES" | jq -c "$2")"
  expect "$1: the ruleset declined" 1 settings nyyy
  expect_out "$1: classic protection stays" "Kept classic branch protection: couldn't read rules on main"
  expect "$1: and isn't removed" 1 grep -q -- DELETE "$FIX/calls"
}
weaker "no approval" 'map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)'
weaker "no review-gate" 'map(if .type == "required_status_checks" then .parameters.required_status_checks |= map(select(.context != "review-gate")) else . end)'
weaker "a --check missing" 'map(if .type == "required_status_checks" then .parameters.required_status_checks |= map(select(.context != "build")) else . end)'
weaker "force pushes allowed" 'map(select(.type != "non_fast_forward"))'
weaker "deletion allowed" 'map(select(.type != "deletion"))'
no_rules
fix repos/o/r/rules/branches/main "$GOOD_RULES"
fix repos/o/r/rulesets/1 '{"id": 1, "bypass_actors": [{"actor_id": 4, "actor_type": "RepositoryRole", "bypass_mode": "always"}]}'
expect "rules that more than admins can bypass" 1 settings yyyy
expect_out "classic protection stays while they can" "Kept classic branch protection: couldn't read rules on main"
expect "and isn't sent a DELETE" 1 grep -q -- DELETE "$FIX/calls"
no_rules
fix repos/o/r/rules/branches/main "$GOOD_RULES"
fix read-once-main_protection ''
# Exits 0: the audit says nothing of protection it can't read.
expect "classic protection that can't be read back" 0 settings yyyy
expect_out "says so" "Kept classic branch protection: couldn't read what it holds"
expect "and keeps it" 1 grep -q -- DELETE "$FIX/calls"
no_rules
fix repos/o/r/rules/branches/main '[{"type": "pull_request", "ruleset_id": 1, "parameters": {"required_approving_review_count": 0}}, {"type": "required_status_checks", "ruleset_id": 1, "parameters": {"required_status_checks": [{"context": "lint"}]}}]'
rm "$FIX/repos_o_r_contents_.github_workflows_review-gate.yml_ref_main"
expect "an older ruleset, and the new one skipped" 1 settings yyyy
expect_out "classic protection stays with an older ruleset" "Kept classic branch protection"
expect "and isn't removed" 1 grep -q -- 'DELETE' "$FIX/calls"
no_rules
fix repos/o/r/rules/branches/main "$GOOD_RULES"
fix repos/o/r/branches/main/protection '{"url": "https://example.com/x", "required_signatures": {"url": "https://example.com/y", "enabled": true}}'
expect "rules that hold everything" 1 settings y
cp "$WORK/out" "$WORK/apply-out"
expect "what classic protection holds is shown before the question" 0 sh -c "sed '/Run it/q' '$WORK/apply-out' | grep -q required_signatures"
expect "without its links" 1 grep -q example.com "$WORK/apply-out"
expect_writes "and it is removed" 1
no_rules
rm "$FIX/repos_o_r_contents_.github_workflows_review-gate.yml_ref_main"
expect "no gate on the default branch" 1 settings yy
expect_out "the ruleset waits for the gate" "Skipped the ruleset: .github/workflows/review-gate.yml isn't on main"
expect_writes "no gate" 0
no_rules
rm "$FIX/repos_o_r_contents_.github_workflows_pr-events.yml_ref_main"
expect "no workflow that starts the gate" 1 settings yy
expect_out "the ruleset waits for it too" "Skipped the ruleset: .github/workflows/pr-events.yml isn't on main"
expect_writes "no workflow that starts the gate" 0
true >"$FIX/repos_o_r_contents_.github_workflows_pr-events.yml_ref_main.403"
expect "a workflow that can't be read" 1 settings yy
expect_out "isn't called missing" "couldn't read whether .github/workflows/pr-events.yml is on main (gh: Forbidden (HTTP 403))"
expect_writes "a workflow that can't be read" 0
no_rules
expect "a --check nothing produces" 1 settings n --check biuld
cp "$WORK/out" "$WORK/apply-out" # expect writes over out
expect "is warned about right before the ruleset's question" 0 sh -c "grep -B1 'Run it' '$WORK/apply-out' | grep -q '^warning: --check biuld: no workflow on main seems to produce it'"
expect "a --check a job produces isn't" 1 grep -q 'warning: --check build' "$WORK/apply-out"
no_rules
true >"$FIX/repos_o_r_contents_.github_workflows_ci.yml_ref_main.403"
rm "$FIX/repos_o_r_contents_.github_workflows_ci.yml_ref_main"
expect "a --check when a workflow can't be read" 1 settings n --check biuld
cp "$WORK/out" "$WORK/apply-out"
expect "says beside the question that it wasn't compared" 0 sh -c "grep -B1 'Run it' '$WORK/apply-out' | grep -q '^warning: --check biuld: couldn.t read every workflow on main'"

# Environments: the two commands go together, and one with something to lose is
# done by hand.
environment() { # environment <deployment_branch_policy> <protection_rules>
  good_repo
  fix 'repos/o/r/environments?&per_page=100&page=1' "{\"environments\": [{\"name\": \"release\", \"deployment_branch_policy\": $1, \"protection_rules\": $2}]}"
}
environment null '[]'
expect "an environment open to every branch" 1 settings y
expect_writes "one yes runs both of its commands" 2
expect "in order" 0 sh -c "grep -- '^api -X' '$FIX/calls' | tail -n 1 | grep -q '^api -X POST repos/o/r/environments/release/deployment-branch-policies -f name=main'"
# The first command goes through and the second fails: no branch may deploy
# until a second run adds the one that is missing.
environment null '[]'
export FAIL_WRITE=deployment-branch-policies
expect "an environment whose second command fails" 1 settings y
unset FAIL_WRITE
expect_out "says it stopped there" "Nothing after it was run"
expect_writes "both were tried" 2
environment '{"protected_branches": false, "custom_branch_policies": true}' '[]'
fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": []}'
expect "a second run after that" 1 settings y
expect_writes "sends one command" 1
expect "the one that adds the branch" 0 grep -q '^api -X POST repos/o/r/environments/release/deployment-branch-policies -f name=main' "$FIX/calls"
environment null '[]'
expect "an environment declined" 1 settings n
expect_writes "an environment declined" 0
environment null '[{"type": "required_reviewers", "reviewers": [{"type": "User", "reviewer": {"id": 1}}]}, {"type": "branch_policy"}]'
expect "an environment with reviewers" 1 settings yy
expect_out "is done by hand" "- in Settings > Environments, limit environment release to the selected branch main"
expect_writes "an environment with reviewers" 0
environment '{"protected_branches": true, "custom_branch_policies": false}' '[{"type": "wait_timer", "wait_timer": 30}]'
expect "an environment with a wait timer" 1 settings yy
expect_writes "an environment with a wait timer" 0
good_repo
fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": [{"name": "main", "type": "branch"}, {"name": "release/*", "type": "branch"}]}'
expect "an environment open to one more branch" 1 settings y
expect_out "that branch is removed by hand" "- remove every branch and tag rule but main from environment release."
expect_writes "main is already allowed" 0
fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": [{"name": "release/*", "type": "branch"}]}'
expect "an environment without the default branch" 1 settings y
expect_out "the other branch is still removed by hand" "- remove every branch and tag rule but main from environment release."
expect_writes "and main is added" 1

good_repo
fix repos/o/r/rulesets/1 '{"id": 1, "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]}'
expect "a fix with no command" 1 settings y
expect_out "is listed to do by hand" "- set ruleset 1's bypass list"
expect_writes "a fix with no command" 0
good_repo
expect "the approver app, when asked for" 1 settings y --approver-app
expect_writes "and nothing else is wrong" 0
expect_out "is listed to do by hand too" "- set up the approver app"
fix_file .github/release.yml 'changelog:\n  exclude:\n    labels:\n      - skip\n'
fix 'repos/o/r/labels?&per_page=100&page=1' '[]'
expect "the approver app, with a label missing too" 1 settings n --approver-app
expect_out "is still listed" "- set up the approver app"
fix_file .github/labeler.yml 'iOS:\n  - changed-files:\n      - any-glob-to-any-file: ios/**\n'
fix_file .github/release.yml 'changelog:\n  exclude:\n    labels:\n      - ios\n      - Bug\n      - bug\n'
expect "labels two files name" 1 settings yyyy
expect_writes "each label is created once" 2

# Session-start pointer: hooks/session-context.sh and the files that run it.
PLUGIN="$HERE/.."
CTX="$PLUGIN/hooks/session-context.sh"
check() { # check <name> <command...>: passes when the command succeeds
  local name=$1
  shift
  if "$@" >"$WORK/out" 2>&1; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
    echo "FAIL: $name"
    sed 's/^/    /' "$WORK/out"
  fi
}
ctx_json() { # ctx_json <jq filter> <script args...>
  local filter=$1
  shift
  bash "$CTX" "$@" | jq -e "$filter"
}
ctx_text() { bash "$CTX" --format text; }
named_skill_exists() {
  local p
  p=$(ctx_text | sed -nE 's/.* index at (.*SKILL\.md) and the area .*/\1/p')
  [ -f "$p" ]
}
pointer_is_short() { [ "$(ctx_text | wc -c)" -lt 1000 ]; }
# The install path is left out: it names whatever folder the agent installed into.
pointer_names_no_vendor() {
  ! ctx_text | sed -E 's/ index at .*SKILL\.md and the area / index and the area /' \
    | grep -Eiq 'claude|codex|cursor|copilot|openai|anthropic'
}
odd_path_escaped() { # odd_path_escaped <plugin dir> <format>
  bash "$1/hooks/session-context.sh" --format "$2" |
    jq -e --arg p "$1/skills/engineering/SKILL.md" '(.hookSpecificOutput.additionalContext // .additionalContext) | contains($p)'
}
hook_configs_run_script() {
  local f
  for f in "$PLUGIN/hooks/hooks.json" "$PLUGIN/com.github.copilot/hooks/hooks.json"; do
    jq -e '[.. | strings | select(test("hooks/session-context.sh"))] | length > 0' "$f" >/dev/null || { echo "$f"; return 1; }
  done
}
cursor_rule_matches_hook() {
  local want got
  # shellcheck disable=SC2016 # the backticks are literal Markdown
  want=$(ctx_text | sed -E 's/ index at .*SKILL\.md and the area / index (its `SKILL.md`) and the area /')
  got=$(awk 'f >= 2; /^---$/ { f++ }' "$PLUGIN/cursor/rules/engineering.mdc" | sed '/./,$!d')
  [ "$want" = "$got" ] || { printf 'want: %s\ngot:  %s\n' "$want" "$got"; return 1; }
}

check "context script is executable" test -x "$CTX"
check "SessionStart output is hook JSON naming the event" \
  ctx_json '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | test("write or change code"))'
check "SubagentStart output names its event" \
  ctx_json '.hookSpecificOutput.hookEventName == "SubagentStart"' --event SubagentStart
check "an unknown event falls back to SessionStart" \
  ctx_json '.hookSpecificOutput.hookEventName == "SessionStart"' --event Bogus
check "copilot output has top-level additionalContext" \
  ctx_json '(.additionalContext | length) > 0 and (has("hookSpecificOutput") | not)' --format copilot
check "the pointer names the installed SKILL.md, which exists" named_skill_exists
check "the pointer stays short (it lands in every session)" pointer_is_short
check "the pointer never names an agent or vendor" pointer_names_no_vendor

# A plugin path with a space, a quote and a backslash still makes valid JSON.
ODD="$WORK/odd \"dir\\ x/engineering"
mkdir -p "$ODD/hooks" "$ODD/skills/engineering"
cp "$CTX" "$ODD/hooks/"
touch "$ODD/skills/engineering/SKILL.md"
check "odd install path is escaped" odd_path_escaped "$ODD" hook
check "odd install path is escaped for copilot" odd_path_escaped "$ODD" copilot
rm -f "$ODD/skills/engineering/SKILL.md"
check "without the skill file the pointer names the skill only" \
  grep -q "skill's index and the area" <<<"$(bash "$ODD/hooks/session-context.sh" --format text)"

check "every hook config runs the context script" hook_configs_run_script
check "session and subagent hooks for the hooks/hooks.json readers" \
  jq -e '.hooks | has("SessionStart") and has("SubagentStart")' "$PLUGIN/hooks/hooks.json"
check "sessionStart hook for the com.github.copilot reader" \
  jq -e '.version == 1 and (.hooks | has("sessionStart"))' "$PLUGIN/com.github.copilot/hooks/hooks.json"
check "Cursor manifest ships the rule and points at an empty hooks file" \
  jq -e '.rules == "./cursor/rules/" and .hooks == "./cursor/hooks.json"' "$PLUGIN/.cursor-plugin/plugin.json"
check "Cursor's hooks file runs nothing" jq -e '.version == 1 and .hooks == {}' "$PLUGIN/cursor/hooks.json"
claude_hook_cmd() { # claude_hook_cmd <event>: the configured command, run through sh as an agent runs it
  sh -c "$(jq -r --arg e "$1" '.hooks[$e][0].hooks[0].command' "$PLUGIN/hooks/hooks.json")"
}
copilot_hook_cmd() {
  bash -c "$(jq -r '.hooks.sessionStart[0].bash' "$PLUGIN/com.github.copilot/hooks/hooks.json")"
}
claude_hook_prints() { # claude_hook_prints <event>
  CLAUDE_PLUGIN_ROOT="$PLUGIN" claude_hook_cmd "$1" | jq -e --arg e "$1" '.hookSpecificOutput.hookEventName == $e' >/dev/null
}
claude_hook_quiet_without_root() {
  [ -z "$(CLAUDE_PLUGIN_ROOT='' claude_hook_cmd "$1")" ]
}
copilot_hook_prints() {
  PLUGIN_ROOT="$PLUGIN" copilot_hook_cmd | jq -e '.additionalContext | length > 0' >/dev/null
}
copilot_hook_empty_without_root() {
  [ "$(PLUGIN_ROOT='' copilot_hook_cmd)" = "{}" ]
}
for ev in SessionStart SubagentStart; do
  check "configured $ev command prints its context" claude_hook_prints "$ev"
  check "configured $ev command does nothing without a plugin root" claude_hook_quiet_without_root "$ev"
done
check "configured copilot command prints its context" copilot_hook_prints
check "configured copilot command answers {} without a plugin root" copilot_hook_empty_without_root
check "Cursor rule always applies" grep -qx 'alwaysApply: true' "$PLUGIN/cursor/rules/engineering.mdc"
check "Cursor rule says what the hook says" cursor_rule_matches_hook
check "skill description triggers on writing or changing code" \
  grep -Eq '^description:.*writing or changing code' "$PLUGIN/skills/engineering/SKILL.md"

# Every file a repo copies names its own source in its first five lines,
# where check-copies.sh reads it. The JSON rulesets are applied through the
# API, not copied, and JSON can't hold a comment. The starter's README and
# AGENTS.md belong to the repo once installed.
first_five_name() { head -n 5 "$2" | grep -q "Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/$1\\."; }
while IFS= read -r f; do
  n=${f#"$HERE/../"}
  check "$n names its own source" first_five_name "$n" "$f"
done <<COPIED_EOF
$(find "$CHECKS" "$HERE/../templates" -type f ! -name '*.json' ! -path '*/templates/starter/*' | sort)
COPIED_EOF

echo
echo "$PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
