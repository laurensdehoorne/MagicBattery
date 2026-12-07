import Cocoa
import IOKit
import UserNotifications

// ── Battery data ──────────────────────────────────────────────────────────────

struct DeviceInfo {
    let name: String
    let battery: Int?
}

func fetchBatteries() -> [DeviceInfo] {
    var results: [DeviceInfo] = []

    let matching = IOServiceMatching("AppleDeviceManagementHIDEventService")
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(iterator) }

    var service = IOIteratorNext(iterator)
    while service != 0 {
        defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any],
              let name = props["Product"] as? String
        else { continue }

        let n = name.lowercased()
        guard n.contains("magic mouse") || n.contains("magic keyboard") || n.contains("magic trackpad") else { continue }

        results.append(DeviceInfo(name: name, battery: props["BatteryPercent"] as? Int))
    }

    var seen: [String: DeviceInfo] = [:]
    for d in results {
        if let existing = seen[d.name] {
            if (d.battery ?? -1) > (existing.battery ?? -1) { seen[d.name] = d }
        } else { seen[d.name] = d }
    }
    return Array(seen.values).sorted { $0.name < $1.name }
}

// ── App delegate ──────────────────────────────────────────────────────────────

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuDelegate {

    var statusItem: NSStatusItem!
    var timer: Timer?
    var lastDevices: [DeviceInfo] = []
    var notifiedDevices = Set<String>()

    // nil while the authorization prompt is still pending
    var notificationsAuthorized: Bool?

    let updater = Updater()
    var loginItem: NSMenuItem?
    var notificationItem: NSMenuItem?
    var testNotificationItem: NSMenuItem?
    var notificationStatus: UNAuthorizationStatus = .notDetermined

    // UNUserNotificationCenter throws if the process is not inside an app
    // bundle, which is the case when running the raw swiftc output directly.
    let isBundled = Bundle.main.bundleIdentifier != nil

    // Threshold stored in UserDefaults so it survives restarts
    var lowThreshold: Int {
        get { let v = UserDefaults.standard.integer(forKey: "alertThreshold"); return v > 0 ? v : 20 }
        set { UserDefaults.standard.set(newValue, forKey: "alertThreshold") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        if isBundled {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                if let error { NSLog("BatteryMonitor: notification authorization failed: \(error.localizedDescription)") }
                // Back on main: the launch-time check was skipped while this was
                // pending, so run it now rather than waiting for the next tick.
                Task { @MainActor in
                    self?.notificationsAuthorized = granted
                    self?.checkNotifications()
                    self?.refreshNotificationStatus()
                }
            }
        } else {
            notificationsAuthorized = false
        }

        LoginItem.setUpAtLaunch()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)

        buildMenu()
        refresh()

        // Bluetooth devices connect after launch and after sleep, so poll often
        // (a cheap IORegistry read) and re-read right after wake.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                // Devices often reconnect a few seconds after the Mac wakes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated { self?.refresh() } }
            }
        }

        updater.onStateChange = { [weak self] in self?.buildMenu() }
        updater.start()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }

    // ── Refresh ──────────────────────────────────────────────────────────────

    func refresh() {
        lastDevices = fetchBatteries()
        updateStatusBar()
        buildMenu()
        checkNotifications()
    }

    func updateStatusBar() {
        guard let button = statusItem.button else { return }
        let lowest = lastDevices.filter { $0.battery != nil }.min { $0.battery! < $1.battery! }

        // Glyph of the device with the lowest charge, plus its percentage, as a
        // monochrome template image like the system's own menu bar extras. A
        // battery glyph would be mistaken for the Mac's own battery indicator.
        // Below the alert threshold the glyph switches to its filled variant.
        let isLow = (lowest?.battery ?? 100) < lowThreshold
        let base = lowest.map { deviceSymbol($0.name) } ?? "magicmouse"
        let description = lowest.map { "\($0.name): \($0.battery!)% (lowest)" } ?? "No Magic peripherals connected"

        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = [isLow ? base + ".fill" : base, base, "computermouse"]
            .lazy.compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: description) }
            .first?.withSymbolConfiguration(config)

        if let image {
            image.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.title = lowest.map { " \($0.battery!)%" } ?? ""
        } else {
            button.image = nil
            button.title = lowest.map { "\(isLow ? "🪫" : "🔋") \($0.battery!)%" } ?? "🔋"
        }
        button.toolTip = description
    }

    func deviceSymbol(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("keyboard") { return "keyboard" }
        if n.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        return "magicmouse"
    }

    // ── Menu ─────────────────────────────────────────────────────────────────

    func buildMenu() {
        let menu = NSMenu()

        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.attributedTitle = NSAttributedString(string: "MAGIC PERIPHERALS", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ])
        menu.addItem(header)
        menu.addItem(.separator())

        if lastDevices.isEmpty {
            let empty = NSMenuItem(title: "No devices found", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for device in lastDevices { menu.addItem(makeDeviceItem(device)) }
        }

        menu.addItem(.separator())

        // Refresh
        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshClicked), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        // Threshold submenu
        let threshParent = NSMenuItem(title: "Alert Threshold: \(lowThreshold)%", action: nil, keyEquivalent: "")
        let threshSub = NSMenu()
        for pct in [10, 15, 20, 25, 30] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(thresholdClicked(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            item.state = pct == lowThreshold ? .on : .off
            threshSub.addItem(item)
        }
        threshParent.submenu = threshSub
        menu.addItem(threshParent)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(loginClicked), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        loginItem = login
        updateLoginItem()

        // Notification permission: shows when alerts can't be delivered and
        // offers the fix, plus a test so the user can see one arrive.
        let notif = NSMenuItem(title: "", action: #selector(notificationStatusClicked), keyEquivalent: "")
        notif.target = self
        menu.addItem(notif)
        notificationItem = notif
        let test = NSMenuItem(title: "Send Test Notification", action: #selector(testNotificationClicked), keyEquivalent: "")
        test.target = self
        menu.addItem(test)
        testNotificationItem = test
        updateNotificationItems()

        menu.addItem(.separator())
        for item in updater.menuItems() { menu.addItem(item) }

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MagicBattery", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        menu.delegate = self
        statusItem.menu = menu
    }

    func makeDeviceItem(_ device: DeviceInfo) -> NSMenuItem {
        let item = NSMenuItem()
        var shortName = device.name
        if let paren = shortName.firstIndex(of: "(") {
            shortName = String(shortName[..<paren]).trimmingCharacters(in: .whitespaces)
        }
        if let pct = device.battery {
            let icon = deviceIcon(device.name)
            item.title = "\(icon) \(shortName)"
            item.view = BatteryMenuView(name: shortName, icon: icon, percent: pct, low: pct < lowThreshold)
        } else {
            item.title = "❓ \(shortName) — not connected"
            item.isEnabled = false
        }
        return item
    }

    func deviceIcon(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("mouse")    { return "🖱️" }
        if n.contains("keyboard") { return "⌨️" }
        if n.contains("trackpad") { return "⬜" }
        return "📱"
    }

    // ── Notifications ────────────────────────────────────────────────────────

    func checkNotifications() {
        // Still waiting on the authorization callback: skip without marking
        // anything, so the first low-battery alert isn't silently swallowed.
        guard let authorized = notificationsAuthorized, authorized else { return }

        for device in lastDevices {
            guard let pct = device.battery else { continue }
            if pct < lowThreshold {
                if !notifiedDevices.contains(device.name) {
                    sendNotification(device: device.name, percent: pct)
                    notifiedDevices.insert(device.name)
                }
            } else {
                notifiedDevices.remove(device.name)
            }
        }
    }

    func sendNotification(device: String, percent: Int) {
        let content = UNMutableNotificationContent()
        content.title = "🪫 Low Battery: \(device)"
        content.body  = "Battery at \(percent)% — please charge soon!"
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "battery-\(device)", content: content, trigger: nil)
        )
    }

    // ── Actions ──────────────────────────────────────────────────────────────

    @objc func refreshClicked() { refresh() }

    @objc func loginClicked() {
        do {
            try LoginItem.set(!LoginItem.isEnabled || LoginItem.needsApproval)
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        updateLoginItem()
    }

    // Can be switched off in System Settings too, so refresh on every open.
    func menuWillOpen(_ menu: NSMenu) {
        updateLoginItem()
        refreshNotificationStatus()
    }

    // ── Notification permission ──────────────────────────────────────────────

    /// Re-reads the permission (it can change in System Settings at any time).
    func refreshNotificationStatus() {
        guard isBundled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                guard let self else { return }
                self.notificationStatus = status
                self.notificationsAuthorized = (status == .authorized || status == .provisional)
                self.updateNotificationItems()
                self.checkNotifications()
            }
        }
    }

    func updateNotificationItems() {
        guard let item = notificationItem, let test = testNotificationItem else { return }
        item.isHidden = !isBundled
        test.isHidden = !isBundled
        switch notificationStatus {
        case .authorized, .provisional:
            item.title = "Notifications: On"
            item.state = .on
            item.isEnabled = false
            test.isEnabled = true
        case .denied:
            item.title = "Notifications Off. Turn On in System Settings…"
            item.state = .off
            item.isEnabled = true
            test.isEnabled = false
        default:
            item.title = "Allow Notifications…"
            item.state = .off
            item.isEnabled = true
            test.isEnabled = false
        }
    }

    @objc func notificationStatusClicked() {
        if notificationStatus == .notDetermined {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
                if let error { NSLog("BatteryMonitor: notification authorization failed: \(error.localizedDescription)") }
                Task { @MainActor in self?.refreshNotificationStatus() }
            }
        } else {
            openNotificationSettings()
        }
    }

    func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let urls = ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)",
                    "x-apple.systempreferences:com.apple.preference.notifications"]
        for case let url? in urls.map(URL.init(string:)) where NSWorkspace.shared.open(url) { return }
    }

    @objc func testNotificationClicked() {
        let content = UNMutableNotificationContent()
        content.title = "MagicBattery"
        if let lowest = lastDevices.filter({ $0.battery != nil }).min(by: { $0.battery! < $1.battery! }) {
            content.body = "Notifications work. Lowest: \(lowest.name) at \(lowest.battery!)%. You'll be alerted below \(lowThreshold)%."
        } else {
            content.body = "Notifications work. You'll be alerted when a Magic peripheral drops below \(lowThreshold)%."
        }
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "battery-test", content: content, trigger: nil)
        ) { error in
            if let error { NSLog("BatteryMonitor: test notification failed: \(error.localizedDescription)") }
        }
    }

    func updateLoginItem() {
        guard let item = loginItem else { return }
        item.isHidden = !isBundled
        item.state = LoginItem.isEnabled && !LoginItem.needsApproval ? .on : .off
        item.title = LoginItem.needsApproval ? "Launch at Login (approve in System Settings…)" : "Launch at Login"
    }

    @objc func thresholdClicked(_ sender: NSMenuItem) {
        lowThreshold = sender.tag
        notifiedDevices.removeAll()   // re-evaluate with new threshold
        refresh()
    }
}

