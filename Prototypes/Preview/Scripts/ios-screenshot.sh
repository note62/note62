#!/bin/sh
# Usage: Scripts/ios-screenshot.sh "<note path in the vault>" <output name> [scroll line]
# Launches the installed iOS prototype in the booted simulator on a note and saves a screenshot.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUNDLE=com.note62.proto.preview.ios
cd "$(dirname "$0")/.." || exit 1
xcrun simctl terminate booted "$BUNDLE" >/dev/null 2>&1
if [ -n "$3" ]; then
  xcrun simctl launch booted "$BUNDLE" --note "$1" --screenshot --scroll-line "$3" >/dev/null
else
  xcrun simctl launch booted "$BUNDLE" --note "$1" --screenshot >/dev/null
fi
sleep 9
mkdir -p screenshots
xcrun simctl io booted screenshot "screenshots/$2.png"
