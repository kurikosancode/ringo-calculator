#!/usr/bin/env bash
# Installs "Ringo Lyrics" launchers:
#   - start-menu entry (~/.local/share/applications)
#   - Desktop icon (~/Desktop, or $(xdg-user-dir DESKTOP))
# Uses the venv python (tools/lyrics_generator/.venv) when present and
# the transparent app icon. Safe to re-run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PYTHON="$SCRIPT_DIR/.venv/bin/python"
if [ ! -x "$PYTHON" ]; then
  PYTHON="$(command -v python3)"
fi
ICON="$PROJECT_ROOT/assets/images/app_icon.png"

APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
DESKTOP_FOLDER="$(xdg-user-dir DESKTOP 2>/dev/null || true)"
if [ -z "$DESKTOP_FOLDER" ]; then
  DESKTOP_FOLDER="$HOME/Desktop"
fi

write_desktop() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  cat > "$target" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Ringo Lyrics
Comment=Generate lyric timing JSON from MP3s
Exec="$PYTHON" "$SCRIPT_DIR/gui.py"
Icon=$ICON
Path=$SCRIPT_DIR
Terminal=false
Categories=AudioVideo;
StartupNotify=true
EOF
  chmod +x "$target"
  # Cinnamon/GNOME need the trusted flag or the Desktop icon shows as a text file.
  if command -v gio >/dev/null 2>&1; then
    gio set "$target" metadata::trusted true >/dev/null 2>&1 || true
  fi
}

# Remove launchers under the old name so there are no duplicates.
rm -f "$APPS_DIR/ringo-lyrics-generator.desktop" \
      "$DESKTOP_FOLDER/Ringo Lyrics Generator.desktop"

write_desktop "$APPS_DIR/ringo-lyrics.desktop"
echo "Installed start-menu entry: $APPS_DIR/ringo-lyrics.desktop"

if [ -d "$DESKTOP_FOLDER" ]; then
  write_desktop "$DESKTOP_FOLDER/Ringo Lyrics.desktop"
  echo "Installed Desktop shortcut: $DESKTOP_FOLDER/Ringo Lyrics.desktop"
fi

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
fi

echo "Launch manually with: \"$PYTHON\" \"$SCRIPT_DIR/gui.py\""
