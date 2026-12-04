# 🔋 MagicBattery — macOS Menu Bar App

<img src="Icon/AppIcon.png" width="128" alt="MagicBattery icon">

A tiny native macOS menu bar app that shows the battery level of your Magic Mouse,
Magic Keyboard and Magic Trackpad at a glance, and notifies you when one runs low.

No dependencies, no Xcode project — two Swift files, compiled by a single script.

## Features

- Menu bar shows the device with the lowest charge as a monochrome symbol
  (mouse, keyboard or trackpad) with its percentage, in the style of the
  system's own menu bar icons; the symbol turns solid below your alert threshold
- Click the icon for a per-device list with a colour-coded battery bar
  (green / orange / red)
- Native notification when a device drops below your alert threshold
- Adjustable threshold (10 / 15 / 20 / 25 / 30%), remembered across restarts
- Automatic check every 30 minutes, plus **Refresh Now** on demand
- Runs as a background agent (no Dock icon)
- **Launch at Login** toggle in the menu, on by default (macOS 13+: listed under
  System Settings → General → Login Items)
- **Automatic updates** from GitHub Releases (see below)

## Download

Grab `BatteryMonitor.app.zip` from the
[latest release](https://github.com/laurensdehoorne/MagicBattery/releases/latest),
unzip it and drag it to `/Applications`.

The app is ad-hoc signed but **not notarised**, so on first launch macOS will
refuse to open it. Right-click the app and choose **Open**, then confirm — you
only need to do this once. Building from source (below) avoids the prompt
entirely. Either way, the app turns on Launch at Login the first time it runs
from `/Applications`.

The app shows up as **MagicBattery**; its file is still `BatteryMonitor.app`
with bundle identifier `com.laurens.batterymonitor`, because installed copies
look for exactly those when they update. The name comes from
`Resources/*.lproj/InfoPlist.strings` (`LSHasLocalizedDisplayName`); the
unlocalized `CFBundleName`/`CFBundleDisplayName` in `Info.plist` must stay
`BatteryMonitor`, matching the file name, or Finder treats the app as renamed
and shows the file name instead.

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
3. Launch it; on its first run it turns on Launch at Login

## Automatic updates

Shortly after launch and then every 6 hours the app checks the
[latest release](https://github.com/laurensdehoorne/MagicBattery/releases/latest).
When its tag is newer than the running version, it downloads
`BatteryMonitor.app.zip` and `BatteryMonitor.app.zip.sig`, and installs only if:

1. the zip carries a valid **Ed25519 signature** from the release key whose
   public half is built into the app (checked before anything is unpacked), and
2. the bundle inside has the right identifier, the advertised version and an
   intact code signature.

It then replaces `/Applications/BatteryMonitor.app` and restarts. Because the
private key is not on GitHub, someone who takes over the GitHub account still
can't push code to installed copies.

- **Check for Updates…** checks immediately and asks before installing
- **Install Updates Automatically** (on by default) turns silent installs off;
  available updates then show up as **Install Update x.y…** in the menu

Versions before 2.2 don't have the updater: install 2.2 or later once by hand.
2.2 itself doesn't check Ed25519 signatures yet; from 2.3 on, every update must be signed.

### Publishing a release

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Info.plist`
2. `bash make_release.sh` builds a universal `build/release/BatteryMonitor.app.zip`
   and signs it into `BatteryMonitor.app.zip.sig`
3. `gh release create v<version> build/release/BatteryMonitor.app.zip build/release/BatteryMonitor.app.zip.sig`

The tag must be `v` plus the version in `Info.plist`, or the updater rejects the download.

### Release signing key

The Ed25519 private key lives only in the maintainer's login Keychain, as
*MagicBattery update signing key*; `Tools/update_signing.swift` creates it
(`generate`), prints the public key (`public-key`) and signs (`sign`).
`make_release.sh` refuses to build if the Keychain key doesn't match
`signingPublicKey` in `Updater.swift`.

**Backup.** The Keychain item is *this device only*: it doesn't sync or move
to a new Mac, and the script can't store it in iCloud Keychain itself (that
needs a Developer ID-signed app). The backup lives in the **Passwords app**
instead, as *MagicBattery update signing key*, so it syncs end-to-end
encrypted via iCloud Keychain. Don't put the key in plain iCloud Drive: without
Advanced Data Protection that isn't end-to-end encrypted, and anyone holding
the key can ship updates every installed copy accepts.

To make the backup:

```bash
swift Tools/update_signing.swift backup ~/Desktop/battery-key.txt
```

Copy the single line from the file into a new password in the Passwords app,
then delete the file with `rm ~/Desktop/battery-key.txt`.

To release from another Mac, paste that line from the Passwords app into a
file there, then:

```bash
swift Tools/update_signing.swift restore ~/Desktop/battery-key.txt
rm ~/Desktop/battery-key.txt
```

`restore` prints the public key; it must equal `signingPublicKey` in
`Updater.swift` (`make_release.sh` checks this too). If the key is lost,
installed copies accept no further updates and have to be reinstalled by hand
with a new key.

The app icon is drawn by `Icon/make_icon.swift`; run `swift Icon/make_icon.swift`
to regenerate `Icon/AppIcon.icns` after changing it.

## Usage

- **Click the menu bar icon** to see each device with its battery bar
- **Refresh Now** forces an immediate check
- **Alert Threshold** sets the level at which you get notified
- **Notifications: On** confirms alerts can be delivered. If they're off it
  reads **Notifications Off. Turn On in System Settings…** and opens the right
  settings page; **Send Test Notification** shows what an alert looks like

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

Untick **Launch at Login** in the menu, choose **Quit MagicBattery**, then:

```bash
rm -rf /Applications/BatteryMonitor.app
```

Versions before 2.2 also left a LaunchAgent behind:

```bash
launchctl unload ~/Library/LaunchAgents/com.laurens.batterymonitor.plist
rm ~/Library/LaunchAgents/com.laurens.batterymonitor.plist
```

## License

MIT — see [LICENSE](LICENSE).
