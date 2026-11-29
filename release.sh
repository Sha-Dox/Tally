#!/bin/zsh
# Builds a distributable Tally-<version>.zip in build/ without installing.
# Signs ad-hoc by default; set SIGN_IDENTITY to a "Developer ID Application"
# identity (and notarize the zip) before sharing it outside this Mac.
set -euo pipefail
cd "${0:A:h}"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)

APP=build/Tally.app
# The hardened runtime (needed for notarizing) needs a real identity: with
# ad-hoc signing it refuses to load the embedded Sparkle framework.
RUNTIME=$([[ -n ${SIGN_IDENTITY:-} ]] && echo 1 || echo 0) ./bundle.sh "$BIN" "$APP"

ZIP="build/Tally-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
# Unversioned copy for install.sh's releases/latest/download/Tally.zip link.
cp "$ZIP" build/Tally.zip

# The update feed, signed with the EdDSA key in the login keychain (from
# Sparkle's generate_keys --account tally). Release notes come from
# NOTES=<markdown file>. Upload appcast.xml with the zips: the app reads it
# from releases/latest/download/appcast.xml.
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist)
DOWNLOADS=${DOWNLOADS:-https://github.com/Sha-Dox/Tally/releases/download/v$VERSION}
SIGNATURE=$(.build/artifacts/sparkle/Sparkle/bin/sign_update --account tally "$ZIP")
NOTES_TEXT=$([[ -n ${NOTES:-} ]] && cat "$NOTES" || echo "")
cat > build/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tally</title>
    <item>
      <title>Tally $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description sparkle:format="plain-text"><![CDATA[$NOTES_TEXT]]></description>
      <enclosure url="$DOWNLOADS/Tally-$VERSION.zip" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML
echo "Built $ZIP (and build/Tally.zip, build/appcast.xml)"
