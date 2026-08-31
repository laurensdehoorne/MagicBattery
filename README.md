# 🔋 Battery Monitor — macOS Menu Bar App

A tiny native macOS menu bar app that shows the battery level of your Magic Mouse,
Magic Keyboard and Magic Trackpad at a glance, and notifies you when one runs low.

No dependencies, no Xcode project — one Swift file, compiled by a single script.

## Features

- Menu bar icon reflects the lowest battery level: 🔋 normal, 🪫 low
- Click the icon for a per-device list with a colour-coded battery bar
  (green / orange / red)
- Native notification when a device drops below your alert threshold
- Adjustable threshold (10 / 15 / 20 / 25 / 30%), remembered across restarts
- Automatic check every 30 minutes, plus **Refresh Now** on demand
- Runs as a background agent (no Dock icon), auto-starts on login

## Download

Grab `BatteryMonitor.app.zip` from the
[latest release](https://github.com/laurensdehoorne/MagicBattery/releases/latest),
unzip it and drag it to `/Applications`.

The app is ad-hoc signed but **not notarised**, so on first launch macOS will
refuse to open it. Right-click the app and choose **Open**, then confirm — you
only need to do this once. Building from source (below) avoids the prompt
entirely and also sets up auto-start on login.

## Install from source

### Requirements
- macOS 12 or later
- Xcode Command Line Tools

If you don't have Xcode CLT yet, install them first:

```bash
xcode-select --install
```

### One-step install

```bash
bash build_and_install.sh
```

This will:
1. Compile the Swift source into a native app
2. Copy it to `/Applications/BatteryMonitor.app`
3. Register it as a login item via launchd (auto-starts on boot)
4. Launch it immediately

## Usage

- **Click the menu bar icon** to see each device with its battery bar
- **Refresh Now** forces an immediate check
- **Alert Threshold** sets the level at which you get notified

Devices are read from IOKit's `AppleDeviceManagementHIDEventService`, so only
peripherals that are currently paired and connected show up.

## Troubleshooting

**No low-battery notifications?** The bundle's code-signing identifier has to
match `CFBundleIdentifier`, or macOS rejects the authorization request with
`UNErrorDomain error 1` and the app never appears under *System Settings →
Notifications*. `build_and_install.sh` handles this; if you bundle the app by
hand, sign it yourself:

```bash
codesign --force --sign - --identifier com.laurens.batterymonitor BatteryMonitor.app
```

**Device missing from the list?** Only peripherals that are currently paired and
connected over Bluetooth expose a battery level. Renamed devices are fine — the
match is on "Magic Mouse" / "Magic Keyboard" / "Magic Trackpad" appearing
anywhere in the product name.

## Uninstall

```bash
launchctl unload ~/Library/LaunchAgents/com.laurens.batterymonitor.plist
rm ~/Library/LaunchAgents/com.laurens.batterymonitor.plist
rm -rf /Applications/BatteryMonitor.app
```

## License

MIT — see [LICENSE](LICENSE).
