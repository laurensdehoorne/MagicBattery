import Cocoa
import ServiceManagement

// ── Launch at login ───────────────────────────────────────────────────────────
//
// macOS 13+: SMAppService, so the app shows up under System Settings → General
// → Login Items with its name and icon. macOS 12: a LaunchAgent plist.
// Installs before 2.2 always used the LaunchAgent; on macOS 13+ it is migrated
// to SMAppService so the app never starts twice.

@MainActor
enum LoginItem {

    static let label = "com.laurens.batterymonitor"

    static var agentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var agentExists: Bool { FileManager.default.fileExists(atPath: agentURL.path) }

    static var isEnabled: Bool {
        if #available(macOS 13, *) {
            switch SMAppService.mainApp.status {
            case .enabled, .requiresApproval: return true
            default: return agentExists
            }
        }
        return agentExists
    }

    /// The user switched the login item off in System Settings, so macOS
    /// won't launch it until they approve it there again.
    static var needsApproval: Bool {
        if #available(macOS 13, *) { return SMAppService.mainApp.status == .requiresApproval }
        return false
    }

    static func set(_ on: Bool) throws {
        if #available(macOS 13, *) {
            removeAgent()
            let service = SMAppService.mainApp
            if on {
                if service.status != .enabled { try service.register() }
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else if service.status != .notRegistered && service.status != .notFound {
                try service.unregister()
            }
        } else {
            if on { try writeAgent() } else { removeAgent() }
        }
    }

    /// Run on every launch: migrates an old LaunchAgent, and turns launch at
    /// login on the first time the app runs from /Applications.
    static func setUpAtLaunch() {
        guard Bundle.main.bundleIdentifier != nil else { return }

        if agentExists {
            if #available(macOS 13, *) {
                try? set(true)
            } else {
                try? writeAgent()   // rewrite older plists (KeepAlive broke Quit)
            }
        }

        let key = "launchAtLoginConfigured"
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundleURL.path.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: key)
        if !isEnabled {
            do { try set(true) }
            catch { NSLog("BatteryMonitor: enabling launch at login failed: \(error.localizedDescription)") }
        }
    }

    // ── LaunchAgent (macOS 12) ───────────────────────────────────────────────

    private static func writeAgent() throws {
        guard let executable = Bundle.main.executablePath else { return }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            // Restart after a crash or an auto-update (which exits non-zero),
            // but not after Quit, which exits cleanly.
            "KeepAlive": ["SuccessfulExit": false],
        ]
        try FileManager.default.createDirectory(at: agentURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL, options: .atomic)
    }

    private static func removeAgent() {
        // Deleting the file is enough: a job that is running now keeps going
        // until it exits, and launchd won't load it at the next login.
        try? FileManager.default.removeItem(at: agentURL)
    }
}
