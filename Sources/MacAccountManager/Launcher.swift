import AppKit
import Darwin
import Foundation

enum JoinTarget {
    case place(placeId: Int64, jobId: String)
    case follow(userId: Int64)
}

@_silgen_name("responsibility_spawnattrs_setdisclaim")
private func responsibility_spawnattrs_setdisclaim(_ attrs: UnsafeMutablePointer<posix_spawnattr_t?>, _ disclaim: Int32) -> Int32

enum Launcher {
    static var robloxApp: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.roblox.RobloxPlayer")
            ?? [URL(fileURLWithPath: "/Applications/Roblox.app"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Roblox.app")]
                .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Pulls a place ID out of a bare number, a roblox.com/games/<id>/... URL, or a
    /// games/start?placeId=<id> link (what Copy Join Link makes).
    static func parsePlaceId(_ s: String) -> Int64? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = Int64(t) ?? (firstMatch(#"/games/(\d+)"#, in: t) ?? firstMatch(#"[?&]placeId=(\d+)"#, in: t)).flatMap { Int64($0) }
        return id.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The server's Job ID in a games/start link, if it has one.
    static func parseJobId(_ s: String) -> String? { firstMatch(#"[?&]gameInstanceId=([0-9a-fA-F-]+)"#, in: s) }

    static func firstMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    /// How a launch logs the account in.
    enum LoginMode {
        /// Send a one-time login ticket (Roblox "redeems" it with its login server).
        case ticket
        /// The copy is already logged in as this account: same link but with no ticket.
        /// Avoids Roblox's login server entirely (where the 429 "too many requests" happens).
        case alreadyLoggedIn
    }

    /// Launches `account` into `target`. In multi-instance mode it runs in Roblox copy `slot`.
    /// Returns the roblox:// game link to send to an already-signed-in copy (see sendGameLink).
    @discardableResult
    static func launch(_ account: Account, target: JoinTarget, slot: Int?, mode: LoginMode) async throws -> String {
        guard let app = robloxApp else {
            throw RobloxError.message("Roblox is not installed. Install it from roblox.com/download.")
        }

        let cookie = account.cookie
        let tracker = account.browserTrackerID
        let placeLauncher: String
        var gameLink: String   // roblox:// link for a copy that's already open and signed in
        // Same launcher link and join-attempt fields the Roblox website uses today.
        let base = "https://www.roblox.com/Game/PlaceLauncher.ashx"
        let attemptId = UUID().uuidString.lowercased()
        let attempt = "joinAttemptId=\(attemptId)&joinAttemptOrigin=PlayButton"

        switch target {
        case .follow(let userId):
            placeLauncher = "\(base)?request=RequestFollowUser&browserTrackerId=\(tracker)&userId=\(userId)&\(attempt)"
            gameLink = "roblox://experiences/start?userId=\(userId)"

        case .place(var placeId, let rawJob):
            let job = rawJob.trimmingCharacters(in: .whitespacesAndNewlines)
            var linkCode = firstMatch(#"privateServerLinkCode=([^&\s]+)"#, in: job)

            if linkCode == nil, job.contains("share"), let shareCode = firstMatch(#"[?&]code=([^&\s]+)"#, in: job) {
                let resolved = try await RobloxAPI.resolveShareLink(code: shareCode, cookie: cookie)
                placeId = resolved.placeId
                linkCode = resolved.linkCode
            }

            if let linkCode {
                if let p = parsePlaceId(job) { placeId = p }
                let access = try await RobloxAPI.accessCode(placeId: placeId, linkCode: linkCode, cookie: cookie)
                placeLauncher = "\(base)?request=RequestPrivateGame&browserTrackerId=\(tracker)&placeId=\(placeId)&accessCode=\(access)&linkCode=\(linkCode)&\(attempt)"
                gameLink = "roblox://experiences/start?placeId=\(placeId)&accessCode=\(access)&linkCode=\(linkCode)"
            } else if job.isEmpty {
                placeLauncher = "\(base)?request=RequestGame&browserTrackerId=\(tracker)&placeId=\(placeId)&isPlayTogetherGame=false&\(attempt)"
                gameLink = "roblox://experiences/start?placeId=\(placeId)"
            } else {
                guard job.range(of: #"^[0-9a-fA-F-]{8,64}$"#, options: .regularExpression) != nil else {
                    throw RobloxError.message("The Job ID doesn't look right. Paste a server's Job ID, or a private server link.")
                }
                placeLauncher = "\(base)?request=RequestGameJob&browserTrackerId=\(tracker)&placeId=\(placeId)&gameId=\(job)&isPlayTogetherGame=false&\(attempt)"
                gameLink = "roblox://experiences/start?placeId=\(placeId)&gameInstanceId=\(job)"
            }
        }

        gameLink += "&joinAttemptId=\(attemptId)&joinAttemptOrigin=PlayButton"
        let alreadyIn = AppSettings.multiInstance && mode == .alreadyLoggedIn
        // Already signed in: open the copy with no link at all; the game link is sent to it once
        // it's ready (see sendGameLink). Otherwise: the usual roblox-player link with a sign-in ticket.
        var uri = ""
        if !alreadyIn {
            let ticket = try await RobloxAPI.authTicket(cookie: cookie)
            let launchTime = Int64(Date().timeIntervalSince1970 * 1000)
            uri = "roblox-player:1+launchmode:play+gameinfo:\(ticket)+launchtime:\(launchTime)+placelauncherurl:\(encode(placeLauncher))+browsertrackerid:\(tracker)+robloxLocale:en_us+gameLocale:en_us+channel:+LaunchExp:InApp"
        }
        let linkArgs = alreadyIn ? [] : ["-protocolString", uri]

        if AppSettings.multiInstance {
            // Each account gets its own Roblox copy (see RobloxCopies). The join link goes in as a
            // command-line argument so it only reaches the new copy; sending it as a normal link
            // makes an already-running Roblox close itself to hand off.
            let copy = try RobloxCopies.prepare(slot ?? RobloxCopies.freeSlot())
            // Preparing can take a few seconds after a Roblox update; if Cancel was pressed
            // meanwhile, don't start a window nothing will track.
            try Task.checkCancellation()
            // Started inside a sandbox that only blocks the Keychain: Roblox otherwise saves the
            // logged-in account's cookie there for Roblox Studio, which causes Keychain password
            // prompts (copies are signed differently from real Roblox) and would hand an alt's
            // login to Studio. Roblox just logs the failure and carries on.
            if AppSettings.sandboxCopies {
                try spawnDisclaimed(["/usr/bin/sandbox-exec", "-p", noKeychainProfile,
                                     copy.appendingPathComponent("Contents/MacOS/RobloxPlayer").path] + linkArgs)
            } else {
                // Through macOS's normal launcher, like opening it from the Dock.
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = ["-n", "-a", copy.path] + (linkArgs.isEmpty ? [] : ["--args"] + linkArgs)
                try p.run()
                p.waitUntilExit()
                if p.terminationStatus != 0 { throw RobloxError.message("Failed to launch Roblox (open exited \(p.terminationStatus)).") }
            }
        } else {
            guard let url = URL(string: uri) else { throw RobloxError.message("Bad launch URL") }
            let config = NSWorkspace.OpenConfiguration()
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        }
        return gameLink
    }

    /// Sends a roblox:// game link to an already-running Roblox copy, the same way macOS delivers
    /// a clicked link (a "get URL" Apple Event). Roblox then joins with the login that copy already
    /// has — no sign-in ticket. The first time, macOS asks to let this app control that copy.
    static func sendGameLink(_ link: String, to pid: pid_t) async throws {
        try await Task.detached {
            let gurl = AEEventClass(0x4755_524C)   // 'GURL'
            let event = NSAppleEventDescriptor(eventClass: gurl, eventID: AEEventID(gurl),
                                               targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                               returnID: AEReturnID(-1), transactionID: AETransactionID(0))
            event.setParam(NSAppleEventDescriptor(string: link), forKeyword: AEKeyword(0x2D2D_2D2D))   // '----'
            // Long timeout: the first send may wait for you to answer macOS's permission prompt.
            _ = try event.sendEvent(options: [.noReply], timeout: 60)
        }.value
    }

    /// Starts a process that macOS treats as responsible for itself (like apps opened from the
    /// Dock). Without this, macOS holds this app responsible for Roblox's microphone/camera use
    /// and kills Roblox, because this app's Info.plist doesn't describe microphone use.
    private static func spawnDisclaimed(_ args: [String]) throws {
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        _ = responsibility_spawnattrs_setdisclaim(&attr, 1)

        // Don't pass this app's stdin/stdout/stderr on.
        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in 0...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }

        var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, args[0], &actions, &attr, &cargs, environ)
        guard rc == 0 else { throw RobloxError.message("Failed to start Roblox (error \(rc)).") }
        // Reap it when it exits so it doesn't linger as a zombie process.
        DispatchQueue.global(qos: .utility).async { var status: Int32 = 0; waitpid(pid, &status, 0) }
    }

    private static let noKeychainProfile = """
        (version 1)
        (allow default)
        (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd")
                          (global-name "com.apple.securityd.xpc") (global-name "com.apple.secd"))
        """

    /// Closes only the Roblox windows this app opened (its copies), leaving a Roblox you opened
    /// yourself, e.g. from the website, running.
    /// Returns how many windows were closed.
    @discardableResult
    static func closeManagedRoblox() -> Int {
        if !AppSettings.multiInstance {
            let n = ProcessInfoHelper.robloxPids().count
            killAllRoblox()
            return n
        }
        var closed = 0
        for pid in ProcessInfoHelper.robloxPids() {
            if let path = ProcessInfoHelper.path(pid), path.hasPrefix(RobloxCopies.folder.path + "/") { kill(pid, SIGTERM); closed += 1 }
        }
        return closed
    }

    static func killAllRoblox() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-x", "RobloxPlayer"]
        try? p.run()
        p.waitUntilExit()
    }
}
