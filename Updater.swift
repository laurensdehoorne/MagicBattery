import Cocoa
import CryptoKit

// ── Auto-update via GitHub Releases ───────────────────────────────────────────
//
// Checks the repository's latest release, and when its tag (e.g. "v2.3") is
// newer than CFBundleShortVersionString it downloads BatteryMonitor.app.zip
// and its Ed25519 signature (BatteryMonitor.app.zip.sig), checks the signature
// against the public key below before unpacking anything, verifies the bundle
// inside, swaps it in place of the running app and restarts.
// /releases/latest already skips drafts and pre-releases.

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class Updater {

    static let repo = "laurensdehoorne/MagicBattery"
    static let assetName = "BatteryMonitor.app.zip"
    static let signatureAssetName = "BatteryMonitor.app.zip.sig"

    /// Ed25519 public key of the release signing key (private half lives in the
    /// maintainer's Keychain, see Tools/update_signing.swift). An update is only
    /// installed when its archive carries a valid signature from this key, so a
    /// compromised GitHub account alone can't push code to installed copies.
    nonisolated static let signingPublicKey = "W+j/+jCCeRyH8Uri+g8c6imeSnlDMozE5UEC4nhRBRQ="
    static let appName = "BatteryMonitor.app"
    static let checkInterval: TimeInterval = 6 * 3600

    struct Release {
        let version: String
        let zipURL: URL
        let signatureURL: URL?
        let pageURL: URL
    }

    enum State { case idle, checking, installing(String) }

    var state: State = .idle { didSet { onStateChange?() } }
    var available: Release? { didSet { onStateChange?() } }
    var onStateChange: (() -> Void)?
    private var timer: Timer?

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    var autoInstall: Bool {
        get { UserDefaults.standard.object(forKey: "autoInstallUpdates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoInstallUpdates") }
    }

    /// Only a real bundle in a folder we can write to can replace itself.
    var canInstall: Bool {
        Bundle.main.bundleIdentifier != nil &&
        FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path)
    }

    func start() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        // First check a little after launch so it doesn't compete with login.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
            self?.check(userInitiated: false)
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(userInitiated: false) }
        }
    }

    // ── Menu ─────────────────────────────────────────────────────────────────

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        switch state {
        case .installing(let v):
            let item = NSMenuItem(title: "Installing update \(v)…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            items.append(item)
        case .checking:
            let item = NSMenuItem(title: "Checking for updates…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            items.append(item)
        case .idle:
            if let release = available {
                let item = NSMenuItem(title: "Install Update \(release.version)…", action: #selector(installClicked), keyEquivalent: "")
                item.target = self
                items.append(item)
            }
            let check = NSMenuItem(title: "Check for Updates…", action: #selector(checkClicked), keyEquivalent: "")
            check.target = self
            items.append(check)
        }

        let auto = NSMenuItem(title: "Install Updates Automatically", action: #selector(autoClicked), keyEquivalent: "")
        auto.target = self
        auto.state = autoInstall ? .on : .off
        items.append(auto)

        let version = NSMenuItem(title: "Version \(currentVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        items.append(version)

        return items
    }

    @objc func checkClicked() { check(userInitiated: true) }

    @objc func installClicked() {
        guard let release = available else { return }
        if canInstall {
            Task { await install(release, userInitiated: true) }
        } else {
            NSWorkspace.shared.open(release.pageURL)
        }
    }

    @objc func autoClicked() {
        autoInstall.toggle()
        onStateChange?()
        if autoInstall { check(userInitiated: false) }
    }

    // ── Check ────────────────────────────────────────────────────────────────

    func check(userInitiated: Bool) {
        guard case .idle = state else { return }
        state = .checking
        Task {
            do {
                let release = try await fetchLatest()
                state = .idle
                guard let release, Self.isNewer(release.version, than: currentVersion) else {
                    available = nil
                    if userInitiated {
                        alert("You're up to date", "Battery Monitor \(currentVersion) is the latest version.")
                    }
                    return
                }
                available = release
                if userInitiated {
                    promptInstall(release)
                } else if autoInstall && canInstall {
                    await install(release, userInitiated: false)
                }
            } catch {
                state = .idle
                NSLog("BatteryMonitor: update check failed: \(error.localizedDescription)")
                if userInitiated { alert("Couldn't check for updates", error.localizedDescription) }
            }
        }
    }

    private func fetchLatest() async throws -> Release? {
        // BATTERYMONITOR_RELEASES_URL points the check at a test server.
        let endpoint = ProcessInfo.processInfo.environment["BATTERYMONITOR_RELEASES_URL"]
            ?? "https://api.github.com/repos/\(Self.repo)/releases/latest"
        guard let url = URL(string: endpoint) else { throw UpdateError("Invalid releases URL.") }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BatteryMonitor/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }   // no published release yet
        guard status == 200 else { throw UpdateError("GitHub answered HTTP \(status).") }

        struct GitHubRelease: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String
            let html_url: URL
            let assets: [Asset]
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard let asset = release.assets.first(where: { $0.name == Self.assetName }) else { return nil }
        let signature = release.assets.first(where: { $0.name == Self.signatureAssetName })

        var version = release.tag_name
        if version.hasPrefix("v") || version.hasPrefix("V") { version.removeFirst() }
        return Release(version: version, zipURL: asset.browser_download_url,
                       signatureURL: signature?.browser_download_url, pageURL: release.html_url)
    }

    /// Numeric, component-wise comparison: "2.10" > "2.9", "2.1" == "2.1.0".
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // ── Install ──────────────────────────────────────────────────────────────

    private func promptInstall(_ release: Release) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Battery Monitor \(release.version) is available"
        a.informativeText = "You have version \(currentVersion). The app will restart after installing."
        a.addButton(withTitle: canInstall ? "Install and Restart" : "Open Download Page")
        a.addButton(withTitle: "Later")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        installClicked()
    }

    func install(_ release: Release, userInitiated: Bool) async {
        guard case .idle = state else { return }
        state = .installing(release.version)

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("BatteryMonitorUpdate-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }

        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)

            let (downloaded, response) = try await URLSession.shared.download(from: release.zipURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                try? fm.removeItem(at: downloaded)
                throw UpdateError("Download failed with HTTP \(status).")
            }
            let zip = work.appendingPathComponent("update.zip")
            try fm.moveItem(at: downloaded, to: zip)

            // Check the signature before anything in the archive is touched.
            guard let signatureURL = release.signatureURL else {
                throw UpdateError("Version \(release.version) isn't signed, so it wasn't installed.")
            }
            let (signatureText, sigResponse) = try await URLSession.shared.data(from: signatureURL)
            let sigStatus = (sigResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard sigStatus == 200 else { throw UpdateError("Signature download failed with HTTP \(sigStatus).") }
            try Self.verifySignature(of: try Data(contentsOf: zip), signatureText: signatureText)

            let unzipped = work.appendingPathComponent("unzipped")
            _ = try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unzipped.path])

            let newApp = unzipped.appendingPathComponent(Self.appName)
            try await verify(newApp, expectedVersion: release.version)

            // Swap the bundle. The running process keeps its already-open
            // executable, so replacing it underneath is safe.
            let target = Bundle.main.bundleURL
            _ = try fm.replaceItemAt(target, withItemAt: newApp)
            _ = try? await Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])

            NSLog("BatteryMonitor: updated \(currentVersion) → \(release.version), restarting")
            relaunch(target)
        } catch {
            state = .idle
            NSLog("BatteryMonitor: update to \(release.version) failed: \(error.localizedDescription)")
            if userInitiated { alert("Update failed", error.localizedDescription) }
        }
    }

    nonisolated static func verifySignature(of archive: Data, signatureText: Data,
                                            publicKey: String = signingPublicKey) throws {
        guard let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else { throw UpdateError("The built-in update key is invalid.") }

        let text = String(decoding: signatureText, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = Data(base64Encoded: text), signature.count == 64 else {
            throw UpdateError("The update's signature is malformed.")
        }
        guard key.isValidSignature(signature, for: archive) else {
            throw UpdateError("The update's signature doesn't match. It was not installed.")
        }
    }

    /// Refuse anything that isn't this app, at the advertised version, with an
    /// intact code signature whose identifier matches the bundle identifier
    /// (a mismatch would break notifications, see README).
    private func verify(_ app: URL, expectedVersion: String) async throws {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let bundleID = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String
        else { throw UpdateError("The downloaded archive doesn't contain \(Self.appName).") }

        guard bundleID == Bundle.main.bundleIdentifier else {
            throw UpdateError("The downloaded app has an unexpected identifier (\(bundleID)).")
        }
        guard version == expectedVersion else {
            throw UpdateError("The downloaded app is version \(version), expected \(expectedVersion).")
        }

        _ = try await Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        let details = try await Self.run("/usr/bin/codesign", ["-d", "-v", app.path])
        guard details.contains("Identifier=\(bundleID)\n") else {
            throw UpdateError("The downloaded app's signature identifier doesn't match \(bundleID).")
        }
    }

    private func relaunch(_ app: URL) {
        // Started by the LaunchAgent: exit non-zero so launchd's KeepAlive
        // starts the new binary (launchd would also kill any helper we spawn).
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == Bundle.main.bundleIdentifier {
            exit(EXIT_FAILURE)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, error in
            if let error { NSLog("BatteryMonitor: relaunch failed: \(error.localizedDescription)") }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// Runs a tool off the main thread; returns stdout+stderr, throws on non-zero exit.
    nonisolated static func run(_ path: String, _ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { p in
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if p.terminationStatus == 0 {
                    cont.resume(returning: output)
                } else {
                    let tool = (path as NSString).lastPathComponent
                    cont.resume(throwing: UpdateError("\(tool) failed: \(output.trimmingCharacters(in: .whitespacesAndNewlines))"))
                }
            }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
    }
}
