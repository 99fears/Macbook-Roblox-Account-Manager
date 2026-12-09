import Foundation

struct Account: Identifiable, Codable, Hashable {
    var id: Int64            // Roblox user ID
    var username: String
    var displayName: String
    var cookie: String       // .ROBLOSECURITY
    var alias: String = ""
    var description: String = ""
    var group: String = ""
    var browserTrackerID: String = Account.makeTrackerID()
    var lastUse: Date?
    var valid: Bool = true
    var savedPlaceId: String?
    var savedJobId: String?
    var ramLimitMB: Int?     // nil = use the default from Settings, 0 = no limit
    var fpsCap: Int?         // nil = Roblox's normal frame-rate setting
    var lowGraphics: Bool = false   // launch at graphics quality 1
    // Kept only so AccountData.json round-trips with the original manager:
    var password: String?
    var lastAttemptedRefresh: String?
    var otherFields: [String: String]?

    /// Alias when set, otherwise the username — used in status messages and window titles.
    var label: String { alias.isEmpty ? username : alias }

    static func makeTrackerID() -> String {
        // Same shape as the Windows version: two random numbers concatenated.
        "\(Int.random(in: 100000..<175000))\(Int.random(in: 100000..<900000))"
    }
}

enum AppSettings {
    static var multiInstance: Bool {
        UserDefaults.standard.object(forKey: "multiInstance") as? Bool ?? true
    }
    /// Start Roblox copies inside the Keychain-blocking sandbox (true) or through macOS's normal
    /// app launcher (false; may show Keychain prompts).
    static var sandboxCopies: Bool {
        UserDefaults.standard.object(forKey: "sandboxCopies") as? Bool ?? true
    }
    static var joinDelay: Double {
        UserDefaults.standard.object(forKey: "joinDelay") as? Double ?? 20
    }
}
