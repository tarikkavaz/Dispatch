#!/bin/sh
# Links the dispatch-release agent skill into the skill folders of Claude Code and Codex, when
# they exist. A folder or file of the same name that is not a link is left alone.
#
# usage: sh scripts/link-skill.sh <path to skills/dispatch-release>
#   DISPATCH_SKILL=0  skip
set -eu

SKILL="$1"
[ "${DISPATCH_SKILL:-1}" = 0 ] && exit 0
[ -f "$SKILL/SKILL.md" ] || { echo "No skill at $SKILL, not linked." >&2; exit 0; }

for dir in "$HOME/.claude/skills" "$HOME/.codex/skills"; do
  [ -d "$dir" ] || continue
  target="$dir/dispatch-release"
  if [ -e "$target" ] && [ ! -L "$target" ]; then
    echo "Skill not linked: $target exists and is not a link."
    continue
  fi
  ln -sfn "$SKILL" "$target"
  echo "Linked agent skill $target"
done
