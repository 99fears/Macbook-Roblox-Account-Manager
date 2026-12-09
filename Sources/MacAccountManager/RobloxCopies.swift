import Darwin
import Foundation

/// Separate copies of Roblox for running several accounts at once.
///
/// Mac Roblox only allows one running copy per app ID: a second launch just brings the first
/// one forward and quits, and a join link sent to a running Roblox makes it close itself.
/// Each copy here is an APFS clone of Roblox.app (almost no extra disk space) with its own
/// app ID, no claim on roblox-player links, and no updater, so copies can't close each other.
/// Copies are rebuilt automatically when Roblox updates.
///
/// Location: ~/Library/Application Support/Roblox Account Manager/Roblox Copies/Roblox N.app
enum RobloxCopies {
    static let folder = FileStore.folder.appendingPathComponent("Roblox Copies", isDirectory: true)
    private static let stampName = "ram-source-version"

    static func copyURL(_ n: Int) -> URL { folder.appendingPathComponent("Roblox \(n).app", isDirectory: true) }

    private static func version(of app: URL) -> String? {
        let info = app.appendingPathComponent("Contents/Info.plist")
        guard let d = NSDictionary(contentsOf: info) else { return nil }
        return (d["CFBundleVersion"] as? String) ?? (d["CFBundleShortVersionString"] as? String)
    }

    /// True if any account's Roblox copy is running.
    static var anyRunning: Bool {
        ProcessInfoHelper.robloxPids().compactMap(ProcessInfoHelper.path).contains { $0.hasPrefix(folder.path + "/") }
    }

    /// Which account each copy is currently logged in as (copy number → Roblox user ID).
    /// Learned from Roblox's own log after a successful join.
    static var owners: [Int: Int64] {
        get {
            let raw = UserDefaults.standard.dictionary(forKey: "robloxCopyOwners") as? [String: NSNumber] ?? [:]
            return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Int(k).map { ($0, v.int64Value) } })
        }
        set {
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: newValue.map { (String($0.key), NSNumber(value: $0.value)) }),
                                      forKey: "robloxCopyOwners")
        }
    }

    /// First run: learn which account each copy is signed in as from Roblox's own logs
    /// (the last successful join seen in each copy).
    static func learnOwnersFromLogsIfNeeded() {
        guard owners.isEmpty else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Roblox")
        let keys: [URLResourceKey] = [.creationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? [])
            .filter { $0.lastPathComponent.contains("_Player_") && !$0.lastPathComponent.contains("CrashHandler") }
            .sorted {
                ((try? $0.resourceValues(forKeys: Set(keys)).creationDate) ?? .distantPast)
                    < ((try? $1.resourceValues(forKeys: Set(keys)).creationDate) ?? .distantPast)
            }
        var learned: [Int: Int64] = [:]
        for f in files {
            guard let text = try? String(contentsOf: f, encoding: .utf8), text.contains("Game join succeeded"),
                  let c = text.range(of: #"Roblox Copies/Roblox (\d+)\.app"#, options: .regularExpression),
                  let n = Int(text[c].filter(\.isNumber)),
                  let u = text.range(of: #"userid:(\d+)"#, options: .regularExpression),
                  let uid = Int64(text[u].dropFirst("userid:".count)) else { continue }
            learned[n] = uid
        }
        if !learned.isEmpty { owners = learned }
    }

    static func isRunning(_ n: Int) -> Bool {
        ProcessInfoHelper.robloxPids().compactMap(ProcessInfoHelper.path).contains { $0.hasPrefix(copyURL(n).path + "/") }
    }

    /// Copy to use for an account: the one already logged in as it (if not in use), otherwise
    /// a free copy that no other account owns, otherwise any free copy.
    static func slot(for accountId: Int64) -> (slot: Int, alreadyLoggedIn: Bool) {
        closeTrayCopies()
        let owners = self.owners
        if let mine = owners.first(where: { $0.value == accountId })?.key, !isRunning(mine),
           FileManager.default.fileExists(atPath: copyURL(mine).path) {
            return (mine, true)
        }
        let running = ProcessInfoHelper.robloxPids().compactMap(ProcessInfoHelper.path)
        let free = (1...99).filter { n in !running.contains { $0.hasPrefix(copyURL(n).path + "/") } }
        let unowned = free.first { owners[$0] == nil } ?? free.first ?? 99
        return (unowned, false)
    }

    /// Lowest-numbered copy that isn't running right now.
    static func freeSlot() -> Int {
        let running = ProcessInfoHelper.robloxPids().compactMap(ProcessInfoHelper.path)
        for n in 1...99 where !running.contains(where: { $0.hasPrefix(copyURL(n).path + "/") }) {
            return n
        }
        return 99
    }

    /// Returns a ready-to-launch copy for slot `n`, creating or refreshing it if needed.
    static func prepare(_ n: Int) throws -> URL {
        guard let source = Launcher.robloxApp else {
            throw RobloxError.message("Roblox is not installed. Install it from roblox.com/download.")
        }
        let fm = FileManager.default
        let dest = copyURL(n)
        let stamp = dest.appendingPathComponent("Contents/\(stampName)")
        let want = version(of: source) ?? "unknown"
        if let have = try? String(contentsOf: stamp, encoding: .utf8), have == want,
           fm.fileExists(atPath: dest.appendingPathComponent("Contents/MacOS/RobloxPlayer").path) {
            return dest
        }

        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: source, to: dest)   // APFS clone: near-instant, no extra space

        let plistURL = dest.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSMutableDictionary(contentsOf: plistURL) else {
            throw RobloxError.message("Couldn't read Roblox's Info.plist while making copy \(n).")
        }
        plist["CFBundleIdentifier"] = "com.roblox.RobloxPlayer.ram\(n)"
        plist.removeObject(forKey: "CFBundleURLTypes")   // don't steal roblox-player links
        try plist.write(to: plistURL)

        // No updater inside copies: they never reinstall Roblox or close other windows.
        for name in ["RobloxPlayerInstaller.app", "RobloxPlayerInstaller.app.paused"] {
            let u = dest.appendingPathComponent("Contents/MacOS/\(name)")
            if fm.fileExists(atPath: u.path) { try fm.removeItem(at: u) }
        }

        // Editing the bundle breaks Roblox's signature; re-sign the copy locally so macOS runs it.
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--deep", "--sign", "-", dest.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        guard sign.terminationStatus == 0 else {
            try? fm.removeItem(at: dest)
            throw RobloxError.message("Couldn't prepare Roblox copy \(n) (signing failed).")
        }
        try want.write(to: stamp, atomically: true, encoding: .utf8)
        return dest
    }

    /// When a Roblox window is closed, Roblox quietly relaunches itself as a menu-bar tray app
    /// ("-launchToTray"). That relaunch goes through macOS, so it escapes the Keychain-blocking
    /// sandbox and pops a Keychain password prompt; it also makes the copy look busy, so the
    /// account would sign in again in a different copy. Close those tray copies straight away.
    static func closeTrayCopies() {
        for pid in ProcessInfoHelper.robloxPids() {
            guard let path = ProcessInfoHelper.path(pid), path.hasPrefix(folder.path + "/"),
                  ProcessInfoHelper.arguments(pid).contains("-launchToTray") else { continue }
            kill(pid, SIGKILL)
        }
    }

    /// Deletes all copies (they're recreated on the next launch).
    static func removeAll() throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        owners = [:]
    }
}

extension ProcessInfoHelper {
    /// Full executable path of a process.
    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// Command-line arguments of a process (empty if they can't be read).
    static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }   // executable path
        while i < size, buf[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}
