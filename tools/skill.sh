#!/bin/sh
# Copy the part of docs/agents.md that is written for agents into the skill.
# Usage: tools/skill.sh
set -eu
cd "$(dirname "$0")/.."
skill=skills/doom/SKILL.md
next=$(mktemp)
trap 'rm -f "$next"' EXIT
sed '/^## Tools$/,$d' "$skill" > "$next"
sed -n '/^## Tools$/,$p' docs/agents.md >> "$next"
cat "$next" > "$skill"
