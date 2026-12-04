#!/bin/bash
# Builds the universal BatteryMonitor.app.zip that the auto-updater downloads.
#
# Release checklist:
#   1. Bump CFBundleShortVersionString (and CFBundleVersion) in Info.plist
#   2. bash make_release.sh
#   3. gh release create v<version> build/release/BatteryMonitor.app.zip
#
# The tag must be "v" + CFBundleShortVersionString exactly: the updater refuses
# a download whose version doesn't match the tag it was advertised under.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="BatteryMonitor"
OUT="$SCRIPT_DIR/build/release"
APP="$OUT/$APP_NAME.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SCRIPT_DIR/Info.plist")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SCRIPT_DIR/Info.plist")"

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for ARCH in arm64 x86_64; do
    swiftc -parse-as-library -O \
        "$SCRIPT_DIR/BatteryMonitor.swift" "$SCRIPT_DIR/Updater.swift" "$SCRIPT_DIR/LoginItem.swift" \
        -target "$ARCH-apple-macos12.0" \
        -framework Cocoa -framework IOKit \
        -o "$OUT/$APP_NAME-$ARCH"
done
lipo -create "$OUT/$APP_NAME-arm64" "$OUT/$APP_NAME-x86_64" -output "$APP/Contents/MacOS/$APP_NAME"
rm "$OUT/$APP_NAME-arm64" "$OUT/$APP_NAME-x86_64"

cp "$SCRIPT_DIR/Info.plist" "$APP/Contents/"
cp "$SCRIPT_DIR/Icon/AppIcon.icns" "$APP/Contents/Resources/"

# Identifier must match CFBundleIdentifier (notifications, and the updater checks it)
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict "$APP"

ditto -c -k --norsrc --noextattr --keepParent "$APP" "$OUT/$APP_NAME.app.zip"

echo "Built $OUT/$APP_NAME.app.zip (version $VERSION)"
echo "Publish with: gh release create v$VERSION \"$OUT/$APP_NAME.app.zip\""
