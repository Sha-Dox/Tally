#!/bin/zsh
# Builds Tally.app, installs it to ~/Applications and relaunches it.
set -euo pipefail
cd "${0:A:h}"

swift build -c release
APP=build/Tally.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Tally "$APP/Contents/MacOS/Tally"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/" && \
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$APP"

DEST="$HOME/Applications/Tally.app"
pkill -x Tally || true
# Tally stops its Remote Control servers on the way out; wait for it.
for _ in {1..50}; do pgrep -x Tally >/dev/null || break; sleep 0.1; done
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open "$DEST"
echo "Installed $DEST"
