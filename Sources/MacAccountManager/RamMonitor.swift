import AppKit
import Darwin
import Foundation

/// Low-level helpers for finding Roblox processes and reading their memory use.
///
/// macOS has no supported way to hard-cap another app's memory without root, so the
/// limit is enforced by watching each instance and warning or closing it when over.
enum ProcessInfoHelper {
    static func robloxPids() -> Set<pid_t> {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var result = Set<pid_t>()
        var name = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(max(n, 0))) where pid > 0 {
            if proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == "RobloxPlayer" {
                result.insert(pid)
            }
        }
        return result
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// When a process started.
    static func startTime(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    /// True if a process whose name starts with `prefix` is running.
    static func isRunning(namePrefix prefix: String) -> Bool {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var name = [CChar](repeating: 0, count: 256)
        return pids.prefix(Int(max(n, 0))).contains { pid in
            pid > 0 && proc_name(pid, &name, UInt32(name.count)) > 0 && String(cString: name).hasPrefix(prefix)
        }
    }

    /// Memory as Activity Monitor's "Memory" column reports it (physical footprint), in bytes.
    static func footprint(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? info.ri_phys_footprint : nil
    }

    static func close(_ pid: pid_t) {
        if let app = NSRunningApplication(processIdentifier: pid) { app.terminate() } else { kill(pid, SIGTERM) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if isAlive(pid) { kill(pid, SIGKILL) }
        }
    }
}

enum RamLimitAction: String, CaseIterable, Identifiable {
    case warn, close
    var id: String { rawValue }
    var label: String { self == .warn ? "Warn me" : "Close that Roblox instance" }
}

extension AppSettings {
    /// Default per-account limit in MB (0 = no limit).
    static var defaultRamLimitMB: Int { UserDefaults.standard.integer(forKey: "defaultRamLimitMB") }
    static var ramLimitAction: RamLimitAction {
        RamLimitAction(rawValue: UserDefaults.standard.string(forKey: "ramLimitAction") ?? "") ?? .warn
    }
}

extension Account {
    /// Effective limit in MB, or nil when unlimited.
    var effectiveRamLimitMB: Int? {
        let mb = ramLimitMB ?? AppSettings.defaultRamLimitMB
        return mb > 0 ? mb : nil
    }
}

extension AccountStore {
    func startRamMonitor() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollRam() }
        }
        // .common keeps it running while a menu is open or the window is being resized.
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Waits for a Roblox process that wasn't running before the launch and links it to the account.
    /// Returns how many seconds it waited.
    /// `copy`: only a process started from this Roblox copy counts, so a Roblox you open yourself
    /// (e.g. from the website) at the same moment is never mistaken for this account's window.
    func attachNewProcess(to id: Account.ID, excluding before: Set<pid_t>, copy: URL? = nil, timeout: Double = 15) async -> Double {
        // Single-instance mode: Roblox reuses the running window, so link that one.
        if !AppSettings.multiInstance, let existing = before.min() {
            robloxPids = robloxPids.filter { $0.value != existing }
            robloxPids[id] = existing
            overLimit.remove(id)
            return 0
        }
        let start = Date()
        // (Task.sleep returns at once after a cancel, so check it or this would spin and freeze the UI.)
        while Date().timeIntervalSince(start) < timeout, !Task.isCancelled {
            let known = Set(robloxPids.values)
            let fresh = ProcessInfoHelper.robloxPids().subtracting(before).subtracting(known)
                .filter { pid in copy.map { ProcessInfoHelper.path(pid)?.hasPrefix($0.path + "/") == true } ?? true }
            if let pid = fresh.min() {
                robloxPids[id] = pid
                launchedAt[id] = start
                disconnectReported.remove(id)
                overLimit.remove(id)
                pollRam()
                break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return Date().timeIntervalSince(start)
    }

    /// Beeps and shows why accounts' games ended, if Roblox logged a disconnect reason.
    /// `open`: these games' windows are still open, so remember that they were reported.
    /// The logs are read in the background; they can be large and there's one per window.
    private func reportDisconnects(_ games: [Account.ID: Date], open: Bool) {
        guard !games.isEmpty else { return }
        Task {
            let since = games.mapValues { $0.addingTimeInterval(-2) }
            let reasons = await Task.detached(priority: .utility) { RobloxLog.disconnectReasons(since: since) }.value
            for (id, code) in reasons {
                guard let acct = accounts.first(where: { $0.id == id }) else { continue }
                if open {
                    // Skip it if that window closed (reported separately) or was relaunched meanwhile.
                    guard launchedAt[id] == games[id], disconnectReported.insert(id).inserted else { continue }
                }
                NSSound.beep()
                status = "\(acct.label) was disconnected: \(RobloxLog.describe(code))"
            }
        }
    }

    /// (Any change to a @Published set redraws the window, even removing something that isn't in it.)
    private func clearOverLimit(_ id: Account.ID) {
        if overLimit.contains(id) { overLimit.remove(id) }
    }

    func pollRam() {
        pollCount &+= 1
        RobloxCopies.closeTrayCopies()
        var usage: [Account.ID: UInt64] = [:]
        var closedGames: [Account.ID: Date] = [:], openGames: [Account.ID: Date] = [:]
        for (id, pid) in robloxPids {
            guard ProcessInfoHelper.isAlive(pid), let bytes = ProcessInfoHelper.footprint(pid) else {
                robloxPids[id] = nil
                clearOverLimit(id)
                // Closing the window yourself logs no reason, so nothing is shown; a kick or
                // lost connection logs one. (Skipped if it was already reported while open.)
                if let since = launchedAt.removeValue(forKey: id), !disconnectReported.contains(id) {
                    closedGames[id] = since
                }
                disconnectReported.remove(id)
                // A closing Roblox saves its settings, which can write a capped frame rate back.
                // (Not mid-launch: the next account's values may be waiting in the file.)
                let capped = accounts.first(where: { $0.id == id }).map { $0.fpsCap != nil || $0.lowGraphics } ?? false
                if !isLaunching, capped || !RobloxCopies.anyRunning { LaunchSettings.restoreBase() }
                continue
            }
            usage[id] = bytes
            // Roblox keeps running after a kick (it shows its own dialog), so check the live
            // copy's log every ~10s rather than only when it closes.
            if pollCount % 5 == 0, !disconnectReported.contains(id), let since = launchedAt[id] {
                openGames[id] = since
            }
            guard let acct = accounts.first(where: { $0.id == id }), let limit = acct.effectiveRamLimitMB else {
                clearOverLimit(id)
                continue
            }
            let name = acct.alias.isEmpty ? acct.username : acct.alias
            let mb = Int(bytes / 1_048_576)
            if mb > limit {
                if !overLimit.contains(id) {
                    overLimit.insert(id)
                    switch AppSettings.ramLimitAction {
                    case .warn:
                        NSSound.beep()
                        status = "\(name) is using \(mb) MB (limit \(limit) MB)."
                    case .close:
                        ProcessInfoHelper.close(pid)
                        status = "Closed \(name)'s Roblox: \(mb) MB was over its \(limit) MB limit."
                    }
                }
            } else if mb < limit * 95 / 100 {
                clearOverLimit(id)   // re-arm the warning once it drops back down
            }
        }
        if usage != ramUsage { ramUsage = usage }
        reportDisconnects(closedGames, open: false)
        reportDisconnects(openGames, open: true)

        // Your own graphics/FPS settings: once every account's Roblox is gone, put yours back
        // (a closing copy saves its own values into the shared file). While none are running,
        // changes in the file are yours (made in your own Roblox), so remember them.
        if demo { return }   // preview mode never touches Roblox's files
        if isLaunching || RobloxCopies.anyRunning { copiesRan = true }
        else if copiesRan { LaunchSettings.restoreBase(); copiesRan = false }
        else { LaunchSettings.rememberCurrentAsBase() }
    }
}
