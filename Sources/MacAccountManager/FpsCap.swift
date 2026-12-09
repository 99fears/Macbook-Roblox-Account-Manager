import Foundation

/// Per-account launch settings: frame-rate cap ("FPS unlocker" for higher values) and low graphics.
///
/// Roblox keeps these in ~/Library/Roblox/GlobalBasicSettings_*.xml, which every Roblox window
/// (including your own) reads when it starts. So right before launching an account, its values
/// are written there; afterwards the file is set back to your normal values so your own Roblox
/// isn't affected.
enum LaunchSettings {
    private static let robloxDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Roblox")

    private struct Key {
        let name: String, tag: String, baseKey: String
        var pattern: String { #"<\#(tag) name="\#(name)">(-?\d+)</\#(tag)>"# }
    }
    private static let fps = Key(name: "FramerateCap", tag: "int", baseKey: "baseFramerateCap")
    private static let quality = Key(name: "GraphicsQualityLevel", tag: "int", baseKey: "baseGraphicsQualityLevel")
    private static let savedQuality = Key(name: "SavedQualityLevel", tag: "token", baseKey: "baseSavedQualityLevel")
    private static let all = [fps, quality, savedQuality]

    private static var file: URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: robloxDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("GlobalBasicSettings_") && $0.pathExtension == "xml" }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }

    private static func value(_ k: Key, in text: String) -> Int? {
        guard let r = text.range(of: k.pattern, options: .regularExpression) else { return nil }
        return Int(text[r].split(separator: ">")[1].prefix { $0 == "-" || $0.isNumber })
    }

    private static func setting(_ k: Key, to v: Int, in text: inout String) {
        guard let r = text.range(of: k.pattern, options: .regularExpression) else { return }
        text.replaceSubrange(r, with: #"<\#(k.tag) name="\#(k.name)">\#(v)</\#(k.tag)>"#)
    }

    /// Your normal value, remembered when no account's Roblox is running.
    private static func base(_ k: Key) -> Int? { UserDefaults.standard.object(forKey: k.baseKey) as? Int }

    private static func update(_ change: (inout String) -> Void) {
        guard let f = file, let text = try? String(contentsOf: f, encoding: .utf8) else { return }
        var updated = text
        change(&updated)
        if updated != text { try? updated.write(to: f, atomically: true, encoding: .utf8) }
    }

    /// Call right before launching. Your own values are learned while the app is idle (see
    /// rememberCurrentAsBase), never here: a retried launch would find the previous attempt's
    /// cap in the file and take it as yours. The one exception is a value never learned at all,
    /// and then only when no account's Roblox is running.
    static func apply(fpsCap: Int?, lowGraphics: Bool, othersCapped: Bool) {
        update { text in
            if !othersCapped {
                for k in all where base(k) == nil {
                    if let v = value(k, in: text) { UserDefaults.standard.set(v, forKey: k.baseKey) }
                }
            }
            if let v = fpsCap ?? base(fps) { setting(fps, to: v, in: &text) }
            for k in [quality, savedQuality] {
                if let v = lowGraphics ? 1 : base(k) { setting(k, to: v, in: &text) }
            }
        }
    }

    /// Takes the file's current values as your normal settings (call only while no account's
    /// Roblox is running).
    static func rememberCurrentAsBase() {
        guard let f = file, let text = try? String(contentsOf: f, encoding: .utf8) else { return }
        for k in all {
            if let v = value(k, in: text), v != base(k) { UserDefaults.standard.set(v, forKey: k.baseKey) }
        }
    }

    /// Puts your normal settings back (after a launch, when an account's Roblox closes, on quit).
    static func restoreBase() {
        update { text in
            for k in all { if let b = base(k) { setting(k, to: b, in: &text) } }
        }
    }
}
