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

## Install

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

## Uninstall

```bash
launchctl unload ~/Library/LaunchAgents/com.laurens.batterymonitor.plist
rm ~/Library/LaunchAgents/com.laurens.batterymonitor.plist
rm -rf /Applications/BatteryMonitor.app
```

## License

MIT — see [LICENSE](LICENSE).
