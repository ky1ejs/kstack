#!/usr/bin/env bash
# Check the shipped reviewer pins, or refresh them from the provider defaults.
set -eu
cd "$(dirname "$0")/../plugins/cold-review"
case "${1:---check}" in
  --check|--write) ;;
  *) echo "Usage: scripts/reviewer-models.sh [--check|--write]" >&2; exit 2 ;;
esac

for provider in claude codex cursor; do
  config=$provider/models.json
  # A null selector means the account supplies it at intake. The reviewer
  # always needs a concrete pin. Restrict IDs to safe, literal model names.
  if ! jq -e '
    def model: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._:-]*$") and
      (ascii_downcase | . != "inherit" and . != "auto" and . != "default");
    keys == ["fast","orchestrator","strong"] and (.strong | model) and
    ([.orchestrator,.fast] | all(. == null or model)) and
    ([.orchestrator,.strong,.fast] | map(select(. != null) | ascii_downcase) |
      length == (unique | length)) and
    ((.orchestrator // "" | ascii_downcase) as $parent |
      $parent == "" or ([.fast,.strong] | all(. == null or
        (ascii_downcase | split("-") | index($parent) == null))))
  ' "$config" >/dev/null; then
    echo "Invalid tier mapping in $config" >&2
    exit 1
  fi
  strong=$(jq -r .strong "$config")
  if [ "$provider" = codex ]; then
    file=$provider/agents/cold-reviewer.toml
    pattern='^model = '
    pin="model = \"$strong\""
  else
    file=$provider/agents/cold-reviewer.md
    pattern='^model: '
    pin="model: $strong"
  fi
  [ "$(grep -c "$pattern" "$file")" = 1 ] || { echo "Expected one model pin in $file" >&2; exit 1; }
  if [ "${1:-}" = --write ]; then
    sed "s/$pattern.*/$pin/" "$file" > "$file.tmp"
    mv "$file.tmp" "$file"
  elif ! grep -Fxq "$pin" "$file"; then
    echo "$file must use the strong tier from $config. Run scripts/reviewer-models.sh --write." >&2
    exit 1
  fi
done
