#!/bin/bash
# Packages build/TaskDeck.app (from ./build.sh) as build/TaskDeck.dmg, with an Applications
# shortcut, and writes build/TaskDeck.json: what the updater reads before downloading the dmg.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/TaskDeck.app"
[ -d "$APP" ] || { echo "Run ./build.sh first." >&2; exit 1; }
PLIST="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
MIN_SYSTEM="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"
# The data version this build saves, so the updater never offers a build that knows an older one.
SCHEMA="$(sed -n 's/^ *static let current = \([0-9][0-9]*\).*/\1/p' Sources/TaskDeck/Sync.swift | head -1)"
[ -n "$SCHEMA" ] || { echo "Could not read SyncSchema.current from Sync.swift." >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/TaskDeck.app"
ln -s /Applications "$STAGE/Applications"
rm -f build/TaskDeck.dmg
hdiutil create -quiet -volname "TaskDeck" -srcfolder "$STAGE" -fs HFS+ -format UDZO build/TaskDeck.dmg

SHA="$(shasum -a 256 build/TaskDeck.dmg | awk '{print $1}')"
cat > build/TaskDeck.json <<JSON
{
  "version": "$VERSION",
  "build": $BUILD,
  "schema": $SCHEMA,
  "minimumSystem": "$MIN_SYSTEM",
  "dmg": "TaskDeck.dmg",
  "sha256": "$SHA"
}
JSON
echo "OK: build/TaskDeck.dmg ($VERSION, build $BUILD, data version $SCHEMA)"
