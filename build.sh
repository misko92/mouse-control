#!/bin/bash
# Builds MouseControl.app into ./build and ad-hoc signs it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MouseControl"

APP="build/MouseControl.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MouseControl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
IDENTITY="MouseControl Local Signing"
if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (run setup-signing.command once to keep permissions across rebuilds)"
fi

# Zip for sharing (ditto keeps the code signature intact)
rm -f MouseControl.zip
ditto -c -k --keepParent "$APP" MouseControl.zip
echo "Share copy: MouseControl.zip"

echo
echo "Built $APP"
echo "Run:      open $APP"
echo "Install:  cp -R $APP /Applications/   (then grant Accessibility there)"
