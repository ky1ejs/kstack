#!/usr/bin/env bash
# Checks that every plugin's manifests and catalog entries agree.
#
#   - every JSON file parses
#   - each plugin has README.md, plugin.json (with $schema and name),
#     .claude-plugin/plugin.json and skills/<skill>/SKILL.md with name and
#     description, the description at most 1024 characters (the Agent Skills
#     spec's limit)
#   - name and version match across a plugin's manifests and its entry in each
#     catalog, and every plugin is in every catalog
#   - mcp.json has $schema and mcpServers
#   - files a manifest points at exist
#   - concise's skill ruleset matches its output style's body and its Cursor
#     rule's body
#   - every reviewer agent cold-review ships has its expected name and the same description and instructions,
#     and the Codex one parses as TOML where python3 can read it
#   - agent-loop's answer-check cadences in LOOP.md, DECISIONS.md and its
#     README match the defaults in GOAL.template.md, and LOOP.md's list of
#     defaults the plugin has had holds the current ones. Given a base ref, the
#     list must also hold the base's defaults and every value the base's list
#     held, so a default change that leaves out the outgoing value fails.
#   - agent-loop's merge gate and loop-review CI job compare a PR's changes
#     with the same jq filter and test
#   - each provider's models.json holds the tiers and the run_parent tier
#     (scripts/reviewer-models.sh), and agent-loop's GOAL.template.md lists
#     every key of it under Models, so the goal's tier snapshot records each
#   - each decision record in docs/decisions is named by date and title, or is
#     one of the numbered ones (0001 to 0062), and its README.md links it
#
# Usage: scripts/validate.sh [base-ref]. Needs jq. CI passes the pull
# request's base (or HEAD~1 on main). With no base ref, it compares with the
# merge base of HEAD and origin/main (or main), and says which; if neither
# exists, the checks against the base are skipped with a note.
# scripts/tests/run.sh tests the checks against the base.

set -u
cd "$(dirname "$0")/.." || exit 1
command -v jq >/dev/null 2>&1 || { echo "validate: jq is not installed" >&2; exit 1; }
BASE_REF=${1:-}
if [ -n "$BASE_REF" ]; then
  if ! git rev-parse -q --verify "$BASE_REF^{commit}" >/dev/null; then
    echo "validate: base ref '$BASE_REF' isn't a commit here. Fetch it, or run with no base ref." >&2
    exit 1
  fi
else
  for branch in origin/main main; do
    git rev-parse -q --verify "$branch^{commit}" >/dev/null || continue
    BASE_REF=$(git merge-base HEAD "$branch" 2>/dev/null) || BASE_REF=
    if [ -n "$BASE_REF" ]; then
      echo "validate: no base ref given, so comparing with $(git rev-parse --short "$BASE_REF"), where HEAD meets $branch"
      break
    fi
  done
  [ -n "$BASE_REF" ] || echo "note: no base ref given and no origin/main or main to compare with, so the checks against the base are skipped"
fi

ERRORS=0
err() { echo "error: $1"; ERRORS=$((ERRORS + 1)); }

SCHEMA="https://agent-plugins.org/schemas/1.0.0/plugin.schema.json"
MCP_SCHEMA="https://agent-plugins.org/schemas/1.0.0/mcp.schema.json"
CLAUDE_CATALOG=.claude-plugin/marketplace.json
CODEX_CATALOG=.agents/plugins/marketplace.json
CURSOR_CATALOG=.cursor-plugin/marketplace.json

while IFS= read -r f; do
  jq empty "$f" 2>/dev/null || err "$f isn't valid JSON"
done <<EOF_JSON
$(git ls-files --cached --others --exclude-standard '*.json')
EOF_JSON
[ "$ERRORS" = 0 ] || { echo "$ERRORS errors"; exit 1; }

for catalog in "$CLAUDE_CATALOG" "$CODEX_CATALOG" "$CURSOR_CATALOG"; do
  [ -f "$catalog" ] || err "$catalog is missing"
done

