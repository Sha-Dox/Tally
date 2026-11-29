#!/bin/zsh
# Assembles and signs Tally.app from a SwiftPM build: bundle.sh <bin dir> <app path>.
# Signs ad-hoc unless SIGN_IDENTITY is set; RUNTIME=1 adds the hardened runtime.
set -euo pipefail
BIN=$1 APP=$2
IDENTITY=${SIGN_IDENTITY:--}
OPTS=(--force --sign "$IDENTITY" --timestamp=none)
[[ ${RUNTIME:-0} == 1 ]] && OPTS+=(--options runtime)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/Tally" "$APP/Contents/MacOS/Tally"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
# ditto keeps the framework's symlinks.
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

# Sparkle's helpers first, inside out, then the framework, then the app.
SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign "${OPTS[@]}" "$SP/XPCServices/Installer.xpc"
codesign "${OPTS[@]}" --preserve-metadata=entitlements "$SP/XPCServices/Downloader.xpc"
codesign "${OPTS[@]}" "$SP/Autoupdate"
codesign "${OPTS[@]}" "$SP/Updater.app"
codesign "${OPTS[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
codesign "${OPTS[@]}" ${ENTITLEMENTS:+--entitlements "$ENTITLEMENTS"} "$APP"
codesign --verify --strict --deep "$APP"
