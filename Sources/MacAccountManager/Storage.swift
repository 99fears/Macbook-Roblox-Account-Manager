import CryptoKit
import Security
import Foundation

/// Saves accounts as AccountData.json — the same file and JSON layout the original Windows
/// Roblox Account Manager uses (its unencrypted "NoEncryption" mode), so files can move
/// between the two. No Keychain is involved.
///
/// Location: ~/Library/Application Support/Roblox Account Manager/
///   AccountData.json         – the accounts (plain JSON, readable only by your Mac user)
///   AccountData.json.backup  – previous version, refreshed at most every 8 hours (like the original)
///
/// Note: plain JSON means the login cookies are readable by anything running as your user,
/// and by anyone who gets a copy of the file.
enum FileStore {
    enum LoadResult { case found([Account]), notFound, failed(String) }

    static let folder = ProcessInfo.processInfo.environment["RAM_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Roblox Account Manager", isDirectory: true)
    static let jsonURL = folder.appendingPathComponent("AccountData.json")
    private static let backupURL = folder.appendingPathComponent("AccountData.json.backup")

    // Older Mac format (encrypted accounts.dat + key), only read once to migrate.
    private static let legacyDataURL = folder.appendingPathComponent("accounts.dat")
    private static let legacyKeyURL = folder.appendingPathComponent("key")

    private static func ensureFolder() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    private static func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: AccountData.json

    static func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: jsonURL.path) else { return .notFound }
        do { return .found(try decode(Data(contentsOf: jsonURL))) }
        catch { return .failed(error.localizedDescription) }
    }

    static func save(_ accounts: [Account]) throws {
        try ensureFolder()
        let fm = FileManager.default
        // Same backup rule as the original: keep the previous file, refreshed at most every 8 hours.
        if fm.fileExists(atPath: jsonURL.path) {
            let backupAge = (try? backupURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                .map { Date().timeIntervalSince($0) } ?? .infinity
            if backupAge > 8 * 3600, let old = try? Data(contentsOf: jsonURL) { try? writePrivate(old, to: backupURL) }
        }
        try writePrivate(encode(accounts), to: jsonURL)
    }

    /// Reads an AccountData.json from the original manager (or this app).
    static func decode(_ data: Data) throws -> [Account] {
        if data.starts(with: Data("Roblox Account Manager created by ic3w0lf22".utf8)) {
            throw RobloxError.message("This AccountData.json is password-protected. In the Windows app, remove the password (Settings → Encryption) and save again, then import it.")
        }
        guard let first = data.first(where: { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF) }),
              first == UInt8(ascii: "[") else {
            throw RobloxError.message("This AccountData.json is encrypted with Windows-only encryption. On Windows, create the file NoEncryption.IUnderstandTheRisks.iautamor next to the app, let it save once, then import it.")
        }
        let records = try JSONDecoder().decode([RAMRecord].self, from: data)
        return records.map(Account.init(record:))
    }

    static func encode(_ accounts: [Account]) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return try enc.encode(accounts.map(\.record))
    }

    // MARK: Migration from the previous Mac format

    /// Accounts saved by the previous version (encrypted accounts.dat), if any.
    static func loadLegacy() -> [Account]? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyDataURL.path),
              let raw = try? Data(contentsOf: legacyKeyURL), raw.count == 32,
              let box = try? AES.GCM.SealedBox(combined: Data(contentsOf: legacyDataURL)),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: raw)) else { return nil }
        return try? JSONDecoder().decode([Account].self, from: plain)
    }

    static func removeLegacy() {
        try? FileManager.default.removeItem(at: legacyDataURL)
        try? FileManager.default.removeItem(at: legacyKeyURL)
    }

    /// Key WebKit uses to protect web-page crypto keys (Roblox's sign-in page creates some).
    /// Supplying it ourselves stops WebKit from storing one in the Keychain, which caused a
    /// password prompt after every app update.
    static func webCryptoKey() -> Data {
        let url = folder.appendingPathComponent("webcrypto.key")
        if let d = try? Data(contentsOf: url), d.count == 16 { return d }
        var bytes = Data(count: 16)
        _ = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        try? ensureFolder()
        try? writePrivate(bytes, to: url)
        return bytes
    }
}

