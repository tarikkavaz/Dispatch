#!/bin/sh
# Builds Dispatch, links it into a folder on PATH and writes the user config when there is none.
#
# usage: sh scripts/install.sh
#   BIN_DIR          where the `dispatch` link goes (default: ~/.local/bin)
#   DISPATCH_CONFIG  user config path (default: ~/.config/dispatch/config.json)
#   DISPATCH_SKILL=0 do not link the dispatch-release agent skill into ~/.claude/skills and
#                    ~/.codex/skills
#
# Run it again after a `git pull` to rebuild; an existing user config is kept.
set -eu
cd "$(dirname "$0")/.."

BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
CONFIG="${DISPATCH_CONFIG:-$HOME/.config/dispatch/config.json}"

swift build -c release
mkdir -p "$BIN_DIR"
ln -sf "$PWD/.build/release/dispatch" "$BIN_DIR/dispatch"
echo "Linked $BIN_DIR/dispatch -> $PWD/.build/release/dispatch"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "Note: $BIN_DIR is not on PATH. Add it to your shell profile." ;;
esac

sh scripts/link-skill.sh "$PWD/skills/dispatch-release"

if [ -f "$CONFIG" ]; then
  echo "User config: $CONFIG (kept; run \`dispatch setup --force\` to change it)"
else
  "$BIN_DIR/dispatch" setup
fi
