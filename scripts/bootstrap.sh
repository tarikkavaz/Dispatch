#!/bin/sh
# Installs or updates Dispatch in one step, without a Git clone: downloads the source as a
# tarball, builds a release binary, installs it and runs `dispatch setup` when there is no user
# config yet.
#
# usage: curl -fsSL https://raw.githubusercontent.com/tarikkavaz/Dispatch/master/scripts/bootstrap.sh | sh
#   DISPATCH_REF     branch or tag to build (default: master)
#   DISPATCH_HOME    where the source and build cache live (default: ~/.local/share/dispatch)
#   BIN_DIR          where the `dispatch` binary goes (default: ~/.local/bin)
#   DISPATCH_CONFIG  user config path (default: ~/.config/dispatch/config.json)
#   DISPATCH_SKILL=0 do not link the dispatch-release agent skill into ~/.claude/skills and
#                    ~/.codex/skills
#
# Run it again to update; the user config is kept.
set -eu

REPO="tarikkavaz/Dispatch"
REF="${DISPATCH_REF:-master}"
HOME_DIR="${DISPATCH_HOME:-$HOME/.local/share/dispatch}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
CONFIG="${DISPATCH_CONFIG:-$HOME/.config/dispatch/config.json}"
SRC="$HOME_DIR/src"

fail() { echo "error: $*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "Dispatch runs on macOS only."
command -v curl >/dev/null || fail "curl not found."
command -v swift >/dev/null || fail "swift not found. Install Xcode or the command-line tools: xcode-select --install"

case "$REF" in
  v[0-9]*) URL="https://github.com/$REPO/archive/refs/tags/$REF.tar.gz" ;;
  *) URL="https://github.com/$REPO/archive/refs/heads/$REF.tar.gz" ;;
esac

mkdir -p "$HOME_DIR"
TMP="$(mktemp -d "$HOME_DIR/download.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading $REPO ($REF)"
curl -fsSL "$URL" | tar -xz -C "$TMP" --strip-components 1 \
  || fail "download failed: $URL"

# Keep the previous build cache, so an update only compiles what changed.
if [ -d "$SRC/.build" ]; then mv "$SRC/.build" "$TMP/.build"; fi
rm -rf "$SRC"
mv "$TMP" "$SRC"
trap - EXIT

echo "Building (the first build takes a minute)"
(cd "$SRC" && swift build -c release) || fail "build failed in $SRC"

mkdir -p "$BIN_DIR"
# Remove first: copying onto a symlink would overwrite the file it points to.
rm -f "$BIN_DIR/dispatch"
cp "$SRC/.build/release/dispatch" "$BIN_DIR/dispatch"
echo "Installed $BIN_DIR/dispatch ($("$BIN_DIR/dispatch" --version))"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "Note: $BIN_DIR is not on PATH. Add it to your shell profile." ;;
esac

sh "$SRC/scripts/link-skill.sh" "$SRC/skills/dispatch-release"

if [ -f "$CONFIG" ]; then
  echo "User config: $CONFIG (kept; run \`dispatch setup --force\` to change it)"
elif (exec </dev/tty) 2>/dev/null; then
  # Piped into sh, standard input is this script, so setup reads the terminal instead.
  "$BIN_DIR/dispatch" setup </dev/tty
else
  echo "No user config yet. Run \`dispatch setup\` to write $CONFIG."
fi