cursor_root=$(jq -r '.metadata.pluginRoot // "."' "$CURSOR_CATALOG")

for dir in plugins/*/; do
  dir=${dir%/}
  plugin=${dir#plugins/}
  [ "$plugin" = _template ] && continue

  [ -f "$dir/README.md" ] || [ -f "README.md" ] || err "$plugin has no README.md"

  root="$dir/plugin.json"
  claude="$dir/.claude-plugin/plugin.json"
  cursor="$dir/.cursor-plugin/plugin.json"
  if [ ! -f "$root" ]; then err "$plugin has no plugin.json"; continue; fi
  if [ ! -f "$claude" ]; then err "$plugin has no .claude-plugin/plugin.json"; continue; fi

  [ "$(jq -r '."$schema" // ""' "$root")" = "$SCHEMA" ] || err "$root needs \"\$schema\": \"$SCHEMA\""
  name=$(jq -r '.name // ""' "$root")
  version=$(jq -r '.version // ""' "$root")
  [ "$name" = "$plugin" ] || err "$root name is '$name', expected '$plugin'"
  printf '%s' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+' || err "$root has no semver version"

  check_manifest() {
    local file=$1
    [ "$(jq -r '.name // ""' "$file")" = "$name" ] || err "$file name differs from plugin.json"
    [ "$(jq -r '.version // ""' "$file")" = "$version" ] || err "$file version $(jq -r '.version' "$file") differs from plugin.json $version"
  }
  check_manifest "$claude"
  [ -f "$cursor" ] && check_manifest "$cursor"

  # Paths a manifest points at.
  for file in "$claude" ${cursor:+"$cursor"}; do
    [ -f "$file" ] || continue
    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      [ -e "$dir/$ref" ] || err "$file points at $ref, which doesn't exist"
    done <<EOF_REFS
$(jq -r '[.outputStyles, .mcpServers, .commands, .agents, .hooks, .skills, .rules] | flatten | map(select(type == "string")) | .[]' "$file")
EOF_REFS
  done

  # Skills.
  skill_count=0
  for skill in "$dir"/skills/*/SKILL.md; do
    [ -f "$skill" ] || continue
    skill_count=$((skill_count + 1))
    front=$(awk 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { exit } infront { print }' "$skill")
    printf '%s\n' "$front" | grep -Eq '^name:[[:space:]]*[^[:space:]]' || err "$skill has no name"
    printf '%s\n' "$front" | grep -Eq '^description:[[:space:]]*[^[:space:]]' || err "$skill has no description"
    desc=$(printf '%s\n' "$front" | sed -nE 's/^description:[[:space:]]*//p' | sed -E 's/^"(.*)"[[:space:]]*$/\1/')
    [ "${#desc}" -le 1024 ] || err "$skill description is ${#desc} characters; the Agent Skills spec allows 1024"
    skill_name=$(printf '%s\n' "$front" | sed -nE 's/^name:[[:space:]]*"?([^"]*)"?[[:space:]]*$/\1/p')
    expected=$(basename "$(dirname "$skill")")
    [ "$skill_name" = "$expected" ] || err "$skill name '$skill_name' differs from its folder '$expected'"
  done
  [ "$skill_count" -gt 0 ] || err "$plugin has no skills/<skill>/SKILL.md"

  if [ -f "$dir/mcp.json" ]; then
    [ "$(jq -r '."$schema" // ""' "$dir/mcp.json")" = "$MCP_SCHEMA" ] || err "$dir/mcp.json needs \"\$schema\": \"$MCP_SCHEMA\""
    jq -e '.mcpServers | type == "object"' "$dir/mcp.json" >/dev/null || err "$dir/mcp.json needs an mcpServers object"
  fi

  # Catalog entries.
  for catalog in "$CLAUDE_CATALOG" "$CODEX_CATALOG" "$CURSOR_CATALOG"; do
    entry=$(jq -c --arg n "$name" '[.plugins[] | select(.name == $n)]' "$catalog")
    count=$(printf '%s' "$entry" | jq 'length')
    if [ "$count" != 1 ]; then
      err "$catalog lists $plugin $count times, expected once"
      continue
    fi
    v=$(printf '%s' "$entry" | jq -r '.[0].version // ""')
    [ -z "$v" ] || [ "$v" = "$version" ] || err "$catalog has $plugin at $v, plugin.json says $version"
    src=$(printf '%s' "$entry" | jq -r '.[0].source | if type == "object" then .path else . end')
    case "$catalog" in
      "$CURSOR_CATALOG") src="$cursor_root/$src" ;;
    esac
    src=${src#./}
    [ "$src" = "$dir" ] || err "$catalog points $plugin at $src, expected $dir"
  done
done

# Every catalog entry is a plugin folder.
for catalog in "$CLAUDE_CATALOG" "$CODEX_CATALOG" "$CURSOR_CATALOG"; do
  while IFS= read -r n; do
    [ -d "plugins/$n" ] || err "$catalog lists $n, which has no plugins/$n folder"
  done <<EOF_NAMES
$(jq -r '.plugins[].name' "$catalog")
EOF_NAMES
done

# concise: the skill's ruleset is the output style's body.
style=plugins/concise/claude/output-styles/concise.md
rules=plugins/concise/skills/concise/rules.md
if [ -f "$style" ] && [ -f "$rules" ]; then
  body=$(awk 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { infront = 0; started = 1; next } !infront { print }' "$style" | sed '/./,$!d')
  if [ "$body" != "$(sed '/./,$!d' "$rules")" ]; then
    err "$rules differs from the body of $style. Change both together."
  fi
fi
cursor_rule=plugins/concise/cursor/rules/concise.mdc
if [ -f "$cursor_rule" ] && [ -f "$rules" ]; then
  body=$(awk 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { infront = 0; next } !infront { print }' "$cursor_rule" | sed '/./,$!d')
  if [ "$body" != "$(sed '/./,$!d' "$rules")" ]; then
    err "$rules differs from the body of $cursor_rule. Change them together."
  fi
  grep -qx 'alwaysApply: true' "$cursor_rule" || err "$cursor_rule needs alwaysApply: true, or Cursor loads it only on request"
fi

# cold-review: the reviewer agent each tool gets says the same thing about itself.
agents=plugins/cold-review
front_field() { # <file> <field>: a markdown agent's frontmatter value
  awk -v f="$2" 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { exit } infront && index($0, f ": ") == 1 { print substr($0, length(f) + 3) }' "$1"
}
toml_field() { # <file> <field>: a one-line string value in the Codex agent's TOML
  sed -nE "s/^$2 = \"(.*)\"$/\\1/p" "$1"
}
md_body() { # <file>: a markdown agent's text after its frontmatter, from its first non-blank line
  awk 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { infront = 0; next } !infront { print }' "$1" | sed '/./,$!d'
}
toml_instructions() { # <file>: the Codex agent's multi-line developer_instructions, from its first non-blank line
  sed -n '/^developer_instructions = """$/,/^"""$/p' "$1" | sed '1d;$d' | sed '/./,$!d'
}
claude_agent=$agents/claude/agents/cold-reviewer.md
cursor_agent=$agents/cursor/agents/cold-reviewer.md
codex_agent=$agents/codex/agents/cold-reviewer.toml
scripts/reviewer-models.sh --check || err "check the reviewer model mappings"
if [ -f "$claude_agent" ]; then
  want_desc=$(front_field "$claude_agent" description)
  want_body=$(md_body "$claude_agent")
  if [ -f "$cursor_agent" ]; then
    [ "$(front_field "$cursor_agent" name)" = cold-reviewer ] || err "$cursor_agent should be named cold-reviewer"
    [ "$(front_field "$cursor_agent" description)" = "$want_desc" ] || err "$cursor_agent description differs from $claude_agent"
    [ -n "$(front_field "$cursor_agent" model)" ] || err "$cursor_agent needs a pinned model"
    [ "$(md_body "$cursor_agent")" = "$want_body" ] || err "$cursor_agent instructions differ from $claude_agent. Change them together."
  else
    err "$cursor_agent is missing"
  fi
  if [ -f "$codex_agent" ]; then
    [ "$(toml_field "$codex_agent" name)" = cold_reviewer ] || err "$codex_agent should be named cold_reviewer"
    [ "$(toml_field "$codex_agent" description)" = "$want_desc" ] || err "$codex_agent description differs from $claude_agent"
    [ -n "$(toml_field "$codex_agent" model)" ] || err "$codex_agent needs a pinned model"
    [ "$(toml_instructions "$codex_agent")" = "$want_body" ] || err "$codex_agent developer_instructions differ from $claude_agent. Write them as a \"\"\" string on lines of their own, and change them together."
    if command -v python3 >/dev/null 2>&1 && python3 -c 'import tomllib' 2>/dev/null; then
      python3 -I -c 'import sys, tomllib; tomllib.load(open(sys.argv[1], "rb"))' "$codex_agent" 2>/dev/null || err "$codex_agent isn't valid TOML"
    fi
  else
    err "$codex_agent is missing"
  fi
fi

# agent-loop: the answer-check cadences stated in prose match GOAL.template.md's
# defaults, so changing one default can't leave another file saying the old one.
loop_skill=plugins/agent-loop/skills/agent-loop

read_goal_defaults() { # <GOAL.template.md text>: "<decision minutes> <wait minutes> <wait hours>", or nothing
  local decision wait
  decision=$(printf '%s\n' "$1" | sed -nE 's/^- How often to check for answers while any decision is open .*\*\*default:\*\* every ([0-9]+) minutes$/\1/p')
  wait=$(printf '%s\n' "$1" | sed -nE 's/^- How often, and for how long, to keep checking once the run waits only on the human.*\*\*default:\*\* every ([0-9]+) minutes, for ([0-9]+) hours?$/\1 \2/p')
  if [ -n "$decision" ] && [ -n "$wait" ]; then printf '%s %s\n' "$decision" "$wait"; fi
}

past_defaults() { # <LOOP.md text>: its list of defaults the plugin has had, as
  # " <decision minutes>... | <wait minutes>:<hours>... ", or nothing.
  # "every 10 or 5 minutes for the decision check, every 20 or 10 minutes for
  # 8 hours, or every 10 minutes for 1 hour, for the wait" becomes
  # " 10 5 | 20:8 10:8 10:1 ".
  local list decision waits group group_hours m out
  list=$(printf '%s\n' "$1" | sed -nE 's/.* has had: every ([0-9]+( or [0-9]+)*) minutes for the decision check, (every [0-9]+( or [0-9]+)* minutes for [0-9]+ hours?(, or every [0-9]+( or [0-9]+)* minutes for [0-9]+ hours?)*),? for the wait\. .*/\1|\3/p')
  [ -n "$list" ] || return 0
  decision=${list%%|*}
  out=" ${decision// or / } | "
  waits=${list#*|}
  waits=${waits//, or every /|every }
  while [ -n "$waits" ]; do
    group=${waits%%|*}
    case "$waits" in *"|"*) waits=${waits#*|} ;; *) waits= ;; esac
    group_hours=$(printf '%s\n' "$group" | sed -nE 's/.* for ([0-9]+) hours?$/\1/p')
    for m in $(printf '%s\n' "$group" | sed -nE 's/^every (.*) minutes for .*/\1/p' | sed 's/ or / /g'); do
      out="$out$m:$group_hours "
    done
  done
  printf '%s\n' "$out"
}

hours_text() { # <hours>: "1 hour" or "<n> hours"
  if [ "$1" = 1 ]; then echo "1 hour"; else echo "$1 hours"; fi
}

if [ -f "$loop_skill/GOAL.template.md" ]; then
  defaults=$(read_goal_defaults "$(cat "$loop_skill/GOAL.template.md")")
  if [ -z "$defaults" ]; then
    err "$loop_skill/GOAL.template.md: can't read the answer-check defaults (\"every N minutes\" and \"every N minutes, for N hours\" or \"for 1 hour\")"
  else
    read -r decision_every wait_every wait_hours <<EOF_DEFAULTS
$defaults
EOF_DEFAULTS
    expect_text() {
      grep -Fq -- "$2" "$1" || err "$1 should say \"$2\" to match the default in $loop_skill/GOAL.template.md"
    }
    expect_text "$loop_skill/LOOP.md" "check every $decision_every minutes, or as the decision-check setting"
    expect_text "$loop_skill/LOOP.md" "every $wait_every minutes for $(hours_text "$wait_hours") after the wait began"

    # LOOP.md lists every default the plugin has had, so a stored, unsourced
    # value equal to one of them follows the current default. The list must hold
    # the current defaults. Given a base ref (CI passes the PR's base), it must
    # also hold the base's defaults, so a change that forgets the outgoing value
    # fails, and every value the base's list held, so none is dropped.
    loop_list=$(past_defaults "$(cat "$loop_skill/LOOP.md")")
    if [ -z "$loop_list" ]; then
      err "$loop_skill/LOOP.md: can't read the list of defaults the plugin has had (\"has had: every N or N minutes for the decision check, every N or N minutes for N hours, or every N minutes for 1 hour, for the wait.\")"
    else
      need_decision="$decision_every"
      need_wait="$wait_every:$wait_hours"
      if [ -n "$BASE_REF" ]; then
        base_goal=$(git show "$BASE_REF:$loop_skill/GOAL.template.md" 2>/dev/null)
        base_defaults=
        [ -z "$base_goal" ] || base_defaults=$(read_goal_defaults "$base_goal")
        if [ -n "$base_defaults" ]; then
          read -r b_decision b_wait_every b_wait_hours <<EOF_BASE
$base_defaults
EOF_BASE
          need_decision="$need_decision $b_decision"
          need_wait="$need_wait $b_wait_every:$b_wait_hours"
        elif [ -n "$base_goal" ]; then
          echo "note: can't read the answer-check defaults in $BASE_REF's $loop_skill/GOAL.template.md, so its defaults aren't required in LOOP.md's list"
        fi
        base_loop=$(git show "$BASE_REF:$loop_skill/LOOP.md" 2>/dev/null)
        base_list=
        [ -z "$base_loop" ] || base_list=$(past_defaults "$base_loop")
        if [ -n "$base_list" ]; then
          base_decisions=${base_list%%|*}
          base_waits=${base_list#*|}
          need_decision="$need_decision $base_decisions"
          need_wait="$need_wait $base_waits"
        elif [ -n "$base_loop" ]; then
          echo "note: can't read the list of defaults the plugin has had in $BASE_REF's $loop_skill/LOOP.md, so its values aren't required in LOOP.md's list"
        fi
      fi
      head_decisions="${loop_list%%|*}"
      head_waits=" ${loop_list#*|}"
      checked=" "
      for v in $need_decision; do
        case "$checked" in *" d$v "*) continue ;; esac
        checked="$checked d$v "
        case "$head_decisions" in *" $v "*) ;; *) err "$loop_skill/LOOP.md: the list of defaults the plugin has had should include every $v minutes for the decision check" ;; esac
      done
      for v in $need_wait; do
        case "$checked" in *" w$v "*) continue ;; esac
        checked="$checked w$v "
        case "$head_waits" in *" $v "*) ;; *) err "$loop_skill/LOOP.md: the list of defaults the plugin has had should include every ${v%%:*} minutes for $(hours_text "${v#*:}") for the wait" ;; esac
      done
    fi
    expect_text "$loop_skill/DECISIONS.md" "checks for answers every $decision_every minutes by default"
    expect_text plugins/agent-loop/README.md "answered decisions every $decision_every minutes"
    expect_text plugins/agent-loop/README.md "every $wait_every minutes for $(hours_text "$wait_hours")"
    # The README's example sleep is one check's interval, and its turn cost per
    # hour with a decision open is two turns (the wait and the reads) per check.
    expect_text plugins/agent-loop/README.md "such as \`sleep $((decision_every * 60))\`"
    expect_text plugins/agent-loop/README.md "with a decision open while subagents work takes about $((120 / decision_every)) more"
    # The wait's turn cost: each check is its sleeps (at most 10 minutes each)
    # plus one turn for the reads. The article before the length is left to the
    # README ("a 1-hour", "an 8-hour").
    wait_sleeps=$(( (wait_every + 9) / 10 ))
    expect_text plugins/agent-loop/README.md "$wait_hours-hour wait takes about $(( wait_hours * 60 * (wait_sleeps + 1) / wait_every )) turns"
  fi
fi

# agent-loop: the merge gate and the loop-review CI job read "the PR's changes"
# with the same jq filter and test, or one could pass a review the other refuses.
changes_filter() { # <file>: the jq filter of its compare call, then same_changes' test
  grep -o "compare/[^ ]* --jq '[^']*'" "$1" | sed "s/.*--jq '//; s/'\$//"
  grep -o "jq -en --argjson a \"\$1\" --argjson b \"\$2\" '[^']*'" "$1"
}
gate_filter=$(changes_filter plugins/agent-loop/harness/review-verdict.sh)
ci_filter=$(changes_filter plugins/agent-loop/templates/ci/loop-review.yml)
if [ "$(printf '%s\n' "$gate_filter" | grep -c .)" != 2 ] || [ "$(printf '%s\n' "$ci_filter" | grep -c .)" != 2 ]; then
  err "agent-loop: can't find the compare filter and same_changes test, once each, in harness/review-verdict.sh or templates/ci/loop-review.yml"
elif [ "$gate_filter" != "$ci_filter" ]; then
  err "agent-loop: harness/review-verdict.sh and templates/ci/loop-review.yml compare the PR's changes with different jq filters or same_changes tests"
fi

# agent-loop: GOAL.template.md's Models section lists every key a provider's
# models.json holds, so a tier added there, such as run_parent, is recorded in
# each goal's tier snapshot.
goal_template=plugins/agent-loop/skills/agent-loop/GOAL.template.md
if [ -f "$goal_template" ]; then
  models_section=$(awk '/^### Models$/ { on = 1; next } on && /^#/ { exit } on { print }' "$goal_template")
  for provider_models in plugins/cold-review/*/models.json; do
    while IFS= read -r tier; do
      [ -n "$tier" ] || continue
      printf '%s\n' "$models_section" | grep -Fq -- "- \`$tier\`" ||
        err "$goal_template: the Models section should list \`$tier\` from $provider_models"
    done <<EOF_TIERS
$(jq -r 'keys[]' "$provider_models")
EOF_TIERS
  done
fi

# Decision records: a new one is named by its date and title, because two open
# pull requests can take the same next number (docs/decisions/README.md).
for record in docs/decisions/*.md; do
  name=${record##*/}
  [ "$name" != README.md ] || continue
  if ! printf '%s\n' "$name" | grep -Eq '^(20[0-9]{2}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])|000[1-9]|00[1-5][0-9]|006[0-2])-[a-z0-9]+(-[a-z0-9]+)*\.md$'; then
    err "$record: name a new decision record by its date and a short title, such as 2026-12-27-short-title.md"
  fi
  grep -Fq "($name)" docs/decisions/README.md || err "$record: docs/decisions/README.md has no line that links it"
done
# 0001 to 0062 are all taken, so a new numbered record reuses one.
for number in $(printf '%s\n' docs/decisions/[0-9][0-9][0-9][0-9]-*.md | sed 's|.*/||' | grep -Ev '^20[0-9]{2}-[0-9]{2}-[0-9]{2}-' | cut -c1-4 | sort | uniq -d); do
  err "docs/decisions: two records are numbered $number; name the newer one by its date and a short title, such as 2026-12-27-short-title.md"
done

if [ "$ERRORS" -gt 0 ]; then
  echo "$ERRORS errors"
  exit 1
fi
echo "All plugins and catalogs agree."
