#!/bin/bash
# One build-and-open entry point; does not install or change OpenClaw.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)"
ARCH="$(uname -m)"
OUT="$HOME/Library/Application Support/Kelvin/DesktopBuilds/$(date +%Y%m%d-%H%M%S)-$ARCH-unified"
# Finder does not inherit the interactive terminal PATH.
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin:$HOME/.npm-global/bin:/usr/bin:/bin"
if [[ -d "$HOME/.nvm/versions/node" ]]; then
    for v in "$HOME"/.nvm/versions/node/*/bin; do [[ ! -d "$v" ]] || export PATH="$PATH:$v"; done
fi
KELVIN_CREATE_DMG=1 bash "$HERE/build-macos.sh" "$ARCH" "$OUT"
/usr/bin/open "$OUT/Kelvin.app"
printf '\nUnified distribution:\n%s\n' "$OUT"
