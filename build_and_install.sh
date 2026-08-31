#!/bin/bash
# This script compiles and installs the Battery Monitor menu bar app

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="BatteryMonitor"
BUILD_DIR="$SCRIPT_DIR/build"
APP_DEST="/Applications/$APP_NAME.app"

echo "🔋 Building Battery Monitor..."

# Check for Swift
if ! command -v swiftc &>/dev/null; then
    osascript -e 'display alert "Missing Requirement" message "Xcode Command Line Tools are required.\n\nRun this in Terminal:\n\nxcode-select --install" buttons {"OK"} default button 1'
    exit 1
fi

mkdir -p "$BUILD_DIR"

# Compile
# Checked with `if !` rather than `$?`: under `set -e` a failing swiftc aborts
# the script before any exit-status check runs, so the alert never appeared.
if ! swiftc "$SCRIPT_DIR/BatteryMonitor.swift" \
    -o "$BUILD_DIR/$APP_NAME" \
    -framework Cocoa \
    -framework IOKit \
    2>&1
then
    osascript -e 'display alert "Build Failed" message "Could not compile Battery Monitor. Check Terminal for errors." buttons {"OK"} default button 1'
    exit 1
fi

# Bundle
mkdir -p "$BUILD_DIR/$APP_NAME.app/Contents/MacOS"
mkdir -p "$BUILD_DIR/$APP_NAME.app/Contents/Resources"
cp "$BUILD_DIR/$APP_NAME" "$BUILD_DIR/$APP_NAME.app/Contents/MacOS/"
cp "$SCRIPT_DIR/Info.plist" "$BUILD_DIR/$APP_NAME.app/Contents/"

# Ad-hoc sign the bundle with an identifier matching CFBundleIdentifier.
# The linker's automatic ad-hoc signature uses the executable's filename
# ("BatteryMonitor") instead, and UserNotifications rejects that mismatch with
# UNErrorDomain error 1 — which silently disabled every low-battery alert.
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SCRIPT_DIR/Info.plist")"
codesign --force --sign - --identifier "$BUNDLE_ID" "$BUILD_DIR/$APP_NAME.app"

# Move to Applications
if [ -d "$APP_DEST" ]; then
    rm -rf "$APP_DEST"
fi
cp -r "$BUILD_DIR/$APP_NAME.app" "$APP_DEST"

# Register as login item (launchd)
PLIST="$HOME/Library/LaunchAgents/com.laurens.batterymonitor.plist"
cat > "$PLIST" << PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.laurens.batterymonitor</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_DEST/Contents/MacOS/$APP_NAME</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
</dict>
</plist>
PLIST_EOF

launchctl unload "$PLIST" 2>/dev/null || true
launchctl load "$PLIST"

osascript -e 'display alert "✅ Installed!" message "Battery Monitor is now running in your menu bar.\n\nIt will also auto-start on login." buttons {"Great!"} default button 1'

# Launch immediately
open "$APP_DEST"
