import Foundation
import SwiftUI

@MainActor
final class AccountStore: ObservableObject {
    @Published var accounts: [Account] = [] { didSet { save() } }
    @Published var headshots: [Int64: URL] = [:]
    @Published var status = ""
    @Published var isLaunching = false
    @Published var isUpdating = false
    @Published var robloxUpdateAvailable = false

    @Published var ramUsage: [Account.ID: UInt64] = [:]   // bytes, for accounts with a running instance
    /// Which running Roblox belongs to which account. Remembered across app restarts so the
    /// RAM column, RAM limits and FPS restore keep working for games that are already open.
    var launchedAt: [Account.ID: Date] = [:]
    var disconnectReported: Set<Account.ID> = []   // already alerted for this account's current game
    var pollCount = 0
    var copiesRan = true   // an account's Roblox may have run since settings were last restored
    var robloxPids: [Account.ID: pid_t] = [:] {
        didSet {
            guard !demo else { return }
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: robloxPids.map { (String($0.key), Int($0.value)) }),
                                      forKey: "trackedRobloxPids")
        }
    }
    @Published var overLimit = Set<Account.ID>()

    /// When this Mac last asked Roblox to sign an account in (ticket launch), and how far apart
    /// sign-ins must be. Measured from today's logs: sign-ins ≤29s apart were refused (429),
    /// ≥39s apart went through.
    static var lastSignInAttempt: Date?
    static let signInSpacing: Double = 45
    /// Whether joining by sending a game link to an already-signed-in copy has worked;
    /// nil = not tried yet.
    static var ticketlessWorks: Bool? {
        get { UserDefaults.standard.object(forKey: "gameLinkJoinWorks") as? Bool }
        set { UserDefaults.standard.set(newValue, forKey: "gameLinkJoinWorks") }
    }
    /// Delivered game links that didn't join, before ticketless joins have ever worked.
    static var ticketlessFailures: Int {
        get { UserDefaults.standard.integer(forKey: "gameLinkJoinFailures") }
        set { UserDefaults.standard.set(newValue, forKey: "gameLinkJoinFailures") }
    }
    /// Forget what was learned about joining without signing in (Delete Roblox Copies).
    static func resetTicketlessMemory() {
        UserDefaults.standard.removeObject(forKey: "gameLinkJoinWorks")
        UserDefaults.standard.removeObject(forKey: "gameLinkJoinFailures")
    }

    private var loading = false
    private(set) var demo = false
    private var storageBlocked = false
    private var launchTask: Task<Void, Never>?
    private var launchRun = 0

    init() {
        loading = true
        if ProcessInfo.processInfo.environment["RAM_DEMO"] != nil {
            // Preview-only sample data; never saved.
            demo = true
            accounts = (1...14).map { n in
                Account(id: Int64(n), username: "player\(n)", displayName: "player\(n)", cookie: "",
                        alias: ["SEER", "BLADE", "HEALER"][n % 3], description: "HOLDING:N/A BANK:n/a",
                        group: n > 10 ? "Alts" : "")
            }
            accounts[1].ramLimitMB = 2048
            // Link sample account 1 to this app's own process to exercise the RAM monitor.
            robloxPids[1] = ProcessInfo.processInfo.processIdentifier
        } else {
            switch FileStore.load() {
            case .found(let list):
                accounts = list
            case .failed(let why):
                storageBlocked = true
                status = "Couldn't read AccountData.json (\(why)). Saving is turned off so it isn't overwritten."
            case .notFound:
                migrateLegacyFile()
            }
        }
        loading = false
        if !demo {
            restoreTrackedProcesses()
            RobloxCopies.learnOwnersFromLogsIfNeeded()
        }
        refreshHeadshots()
        startRamMonitor()
        NotificationCenter.default.addObserver(forName: RobloxAPI.cookieRotated, object: nil, queue: .main) { [weak self] note in
            guard let old = note.userInfo?["old"] as? String, let new = note.userInfo?["new"] as? String else { return }
            MainActor.assumeIsolated {
                guard let self, let i = self.accounts.firstIndex(where: { $0.cookie == old }) else { return }
                self.accounts[i].cookie = new
            }
        }
    }

    /// Re-links Roblox windows that were opened before this app was restarted.
    private func restoreTrackedProcesses() {
        let saved = UserDefaults.standard.dictionary(forKey: "trackedRobloxPids") as? [String: Int] ?? [:]
        let running = ProcessInfoHelper.robloxPids()
        var restored: [Account.ID: pid_t] = [:]
        for (key, value) in saved {
            let pid = pid_t(value)
            guard let id = Int64(key), running.contains(pid), accounts.contains(where: { $0.id == id }),
                  let path = ProcessInfoHelper.path(pid), path.hasPrefix(RobloxCopies.folder.path + "/") || (!AppSettings.multiInstance && path.contains("/Roblox.app/"))
            else { continue }   // never adopt a Roblox you opened yourself
            restored[id] = pid
            launchedAt[id] = ProcessInfoHelper.startTime(pid)   // where to start reading its log for kick alerts
        }
        robloxPids = restored
        // If no account's Roblox is open any more, make sure your normal frame-rate setting is back.
        if !RobloxCopies.anyRunning { LaunchSettings.restoreBase() }
    }

    /// One-time move from the previous Mac format (encrypted accounts.dat) to AccountData.json.
    private func migrateLegacyFile() {
        guard let list = FileStore.loadLegacy() else { return }
        accounts = list
        do {
            try FileStore.save(list)
            FileStore.removeLegacy()
            status = "Moved \(list.count) account(s) to AccountData.json."
        } catch {
            storageBlocked = true
            status = "Couldn't write AccountData.json (\(error.localizedDescription)). Your accounts are still in the old file."
        }
    }

    /// Adding accounts while saving is off would look fine but lose them on quit.
    private func requireStorage() throws {
        if storageBlocked {
            throw RobloxError.message("Accounts can't be saved because the existing account file couldn't be read or written. Fix or move the file in \(FileStore.folder.path), then reopen this app.")
        }
    }

    private func save() {
        guard !loading, !demo, !storageBlocked else { return }
        do { try FileStore.save(accounts) } catch { status = "Failed to save accounts: \(error.localizedDescription)" }
    }

    /// Imports an AccountData.json from the original Windows manager (or another Mac).
    /// Accounts already in the list are updated; others are added.
    func importAccountData(from url: URL) {
        do {
            try requireStorage()
            let incoming = try FileStore.decode(Data(contentsOf: url))
            var added = 0, updated = 0
            var list = accounts   // edit a copy so the file is saved once, not once per account
            for acct in incoming where acct.id != 0 && !acct.cookie.isEmpty {
                if let i = list.firstIndex(where: { $0.id == acct.id }) {
                    var merged = acct
                    let old = list[i]
                    merged.ramLimitMB = acct.ramLimitMB ?? old.ramLimitMB
                    merged.fpsCap = acct.fpsCap ?? old.fpsCap
                    merged.lowGraphics = acct.lowGraphics || old.lowGraphics
                    merged.savedPlaceId = acct.savedPlaceId ?? old.savedPlaceId
                    merged.savedJobId = acct.savedJobId ?? old.savedJobId
                    if merged.displayName == merged.username { merged.displayName = old.displayName }
                    list[i] = merged
                    updated += 1
                } else {
                    list.append(acct)
                    added += 1
                }
            }
            accounts = list
            refreshHeadshots()
            status = "Imported AccountData.json: \(added) added, \(updated) updated. Use Check Session to see which logins still work."
        } catch {
            status = "Couldn't import: \(error.localizedDescription)"
        }
    }

    func refreshHeadshots() {
        let ids = accounts.map(\.id)
        Task { headshots = await RobloxAPI.headshots(userIds: ids) }
    }

    func index(of id: Account.ID) -> Int? { accounts.firstIndex { $0.id == id } }

    /// Applies `change` to every account in `ids`. `accounts` is assigned once, so the file is
    /// written (and the list redrawn) once rather than once per account.
    func update(_ ids: Set<Account.ID>, _ change: (inout Account) -> Void) {
        var list = accounts
        for i in list.indices where ids.contains(list[i].id) { change(&list[i]) }
        if list != accounts { accounts = list }
    }

    // MARK: Adding

    @discardableResult
    func add(cookie raw: String) async throws -> Account {
        try requireStorage()
        let cookie = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = try await RobloxAPI.authenticatedUser(cookie: cookie)
        if let i = index(of: user.id) {
            accounts[i].cookie = user.cookie   // not `cookie`: Roblox may have replaced it
            accounts[i].username = user.name
            accounts[i].displayName = user.displayName
            accounts[i].valid = true
            status = "Updated \(user.name)."
            return accounts[i]
        }
        let acct = Account(id: user.id, username: user.name, displayName: user.displayName, cookie: user.cookie)
        accounts.append(acct)
        status = "Added \(user.name)."
        refreshHeadshots()
        return acct
    }

    /// Accepts one cookie per line; also finds cookies inside "user:pass:cookie" style lines.
    func importCookies(_ text: String) async {
        do { try requireStorage() } catch { status = error.localizedDescription; return }
        let cookies = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let l = String(line).trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return nil }
            let junk = CharacterSet(charactersIn: "\"',;").union(.whitespaces)
            if let r = l.range(of: "_|WARNING:") {
                return String(l[r.lowerBound...]).components(separatedBy: .whitespaces)[0].trimmingCharacters(in: junk)
            }
            return l.trimmingCharacters(in: junk)
        }
        var ok = 0, invalid = 0, failed = 0
        for c in cookies {
            do { try await add(cookie: c); ok += 1 }
            catch RobloxError.invalidSession { invalid += 1 }
            catch { failed += 1 }   // offline / Roblox down: the cookie may be fine
        }
        status = "Imported \(ok) account(s)" + (invalid > 0 ? ", \(invalid) invalid" : "")
            + (failed > 0 ? ", \(failed) couldn't be checked (network)." : ".")
    }

    func remove(_ ids: Set<Account.ID>) {
        accounts.removeAll { ids.contains($0.id) }
        for id in ids { robloxPids[id] = nil; ramUsage[id] = nil; overLimit.remove(id) }
    }

    func validate(_ ids: Set<Account.ID>) async {
        var expired = 0, failed = 0
        for id in ids {
            guard let i = index(of: id) else { continue }
            do {
                _ = try await RobloxAPI.authenticatedUser(cookie: accounts[i].cookie)
                if let j = index(of: id) { accounts[j].valid = true }
            } catch RobloxError.invalidSession {
                expired += 1
                if let j = index(of: id) { accounts[j].valid = false }
            } catch {
                failed += 1   // offline / Roblox down: don't mark the account as expired
            }
        }
        status = "Checked \(ids.count) account(s): \(expired) expired" + (failed > 0 ? ", \(failed) couldn't be checked (network)." : ".")
    }

    // MARK: Joining

    func join(_ ids: [Account.ID], target: JoinTarget, shuffle: Bool = false) {
        guard !isLaunching else { status = "Already launching — wait or press Cancel."; return }
        guard !isUpdating else { status = "Wait for the Roblox update to finish."; return }
        // Keep the order the accounts appear in the list.
        let list = ids.compactMap { id in accounts.first { $0.id == id } }
        guard !list.isEmpty else { status = "Select at least one account."; return }
        isLaunching = true
        launchRun += 1
        let run = launchRun
        launchTask = Task {
            defer { if launchRun == run { isLaunching = false } }
            var failures: [String] = []
            for (n, acct) in list.enumerated() {
                if Task.isCancelled { break }
                status = "Launching \(acct.label) (\(n + 1)/\(list.count))…"
                var waited = 0.0
                var signedInThisAccount = false   // did this account go through a sign-in?
                do {
                    var t = target
                    // Shuffle: pick a random non-full public server when no Job ID was given.
                    if shuffle, case .place(let pid, let job) = target, job.isEmpty,
                       let page = try? await RobloxAPI.publicServers(placeId: pid, cursor: nil),
                       let server = page.0.filter({ ($0.playing ?? 0) < $0.maxPlayers }).randomElement() {
                        t = .place(placeId: pid, jobId: server.id)
                    }
                    // Launch, then read Roblox's own log to see whether it really got in.
                    // Sign-ins (ticket launches) are spaced out because Roblox refuses ones that
                    // come too quickly (HTTP 429); refused ones are retried.
                    // Roblox allows one game per account: close this account's open window first,
                    // or the new one would get the old one disconnected anyway.
                    if let open = robloxPids[acct.id], ProcessInfoHelper.isAlive(open) {
                        status = "Closing \(acct.label)'s open Roblox window first…"
                        closeRoblox(of: acct.id)
                        for _ in 0..<12 where ProcessInfoHelper.isAlive(open) { try? await Task.sleep(for: .milliseconds(500)) }
                    }
                    var attempt = 0
                    var finishedUpdate = false
                    // Each account has its own Roblox copy. If that copy is still signed in as this
                    // account, launch without a ticket (no sign-in, so nothing to rate-limit) —
                    // unless an earlier try showed Roblox doesn't support that.
                    var pick = AppSettings.multiInstance ? RobloxCopies.slot(for: acct.id) : (slot: 0, alreadyLoggedIn: false)
                    if Self.ticketlessWorks == false { pick.alreadyLoggedIn = false }
                    launchLoop: while true {
                        attempt += 1
                        let ticketless = pick.alreadyLoggedIn
                        if !ticketless {
                            // Roblox's sign-in server allows about one sign-in every ~40s from this Mac,
                            // and every refused attempt restarts that wait. Keep sign-ins spaced out.
                            if let last = Self.lastSignInAttempt {
                                let wait = Int((Self.signInSpacing - Date().timeIntervalSince(last)).rounded(.up))
                                if wait > 0 {
                                    for left in stride(from: wait, to: 0, by: -1) {
                                        if Task.isCancelled { break launchLoop }
                                        status = "Signing in \(acct.label) in \(left)s (Roblox allows about one sign-in every \(Int(Self.signInSpacing))s)…"
                                        try? await Task.sleep(for: .seconds(1))
                                    }
                                    waited += Double(wait)
                                }
                            }
                            status = "Signing in \(acct.label)…"
                            Self.lastSignInAttempt = Date()
                            signedInThisAccount = true
                        }
                        let started = Date()
                        let before = ProcessInfoHelper.robloxPids()
                        // Roblox reads its frame-rate setting at startup, so set this account's cap now.
                        // (Any open copy may have saved its cap into the file, so don't treat that as your setting.)
                        LaunchSettings.apply(fpsCap: acct.fpsCap, lowGraphics: acct.lowGraphics, othersCapped: RobloxCopies.anyRunning)
                        let gameLink = try await Launcher.launch(acct, target: t, slot: AppSettings.multiInstance ? pick.slot : nil,
                                                                 mode: ticketless ? .alreadyLoggedIn : .ticket)
                        if let i = index(of: acct.id) { 
                            var a = accounts[i]   // assigned once, so the file is saved once
                            a.lastUse = Date()
                            // Only a ticket launch checks the saved cookie; a signed-in copy doesn't use it.
                            if !ticketless { a.valid = true }
                            accounts[i] = a
                        }
                        // Link the new Roblox window to this account (for the RAM column/limit).
                        // Time spent waiting counts toward the delay before the next account.
                        waited += await attachNewProcess(to: acct.id, excluding: before,
                                                          copy: AppSettings.multiInstance ? RobloxCopies.copyURL(pick.slot) : nil)
                        // Only read this copy's own logs (not your normal Roblox or other copies).
                        let marker = AppSettings.multiInstance ? "Roblox Copies/Roblox \(pick.slot).app" : nil
                        var linkSent = false
                        if ticketless {
                            // Wait for the copy to come up signed in, then hand it the game link.
                            status = "Opening \(acct.label)'s Roblox (already signed in)…"
                            let ready = await RobloxLog.waitForText("userDidLogin", since: started, timeout: 12, mentioning: marker)
                            if ready, let pid = robloxPids[acct.id] {
                                try? await Task.sleep(for: .seconds(1))   // let its home screen finish loading
                                do {
                                    try await Launcher.sendGameLink(gameLink, to: pid)
                                    linkSent = true
                                } catch {
                                    status = "Couldn't hand the game to Roblox (\(error.localizedDescription)). If macOS asked about controlling Roblox, click OK, or allow it in System Settings → Privacy & Security → Automation. Signing in instead…"
                                }
                            }
                        }
                        let logStart = Date()
                        // A join normally shows up within ~2s; don't keep a ticketless try waiting long.
                        // No link delivered (copy not signed in, or no permission): fall back right away.
                        let outcome = (ticketless && !linkSent) ? .unknown
                            : await RobloxLog.waitForOutcome(since: started, timeout: ticketless ? 20 : 25, mentioning: marker)
                        waited += Date().timeIntervalSince(logStart)
                        if Task.isCancelled { break launchLoop }
                        if case .loginFailed = outcome { Self.lastSignInAttempt = Date() }   // its retry counts too

                        switch outcome {
                        case .joined(let uid) where uid != nil && uid != acct.id:
                            // The copy was signed in as a different account: close it and sign in properly.
                            closeRoblox(of: acct.id)
                            if AppSettings.multiInstance { RobloxCopies.owners[pick.slot] = uid }
                            status = "That Roblox copy was signed in as another account. Signing \(acct.label) in…"
                            try? await Task.sleep(for: .seconds(2))
                            pick = (RobloxCopies.slot(for: acct.id).slot, false)

                        case .joined:
                            if AppSettings.multiInstance { RobloxCopies.owners[pick.slot] = acct.id }
                            if ticketless { Self.ticketlessWorks = true; Self.ticketlessFailures = 0 }
                            break launchLoop

                        case .unknown where ticketless, .loginFailed where ticketless:
                            // Didn't join without a ticket. If it never has, stop trying that way.
                            closeRoblox(of: acct.id)
                            // Only give up on this method after several delivered links still didn't
                            // join (one failure can just be a full server or a slow network).
                            if linkSent, Self.ticketlessWorks != true {
                                Self.ticketlessFailures += 1
                                if Self.ticketlessFailures >= 3 { Self.ticketlessWorks = false }
                            } else if Self.ticketlessWorks == true { RobloxCopies.owners[pick.slot] = nil }   // that copy's login expired
                            try? await Task.sleep(for: .seconds(2))
                            pick.alreadyLoggedIn = false

                        case .pendingUpdate where UpdaterGuard.isPaused && !finishedUpdate:
                            // Roblox quits at startup if it has a half-finished update; let it finish once.
                            finishedUpdate = true
                            status = "Roblox has to finish an update first — letting it install (this closes open Roblox windows)…"
                            guard await UpdaterGuard.finishPendingUpdate() else {
                                throw RobloxError.message("Roblox couldn't finish its update. Open Roblox once by itself, then try again.")
                            }
                            status = "Update finished. Relaunching \(acct.label)…"

                        case .loginFailed(429) where attempt < 4:
                            // Refused for signing in too soon; the spacing above waits it out.
                            closeRoblox(of: acct.id)

                        case .loginFailed(let code):
                            closeRoblox(of: acct.id)
                            throw RobloxError.message(code == 429
                                ? "Roblox kept refusing the sign-in (429). Wait a couple of minutes and try again."
                                : "Roblox couldn't sign in with this account (HTTP \(code)). Try Check Session or re-add the account.")

                        default:
                            pollRam()   // drops the process if it already exited
                            if robloxPids[acct.id] == nil {
                                throw RobloxError.message("Roblox started but closed right away. Check that Roblox opens on its own, then try again.")
                            }
                            break launchLoop   // still loading; assume it's fine
                        }
                    }
                } catch {
                    if Task.isCancelled { LaunchSettings.restoreBase(); return }   // keep "Launch cancelled."
                    if case RobloxError.invalidSession = error, let i = index(of: acct.id) { accounts[i].valid = false }
                    status = "\(acct.label): \(error.localizedDescription)"
                    if list.count == 1 { LaunchSettings.restoreBase(); return }
                    failures.append("\(acct.label) — \(error.localizedDescription)")
                }
                LaunchSettings.restoreBase()   // keep your normal Roblox at its own frame rate
                // The gap between accounts is only needed around sign-ins (which have their own
                // spacing); accounts that joined via their signed-in copy go straight on.
                if n < list.count - 1, signedInThisAccount {
                    try? await Task.sleep(for: .seconds(max(0, AppSettings.joinDelay - waited)))
                }
            }
            guard !Task.isCancelled else { return }
            if failures.isEmpty {
                status = "Launched \(list.count) account(s)."
            } else {
                status = "Launched \(list.count - failures.count) of \(list.count). Failed: " + failures.joined(separator: "; ")
            }
        }
    }

    // MARK: Per-account limits (used by the right-click menu and Account Utilities)

    func promptRamLimit(for ids: Set<Account.ID>) {
        guard !ids.isEmpty else { return }
        let current = accounts.first { ids.contains($0.id) }?.ramLimitMB.map(String.init) ?? ""
        let def = AppSettings.defaultRamLimitMB
        guard let input = promptText(
            "Set RAM Limit (MB)",
            message: "Applies to \(ids.count) account(s). Leave empty to use the default (\(def == 0 ? "none" : "\(def) MB")), or enter 0 for no limit. Example: 1500",
            initial: current) else { return }
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        let value: Int?
        if trimmed.isEmpty { value = nil }
        else if let mb = Int(trimmed), (0...1_048_576).contains(mb) { value = mb }
        else { status = "RAM limit must be a whole number of MB (0 to 1048576)."; return }
        update(ids) { $0.ramLimitMB = value }
        pollRam()
        status = "RAM limit updated."
    }

    func promptFpsCap(for ids: Set<Account.ID>) {
        guard !ids.isEmpty else { return }
        let current = accounts.first { ids.contains($0.id) }?.fpsCap.map(String.init) ?? ""
        guard let input = promptText(
            "Set Max FPS",
            message: "Applies to \(ids.count) account(s) the next time they join. Example: 15 to save power, or 240 to unlock past 60. Leave empty to use Roblox's normal setting.",
            initial: current) else { return }
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        let value: Int?
        if trimmed.isEmpty { value = nil }
        else if let fps = Int(trimmed), (1...1000).contains(fps) { value = fps }
        else { status = "Max FPS must be a whole number from 1 to 1000."; return }
        update(ids) { $0.fpsCap = value }
        let running = ids.contains { robloxPids[$0] != nil }
        status = value.map { "Max FPS set to \($0)." } ?? "Max FPS cleared."
        if running { status += " Rejoin to apply it to windows that are already open." }
    }

    /// Checks for a newer Roblox and, if you agree, installs it (closes every Roblox window).
    func updateRoblox() async {
        guard !isUpdating else { return }
        guard !isLaunching else { status = "Wait for the current launch to finish first."; return }
        guard Launcher.robloxApp != nil else { status = "Roblox is not installed. Install it from roblox.com/download."; return }
        isUpdating = true
        defer { isUpdating = false }
        status = "Checking for a Roblox update…"
        let installed = UpdaterGuard.installedVersion ?? "unknown"
        let latest = await UpdaterGuard.latestVersion()
        if let latest, latest == installed {
            robloxUpdateAvailable = false
            status = "Roblox is up to date (version \(latest))."
            return
        }
        let title = latest.map { "Update Roblox to version \($0)?" } ?? "Couldn't check Roblox's newest version. Reinstall the latest Roblox anyway?"
        guard confirm(title, message: "You have version \(installed). Updating closes every open Roblox window, including your own.",
                      button: "Update") else { status = ""; return }
        Launcher.killAllRoblox()
        try? await Task.sleep(for: .seconds(2))
        status = "Updating Roblox… (downloading and installing, this can take a minute)"
        let ok = await UpdaterGuard.runInstaller()
        let now = UpdaterGuard.installedVersion ?? "unknown"
        if ok || now != installed {
            robloxUpdateAvailable = latest.map { $0 != now } ?? false
            status = "Roblox updated to version \(now). Each account's copy is refreshed on its next join; macOS will ask once more to let this app control each copy (click OK)."
        } else {
            status = "Roblox's installer didn't finish. Try again, or reinstall Roblox from roblox.com/download."
        }
    }

    /// Quietly checks for a newer Roblox when the app opens; only says something if there is one.
    func checkForRobloxUpdate() async {
        guard let latest = await UpdaterGuard.latestVersion(), let installed = UpdaterGuard.installedVersion else { return }
        robloxUpdateAvailable = latest != installed
        if robloxUpdateAvailable, status.isEmpty {
            status = "A Roblox update is available (version \(latest)). Click Update Roblox to install it."
        }
    }

    /// Turns Low Graphics on for all of `ids` (or off, if they all have it already).
    func toggleLowGraphics(for ids: Set<Account.ID>) {
        guard !ids.isEmpty else { return }
        let turnOn = accounts.contains { ids.contains($0.id) && !$0.lowGraphics }
        update(ids) { $0.lowGraphics = turnOn }
        status = turnOn ? "Low Graphics on: graphics quality 1 (uses less RAM)." : "Low Graphics off."
        if ids.contains(where: { robloxPids[$0] != nil }) { status += " Rejoin to apply it to windows that are already open." }
    }

    /// Closes the Roblox window linked to an account (e.g. one stuck on a login error).
    private func closeRoblox(of id: Account.ID) {
        if let pid = robloxPids[id] { ProcessInfoHelper.close(pid) }
        robloxPids[id] = nil
        ramUsage[id] = nil
    }

    func cancelLaunch() {
        launchTask?.cancel()
        launchRun += 1          // the cancelled run can no longer change isLaunching
        isLaunching = false
        status = "Launch cancelled."
    }
}
