#!/usr/bin/env bash
# Installs the unpacked AERO>>DSP folder for this user only (no sudo): a
# menu entry and an `aero-dsp` command. Run it again after unpacking a newer
# version; ./install.sh --remove takes the menu entry and command away
# (your captures, presets and riffs in ~/.local/share/aero-dsp stay).
set -euo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
BIN="$HOME/.local/bin"
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ICONS="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/scalable/apps"
if [[ "${1:-}" == --remove ]]; then
  rm -f "$BIN/aero-dsp" "$APPS/aero-dsp.desktop" "$ICONS/aero-dsp.svg"
  echo "Removed the AERO>>DSP menu entry and command."
  exit 0
fi
mkdir -p "$BIN" "$APPS" "$ICONS"
ln -sfn "$HERE/bin/aero-dsp" "$BIN/aero-dsp"
cp "$HERE/share/icons/hicolor/scalable/apps/aero-dsp.svg" "$ICONS/"
sed "s|^Exec=.*|Exec=$HERE/bin/aero-dsp|" \
  "$HERE/share/applications/aero-dsp.desktop" >"$APPS/aero-dsp.desktop"
command -v update-desktop-database >/dev/null && update-desktop-database "$APPS" 2>/dev/null || true
echo "Installed. Open AERO>>DSP from your app menu."
