import Foundation

// Plain checks instead of XCTest, which needs full Xcode (the app builds with only the
// Command Line Tools). Run with ./test.sh.

var failures = 0

func check(_ what: String, _ ok: Bool, line: Int = #line) {
    if !ok {
        failures += 1
        print("FAILED (line \(line)): \(what)")
    }
}

func decode(_ json: String) throws -> [Account] { try FileStore.decode(Data(json.utf8)) }

// MARK: AccountData.json

do {
    let windows = #"""
    [{"Valid":true,"SecurityToken":"cookie","Username":"Builder","LastUse":"2024-01-02T03:04:05.1234567-05:00",
      "Group":"Default","UserID":42,"Fields":{"Custom":"kept"},"LastAttemptedRefresh":"2024-01-01T00:00:00Z",
      "BrowserTrackerID":"123","Alias":"Main","Description":"notes","Password":"pw"}]
    """#
    let a = try decode(windows)[0]
    check("basic fields", a.id == 42 && a.username == "Builder" && a.cookie == "cookie" && a.alias == "Main")
    check("Default group is shown as no group", a.group == "")
    check("7-digit fractions of a second", a.lastUse.map { abs($0.timeIntervalSince1970 - 1_704_182_645.123) < 0.01 } == true)

    let back = try FileStore.decode(FileStore.encode([a]))[0]
    check("round trip keeps the original manager's fields",
          back.otherFields?["Custom"] == "kept" && back.password == "pw" && back.lastAttemptedRefresh == "2024-01-01T00:00:00Z"
              && back.browserTrackerID == "123")

    var b = a
    b.fpsCap = 15; b.ramLimitMB = 0; b.lowGraphics = true; b.savedPlaceId = "1818"; b.displayName = "Bob"; b.group = "Alts"
    let c = try FileStore.decode(FileStore.encode([b]))[0]
    check("round trip keeps the Mac settings", c.fpsCap == 15 && c.ramLimitMB == 0 && c.lowGraphics
        && c.savedPlaceId == "1818" && c.displayName == "Bob" && c.group == "Alts")
} catch { check("AccountData.json: \(error)", false) }

check("byte order mark is accepted", (try? decode("\u{FEFF}[]")) != nil)
check("password-protected files are refused", (try? decode("Roblox Account Manager created by ic3w0lf22 ...")) == nil)
check("encrypted files are refused", (try? decode("\u{01}\u{02}\u{03}")) == nil)

// MARK: Links

check("bare place ID", Launcher.parsePlaceId(" 1818 ") == 1818)
check("game page link", Launcher.parsePlaceId("https://www.roblox.com/games/1818/Classic-Crossroads") == 1818)
check("localized game page link", Launcher.parsePlaceId("https://www.roblox.com/de/games/1818/x") == 1818)
check("not a place", Launcher.parsePlaceId("hello") == nil)

// MARK: RAM limit

do {
    var a = Account(id: 1, username: "a", displayName: "a", cookie: "")
    a.ramLimitMB = 0
    check("0 means no limit", a.effectiveRamLimitMB == nil)
    a.ramLimitMB = 1500
    check("an account's own limit", a.effectiveRamLimitMB == 1500)
}

print(failures == 0 ? "All checks passed." : "\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
