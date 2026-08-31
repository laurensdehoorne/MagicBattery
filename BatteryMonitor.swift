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

class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    var statusItem: NSStatusItem!
    var timer: Timer?
    var lastDevices: [DeviceInfo] = []
    var notifiedDevices = Set<String>()

    // nil while the authorization prompt is still pending
    var notificationsAuthorized: Bool?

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
                DispatchQueue.main.async {
                    self?.notificationsAuthorized = granted
                    self?.checkNotifications()
                }
            }
        } else {
            notificationsAuthorized = false
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)

        buildMenu()
        refresh()

        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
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
        let levels = lastDevices.compactMap { $0.battery }
        guard let min = levels.min() else { button.title = "🔋"; return }
        button.title = min < lowThreshold ? "🪫" : "🔋"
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

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Battery Monitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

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

    @objc func thresholdClicked(_ sender: NSMenuItem) {
        lowThreshold = sender.tag
        notifiedDevices.removeAll()   // re-evaluate with new threshold
        refresh()
    }
}

// ── Custom menu row view ──────────────────────────────────────────────────────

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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
