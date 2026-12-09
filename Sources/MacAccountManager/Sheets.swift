import AppKit
import SwiftUI

// MARK: - Sheets

struct LoginSheet: View {
    @EnvironmentObject var store: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var working = false
    @State private var manualCookie = ""
    @State private var info = "Sign in below. This window closes by itself once you're signed in."
    @StateObject private var login = LoginController()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sign in to Roblox").font(.headline)
                if working { ProgressView().controlSize(.small) }
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout).lineLimit(2).textSelection(.enabled)
                } else {
                    Text(info).foregroundStyle(.secondary).font(.callout).lineLimit(2)
                }
                Spacer()
                Button("I've Signed In") { manualCheck() }.disabled(working)
                    .help("Use this if the window doesn't close after you sign in")
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(10)
            Divider()
            LoginWebView(controller: login)
            Divider()
            HStack {
                TextField("…or paste a .ROBLOSECURITY cookie", text: $manualCookie)
                Button("Add") { add(manualCookie) }.disabled(manualCookie.isEmpty || working)
            }.padding(10)
        }
        .frame(width: 900, height: 720)
        .onAppear { login.onCookie = { cookie in add(cookie) } }
        .onDisappear { login.stop() }
    }

    private func manualCheck() {
        error = nil
        login.check(force: true) { found in
            if !found { error = "No Roblox login found in this window yet. Finish signing in (including any verification), then try again." }
        }
    }

    private func add(_ cookie: String) {
        guard !working else { return }
        working = true
        error = nil
        info = "Signed in — checking the account…"
        Task {
            do {
                let acct = try await store.add(cookie: cookie)
                info = "Added \(acct.username)."
                dismiss()
            } catch {
                self.error = "Couldn't add the account: \(error.localizedDescription)"
            }
            working = false
        }
    }
}

struct ImportSheet: View {
    @EnvironmentObject var store: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading) {
            Text("Import Cookies").font(.headline)
            Text("Paste one .ROBLOSECURITY cookie per line.").foregroundStyle(.secondary)
            TextEditor(text: $text).font(.system(.caption, design: .monospaced)).border(.separator)
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    working = true
                    Task { await store.importCookies(text); working = false; dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(text.isEmpty || working)
            }
        }
        .padding()
        .frame(width: 560, height: 380)
    }
}

struct ServerListSheet: View {
    @EnvironmentObject var store: AccountStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("jobId") private var jobId = ""
    let placeId: Int64
    let accountIds: [Account.ID]

    @State private var servers: [RobloxServer] = []
    @State private var cursor: String?
    @State private var selected: RobloxServer.ID?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            Text("Public Servers — Place \(String(placeId))").font(.headline)
            Table(servers, selection: $selected) {
                TableColumn("Players") { (s: RobloxServer) in Text("\(s.playing ?? 0) / \(s.maxPlayers)") }.width(70)
                TableColumn("Ping") { (s: RobloxServer) in Text(s.ping.map { "\($0) ms" } ?? "—") }.width(60)
                TableColumn("Job ID", value: \.id)
            }
            .contextMenu(forSelectionType: RobloxServer.ID.self) { ids in
                Button("Copy Job ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ids.first ?? "", forType: .string)
                }
            } primaryAction: { ids in if let id = ids.first { join(id) } }
            HStack {
                if loading { ProgressView().controlSize(.small) }
                if let error { Text(error).foregroundStyle(.red).font(.callout).lineLimit(2) }
                Spacer()
                Button("Load More") { Task { await load() } }.disabled(cursor == nil || loading)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join Selected") { if let s = selected { join(s) } }
                    .keyboardShortcut(.defaultAction).disabled(selected == nil || accountIds.isEmpty)
            }
        }
        .padding()
        .frame(width: 620, height: 460)
        .task { await load() }
    }

    private func load() async {
        loading = true
        do {
            let (page, next) = try await RobloxAPI.publicServers(placeId: placeId, cursor: cursor)
            let seen = Set(servers.map(\.id))   // pages can overlap; duplicate IDs break the table
            servers += page.filter { !seen.contains($0.id) }
            cursor = next
            error = nil
        } catch { self.error = error.localizedDescription }
        loading = false
    }

    private func join(_ id: String) {
        jobId = id
        store.join(accountIds, target: .place(placeId: placeId, jobId: id))
        dismiss()
    }
}

struct SettingsView: View {
    @AppStorage("multiInstance") private var multiInstance = true
    @AppStorage("joinDelay") private var joinDelay = 20.0
    @AppStorage("sandboxCopies") private var sandboxCopies = true
    @AppStorage("defaultRamLimitMB") private var defaultRamLimitMB = 0
    @AppStorage("ramLimitAction") private var ramLimitAction = RamLimitAction.warn.rawValue
    @AppStorage("pauseRobloxUpdater") private var pauseUpdater = true
    @State private var updaterMessage: String?
    @State private var copiesMessage: String?

    var body: some View {
        Form {
            Section("Launching") {
                Toggle("Allow multiple Roblox instances", isOn: $multiInstance)
                Text("Each account runs in its own copy of Roblox, kept in this app's folder. Copies are clones, so they use almost no disk space, and they're rebuilt automatically when Roblox updates.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Keep Roblox copies out of the Keychain (sandbox)", isOn: $sandboxCopies)
                Text("On: no Keychain password prompts. Off: copies start through macOS's normal launcher, which may ask for Keychain access. Try Off if games keep disconnecting.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Delete Roblox Copies") {
                    do { try RobloxCopies.removeAll(); AccountStore.resetTicketlessMemory(); copiesMessage = "Deleted. They'll be recreated on the next launch." }
                    catch { copiesMessage = "Couldn't delete: \(error.localizedDescription). Close all Roblox windows first." }
                }
                if let copiesMessage { Text(copiesMessage).font(.caption) }
                Stepper(value: $joinDelay, in: 0...60, step: 1) {
                    Text("Delay between accounts: \(Int(joinDelay)) s")
                }
            }
            Section("Roblox Updates") {
                Toggle("Pause Roblox updates while this app is open", isOn: $pauseUpdater)
                    .onChange(of: pauseUpdater) { updaterMessage = UpdaterGuard.sync() }
                Text("Accounts on different Roblox test versions make Roblox reinstall itself, which closes every open Roblox window. Pausing stops that; updates resume when you quit this app.")
                    .font(.caption).foregroundStyle(.secondary)
                if let updaterMessage { Text(updaterMessage).font(.caption) }
            }
            Section("RAM Limit") {
                Stepper(value: $defaultRamLimitMB, in: 0...16384, step: 256) {
                    Text("Default limit per account: " + (defaultRamLimitMB == 0 ? "None" : "\(defaultRamLimitMB) MB"))
                }
                Picker("When an account goes over", selection: $ramLimitAction) {
                    ForEach(RamLimitAction.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Text("Set a different limit for one account with Account Utilities → Set RAM Limit. macOS can't hard-cap another app's memory, so the limit is enforced by warning you or closing that account's Roblox.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