// MARK: - Original AccountData.json layout

/// One account exactly as the original manager writes it (Newtonsoft.Json field names).
struct RAMRecord: Codable {
    var Valid: Bool?
    var SecurityToken: String?
    var Username: String?
    var LastUse: String?
    var Group: String?
    var UserID: Int64?
    var Fields: [String: String?]?   // the original can write null values
    var LastAttemptedRefresh: String?
    var BrowserTrackerID: String?
    var Alias: String?
    var Description: String?
    var Password: String?
}

private enum RAMDates {
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        // Newtonsoft can write 7 fractional digits or no time zone; trim to something ISO8601 accepts.
        let trimmed = s.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: trimmed) ?? f.date(from: trimmed + "Z") { return d }
        f.formatOptions = [.withInternetDateTime]   // whole seconds, no time zone
        return f.date(from: trimmed + "Z")
    }

    static func format(_ d: Date?) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d ?? Date(timeIntervalSince1970: 0))
    }
}

/// Mac-only settings are kept in the original's free-form "Fields" dictionary.
private enum MacField {
    static let displayName = "DisplayName"
    static let savedPlaceId = "SavedPlaceId"
    static let savedJobId = "SavedJobId"
    static let ramLimit = "MacRamLimitMB"
    static let fpsCap = "MacFpsCap"
    static let lowGraphics = "MacLowGraphics"
    static let all: Set<String> = [displayName, savedPlaceId, savedJobId, ramLimit, fpsCap, lowGraphics]
}

extension Account {
    init(record r: RAMRecord) {
        let f = (r.Fields ?? [:]).compactMapValues { $0 }
        let name = r.Username ?? ""
        self.init(id: r.UserID ?? 0, username: name, displayName: f[MacField.displayName] ?? name,
                  cookie: r.SecurityToken ?? "")
        alias = r.Alias ?? ""
        description = r.Description ?? ""
        group = (r.Group == nil || r.Group == "Default") ? "" : r.Group!
        if let t = r.BrowserTrackerID, !t.isEmpty { browserTrackerID = t }
        lastUse = RAMDates.parse(r.LastUse)
        valid = r.Valid ?? true
        savedPlaceId = f[MacField.savedPlaceId].flatMap { $0.isEmpty ? nil : $0 }
        savedJobId = f[MacField.savedJobId].flatMap { $0.isEmpty ? nil : $0 }
        ramLimitMB = f[MacField.ramLimit].flatMap(Int.init)
        fpsCap = f[MacField.fpsCap].flatMap(Int.init)
        lowGraphics = f[MacField.lowGraphics] == "true"
        password = r.Password
        lastAttemptedRefresh = r.LastAttemptedRefresh
        otherFields = f.filter { !MacField.all.contains($0.key) }
    }

    var record: RAMRecord {
        var f = otherFields ?? [:]
        if displayName != username { f[MacField.displayName] = displayName }
        if let v = savedPlaceId { f[MacField.savedPlaceId] = v }
        if let v = savedJobId { f[MacField.savedJobId] = v }
        if let v = ramLimitMB { f[MacField.ramLimit] = String(v) }
        if let v = fpsCap { f[MacField.fpsCap] = String(v) }
        if lowGraphics { f[MacField.lowGraphics] = "true" }
        return RAMRecord(Valid: valid, SecurityToken: cookie, Username: username, LastUse: RAMDates.format(lastUse),
                         Group: group.isEmpty ? "Default" : group, UserID: id, Fields: f,
                         LastAttemptedRefresh: lastAttemptedRefresh ?? RAMDates.format(nil),
                         BrowserTrackerID: browserTrackerID, Alias: alias, Description: description,
                         Password: password ?? "")
    }
}
