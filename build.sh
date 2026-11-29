#!/bin/zsh
# Builds Tally.app, installs it to ~/Applications and relaunches it.
set -euo pipefail
cd "${0:A:h}"

swift build -c release
APP=build/Tally.app
./bundle.sh .build/release "$APP"

DEST="$HOME/Applications/Tally.app"
pkill -x Tally || true
# Wait for the old copy to quit before replacing it.
for _ in {1..50}; do pgrep -x Tally >/dev/null || break; sleep 0.1; done
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open "$DEST"
echo "Installed $DEST"
