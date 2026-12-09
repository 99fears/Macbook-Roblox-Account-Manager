import Foundation

/// Reads Roblox's own log of a launch to find out whether it actually got into the game.
enum RobloxLog {
    enum Outcome: Equatable {
        case joined(Int64?)        // Roblox user ID that joined, if the log shows it
        case loginFailed(Int)      // HTTP status Roblox got when logging in with the ticket (429 = rate limited)
        case pendingUpdate         // quit because an update is half-finished and the updater is paused
        case unknown               // nothing conclusive yet
    }

    private static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Roblox")

    /// Only logs that mention this text (e.g. a copy's folder name) count; nil = all.
    static func logs(since date: Date, mentioning marker: String?) -> [URL] {
        guard let marker else { return logs(since: date) }
        return logs(since: date).filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains(marker) == true }
    }

    /// Player logs created since `date`.
    private static func logs(since date: Date) -> [URL] {
        let keys: [URLResourceKey] = [.creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return [] }
        return files.filter { f in
            let n = f.lastPathComponent
            guard n.contains("_Player_"), !n.contains("CrashHandler"),
                  let created = try? f.resourceValues(forKeys: Set(keys)).creationDate else { return false }
            return created >= date.addingTimeInterval(-1)
        }
    }

    /// Why this account's last game since `date` ended, if the server or network ended it.
    /// Returns nil when you left or closed the window yourself (Roblox logs reason 285 for that,
    /// and for teleports between places, or no reason at all).
    static func disconnectReason(userId: Int64, since date: Date) -> Int? {
        // Only the accounts' own Roblox copies (never your own Roblox), and the exact user ID.
        let texts = logs(since: date, mentioning: "Roblox Copies/Roblox ")
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        let idPattern = "userid:\(userId)(?![0-9])"
        guard let text = texts.last(where: { $0.range(of: idPattern, options: .regularExpression) != nil }) else { return nil }
        // Only what happened in the last server joined (teleports join again).
        let tail = text.range(of: "Game join succeeded", options: .backwards).map { String(text[$0.upperBound...]) } ?? text
        var reason: Int?
        var rest = tail[...]
        while let r = rest.range(of: #"(Disconnection Notification\. Reason|Sending disconnect with reason): \d+"#, options: .regularExpression) {
            if let code = Int(rest[r].split(separator: " ").last ?? ""), code != 285 { reason = code }
            rest = rest[r.upperBound...]
        }
        return reason
    }

    /// Plain-English meaning of Roblox's common disconnect codes.
    static func describe(_ code: Int) -> String {
        let text: String
        switch code {
        case 267: text = "kicked by the game"
        case 268: text = "kicked for unexpected client behavior"
        case 264, 273: text = "the same account joined from somewhere else"
        case 266: text = "the server stopped responding"
        case 277: text = "lost connection to the server"
        case 278: text = "kicked for being idle for 20 minutes"
        case 279: text = "couldn't connect to the server"
        case 288: text = "the server shut down or restarted"
        default: text = "Roblox gave a disconnect code"
        }
        return "\(text) (error \(code))."
    }

    /// Waits until a Roblox log created since `date` contains `text`.
    static func waitForText(_ text: String, since date: Date, timeout: Double, mentioning marker: String? = nil) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !Task.isCancelled {
            if logs(since: date, mentioning: marker).contains(where: { (try? String(contentsOf: $0, encoding: .utf8))?.contains(text) == true }) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    static func check(since date: Date, mentioning marker: String? = nil) -> Outcome {
        var result = Outcome.unknown
        for f in logs(since: date, mentioning: marker) {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            if text.contains("Game join succeeded") {
                let uid = text.range(of: #"userid:(\d+)"#, options: .regularExpression)
                    .flatMap { Int64(text[$0].dropFirst("userid:".count)) }
                return .joined(uid)
            }
            if text.contains("launchFinalizeUpdate: updater not found") { result = .pendingUpdate }
            if let r = text.range(of: #"WebLogin HTTP error, statusCode: (\d+)"#, options: .regularExpression),
               let code = Int(text[r].split(separator: " ").last ?? "") {
                result = .loginFailed(code)
            }
        }
        return result
    }

    /// Polls until the launch joins, fails, or `timeout` passes.
    static func waitForOutcome(since date: Date, timeout: Double, mentioning marker: String? = nil) async -> Outcome {
        let end = Date().addingTimeInterval(timeout)
        var last = Outcome.unknown
        var joinedAt: Date?
        while Date() < end, !Task.isCancelled {
            last = check(since: date, mentioning: marker)
            if case .joined(let uid) = last {
                // The line with the user ID comes right after; give it a few seconds.
                if uid != nil { return last }
                joinedAt = joinedAt ?? Date()
                if Date().timeIntervalSince(joinedAt!) > 4 { return last }
            } else if last != .unknown {
                return last
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return last
    }
}