// ── Custom menu row view ──────────────────────────────────────────────────────

@MainActor
class BatteryMenuView: NSView {
    let name: String
    let icon: String
    let percent: Int
    let isLow: Bool

    init(name: String, icon: String, percent: Int, low: Bool) {
        self.name = name; self.icon = icon; self.percent = percent; self.isLow = low
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 40))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if isHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
            bounds.fill()
        }

        let labelColor = isHighlighted ? NSColor.white : NSColor.labelColor
        let subColor   = isHighlighted ? NSColor.white.withAlphaComponent(0.75) : NSColor.secondaryLabelColor

        // Percentage — draw first to know its width
        let pctColor = isLow ? (isHighlighted ? NSColor.white : NSColor.systemRed) : subColor
        let pctStr = NSAttributedString(string: "\(percent)%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: pctColor
        ])
        let pctW = pctStr.size().width
        let pctX = bounds.width - pctW - 14
        pctStr.draw(at: NSPoint(x: pctX, y: 22))

        // Name — clipped so it never overlaps the percentage
        let nameStr = NSAttributedString(string: "\(icon)  \(name)", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: labelColor
        ])
        nameStr.draw(with: NSRect(x: 14, y: 21, width: pctX - 14 - 8, height: 18),
                     options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])

        // Battery bar
        let barX: CGFloat = 14, barY: CGFloat = 9
        let barW: CGFloat = bounds.width - 28, barH: CGFloat = 6, radius: CGFloat = 3

        let trackPath = NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: barW, height: barH), xRadius: radius, yRadius: radius)
        (isHighlighted ? NSColor.white.withAlphaComponent(0.3) : NSColor.tertiaryLabelColor).setFill()
        trackPath.fill()

        let fillColor: NSColor = isLow ? .systemRed : (percent < 50 ? .systemOrange : .systemGreen)
        fillColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: max(barH, barW * CGFloat(percent) / 100), height: barH),
                     xRadius: radius, yRadius: radius).fill()
    }

    var isHighlighted: Bool = false { didSet { needsDisplay = true } }

    override func mouseEntered(with event: NSEvent) { isHighlighted = true }
    override func mouseExited(with event: NSEvent)  { isHighlighted = false }

    // The menu keeps these views alive between openings and moves them to a new
    // window each time, so adding the tracking area in viewDidMoveToWindow
    // stacked up a duplicate on every open. updateTrackingAreas also keeps the
    // rect in step with the view's real width.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isHighlighted = false   // clear stale highlight from the previous opening
    }
}

// ── Entry point ───────────────────────────────────────────────────────────────

@main
struct BatteryMonitorApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
