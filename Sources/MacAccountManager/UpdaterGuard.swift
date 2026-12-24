import Foundation

/// Pauses Roblox's auto-updater while this app is open.
///
/// Different accounts can be on different Roblox release channels. When an account on another
/// channel logs in, Roblox reinstalls itself to that version, and the installer closes every
/// running Roblox first, which breaks multi-instance. Hiding the installer (renaming it inside
/// Roblox.app) stops that; it's put back when this app quits, or when the setting is turned off.
enum UpdaterGuard {
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "pauseRobloxUpdater") as? Bool ?? true
    }

    private static var paths: (live: URL, paused: URL)? {
        guard let app = Launcher.robloxApp else { return nil }
        let live = app.appendingPathComponent("Contents/MacOS/RobloxPlayerInstaller.app")
        return (live, live.deletingLastPathComponent().appendingPathComponent("RobloxPlayerInstaller.app.paused"))
    }

    static var isPaused: Bool {
        guard let p = paths else { return false }
        return FileManager.default.fileExists(atPath: p.paused.path) && !FileManager.default.fileExists(atPath: p.live.path)
    }

    /// Applies the current setting. Returns a message for the status line, or nil if nothing to report.
    @discardableResult
    static func sync() -> String? {
        guard ProcessInfo.processInfo.environment["RAM_DEMO"] == nil else { return nil }
        return enabled ? pause() : restore()
    }

    @discardableResult
    static func pause() -> String? {
        guard let p = paths else { return nil }
        let fm = FileManager.default
        guard fm.fileExists(atPath: p.live.path) else { return nil }   // already paused / not present
        do {
            if fm.fileExists(atPath: p.paused.path) { try fm.removeItem(at: p.paused) }   // stale leftover
            try fm.moveItem(at: p.live, to: p.paused)
            return nil   // routine; only problems are worth showing
        } catch {
            return "Couldn't pause Roblox's updater (\(error.localizedDescription)). Turn on Roblox Account Manager in System Settings → Privacy & Security → App Management, then reopen this app."
        }
    }

    // MARK: Half-finished updates

    private static let logDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Roblox")
    private static let installerInfo = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Roblox/RobloxPlayerInstaller/InstallerInfo.log")

    /// True if a Roblox started since `date` quit because it wanted to finish an update
    /// but the installer was paused.
    static func launchHitPendingUpdate(since date: Date) -> Bool {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: logDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return false }
        for f in files where f.lastPathComponent.contains("_Player_") && !f.lastPathComponent.contains("CrashHandler") {
            guard let mod = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  mod >= date.addingTimeInterval(-2),
                  let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            if text.contains("launchFinalizeUpdate: updater not found") { return true }
        }
        return false
    }

    /// Lets Roblox finish a half-done update: puts the installer back, opens Roblox, waits for
    /// the install to finish, then pauses the installer again. Note: finishing an update closes
    /// any Roblox windows that are open.
    static func finishPendingUpdate() async -> Bool {
        guard let p = paths, let app = Launcher.robloxApp else { return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: p.paused.path), !fm.fileExists(atPath: p.live.path) {
            guard (try? fm.moveItem(at: p.paused, to: p.live)) != nil else { return false }
        }
        let before = (try? String(contentsOf: installerInfo, encoding: .utf8)) ?? ""
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", app.path]
        try? open.run()
        open.waitUntilExit()

        // Wait (up to 2 minutes) for a new "SUCCESS" line from Roblox's installer.
        var done = false
        for _ in 0..<120 {
            // (Task.sleep returns at once after a cancel, so without this the loop would end instantly.)
            if Task.isCancelled { break }
            try? await Task.sleep(for: .seconds(1))
            let now = (try? String(contentsOf: installerInfo, encoding: .utf8)) ?? ""
            if now != before, now.split(separator: "\n").last?.contains("SUCCESS") == true { done = true; break }
        }
        try? await Task.sleep(for: .seconds(3))   // let the installer exit before hiding it again
        // Cancelled or slow: hiding the installer mid-install would break the update. Same rule as runInstaller.
        if enabled, !ProcessInfoHelper.isRunning(namePrefix: "RobloxPlayerInst") { pause() }   // else paused on next open
        return done
    }

    // MARK: Updating on request

    /// Version of the installed Roblox, e.g. "0.747.255.7470001".
    static var installedVersion: String? {
        guard let app = Launcher.robloxApp,
              let d = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return d["CFBundleShortVersionString"] as? String
    }

    /// Newest Mac Roblox version from Roblox's own version server (nil if it can't be reached).
    static func latestVersion() async -> String? {
        guard let url = URL(string: "https://clientsettingscdn.roblox.com/v2/client-version/MacPlayer"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["version"] as? String
    }

    /// Runs Roblox's own installer, which downloads and installs the newest Roblox, then pauses
    /// the installer again. Close all Roblox windows first. Returns true once the install is done.
    static func runInstaller(timeout: Double = 300) async -> Bool {
        guard let p = paths else { return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: p.paused.path), !fm.fileExists(atPath: p.live.path) {
            guard (try? fm.moveItem(at: p.paused, to: p.live)) != nil else { return false }
        }
        guard fm.fileExists(atPath: p.live.path) else { return false }
        let startVersion = installedVersion
        let before = (try? String(contentsOf: installerInfo, encoding: .utf8)) ?? ""
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", p.live.path]
        try? open.run()
        open.waitUntilExit()

        var done = false
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            let now = (try? String(contentsOf: installerInfo, encoding: .utf8)) ?? ""
            if now != before, let last = now.split(separator: "\n").last {
                if last.contains("SUCCESS") { done = true; break }
                if last.contains("FAIL") || last.contains("ERROR") { break }
            }
            if installedVersion != startVersion, installedVersion != nil {
                try? await Task.sleep(for: .seconds(10))   // new version is in place; let the installer wrap up
                done = true; break
            }
        }
        try? await Task.sleep(for: .seconds(3))   // let the installer finish before hiding it again
        // On a slow connection it may still be downloading: hiding it now would break the update.
        let extra = Date().addingTimeInterval(600)
        while ProcessInfoHelper.isRunning(namePrefix: "RobloxPlayerInst"), Date() < extra, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
        }
        if installedVersion != startVersion { done = true }
        if enabled, !ProcessInfoHelper.isRunning(namePrefix: "RobloxPlayerInst") { pause() }   // else paused on next open
        return done
    }

    @discardableResult
    static func restore() -> String? {
        guard let p = paths else { return nil }
        let fm = FileManager.default
        guard fm.fileExists(atPath: p.paused.path) else { return nil }
        do {
            if fm.fileExists(atPath: p.live.path) {
                try fm.removeItem(at: p.paused)   // Roblox was reinstalled meanwhile; drop the old copy
            } else {
                try fm.moveItem(at: p.paused, to: p.live)
            }
            return "Roblox updates turned back on."
        } catch {
            return "Couldn't turn Roblox's updater back on (\(error.localizedDescription)). Reinstalling Roblox from roblox.com fixes it."
        }
    }
}
