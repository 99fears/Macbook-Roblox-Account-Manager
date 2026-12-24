import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Main window, laid out like the Windows Roblox Account Manager.
struct ContentView: View {
    @EnvironmentObject var store: AccountStore
    @EnvironmentObject var theme: Theme

    @AppStorage("placeId") private var placeId = ""
    @AppStorage("jobId") private var jobId = ""
    @AppStorage("followName") private var followName = ""
    @AppStorage("hideUsernames") private var hideUsernames = false
    @AppStorage("shuffleJobId") private var shuffle = false

    @State private var selection = Set<Account.ID>()
    @State private var aliasText = ""
    @State private var descText = ""
    @State private var placeInfo: (name: String, icon: URL?)?
    @State private var showLogin = false
    @State private var showImport = false
    @State private var showServers = false
    @State private var showTheme = false

    private var orderedSelection: [Account.ID] {
        AccountListView.grouped(store.accounts).flatMap(\.accounts).map(\.id).filter(selection.contains)
    }
    private var selectedAccounts: [Account] { store.accounts.filter { selection.contains($0.id) } }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 8) {
                AccountListView(selection: $selection, hideUsernames: hideUsernames)
                bottomBar
            }
            rightPanel.frame(width: 270)
        }
        .padding(10)
        .background(theme.background)
        .foregroundStyle(theme.text)
        .font(.system(size: 12))
        .tint(theme.accent)
        .preferredColorScheme(.dark)
        .onChange(of: selection) { loadSelected() }
        .onAppear { if let msg = UpdaterGuard.sync() { store.status = msg } }
        .task { await store.checkForRobloxUpdate() }
        .task(id: placeId) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            guard let pid = Launcher.parsePlaceId(placeId) else { placeInfo = nil; return }
            let info = await RobloxAPI.placeInfo(placeId: pid)
            if !Task.isCancelled { placeInfo = info }
        }
        .sheet(isPresented: $showLogin) { LoginSheet() }
        .sheet(isPresented: $showImport) { ImportSheet() }
        .sheet(isPresented: $showServers) {
            ServerListSheet(placeId: Launcher.parsePlaceId(placeId) ?? 0, accountIds: orderedSelection)
        }
    }

    // MARK: Bottom bar (under the list)

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Button("Add Account  ▾") {
                popUpMenu([
                    MenuEntry(title: "Sign In…") { showLogin = true },
                    MenuEntry(title: "Import Cookies…") { showImport = true },
                    MenuEntry(title: "Import AccountData.json…") { importAccountData() },
                    .divider,
                    MenuEntry(title: "Show AccountData.json in Finder") {
                        if FileManager.default.fileExists(atPath: FileStore.jsonURL.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([FileStore.jsonURL])
                        } else {
                            try? FileManager.default.createDirectory(at: FileStore.folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(FileStore.folder)
                            store.status = "No AccountData.json yet — it's created when you add an account."
                        }
                    },
                ])
            }.frame(width: 100)
            Button("Remove") { removeSelected() }.frame(width: 95).disabled(selection.isEmpty)
            Toggle("Hide Usernames", isOn: $hideUsernames)
                .toggleStyle(.checkbox).fixedSize()
            Spacer(minLength: 0)
            Button("Open Browser") { selectedAccounts.forEach(AccountBrowser.open) }
                .frame(width: 130).disabled(selection.isEmpty)
        }
        .buttonStyle(ThemedButtonStyle())
    }

    // MARK: Right panel

    private var rightPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if let info = placeInfo {
                    AsyncImage(url: info.icon) { $0.resizable() } placeholder: { Color.clear }
                        .frame(width: 15, height: 15).clipShape(RoundedRectangle(cornerRadius: 3))
                    Text(info.name).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                SettingsLink { Image(systemName: "gearshape").font(.system(size: 17)) }
                    .buttonStyle(.plain).help("Settings")
            }
            .frame(height: 22)

            Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 2) {
                GridRow {
                    Text("Place ID")
                    Color.clear.frame(width: 1, height: 1)
                    Label("Job ID", systemImage: "clock").labelStyle(.titleAndIcon)
                    Color.clear.frame(width: 1, height: 1)
                }
                GridRow {
                    ThemedField(text: $placeId).frame(width: 84)
                    Button { shuffle.toggle() } label: {
                        Image(systemName: "shuffle").foregroundStyle(shuffle ? theme.accent : theme.text.opacity(0.85))
                    }
                    .buttonStyle(.plain).help(shuffle ? "Shuffle on: joins a random server when Job ID is empty" : "Shuffle off")
                    ThemedField(text: $jobId)
                    Button { saveToAccount() } label: { Image(systemName: "square.and.arrow.down").font(.system(size: 14)) }
                        .buttonStyle(.plain).disabled(selection.count != 1)
                        .help("Save this Place ID / Job ID to the selected account")
                }
            }

            HStack(spacing: 6) {
                Button("Join Server") { joinPlace() }
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Utilities") { utilitiesMenu() }.frame(width: 64)
            }

            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    Text("Username").padding(.horizontal, 6).frame(height: 23).background(theme.field)
                    ThemedField(text: $followName)
                }
                Button("Follow") { followPlayer() }.frame(width: 64).disabled(followName.isEmpty)
            }

            HStack(spacing: 6) {
                ThemedField("Alias", text: $aliasText)
                Button("Set Alias") { setAlias() }.frame(width: 64).disabled(selection.isEmpty)
            }

            TextEditor(text: $descText)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(3)
                .background(theme.field)
                .overlay(Rectangle().stroke(theme.border.opacity(0.6)))
                .frame(height: 78)

            Grid(horizontalSpacing: 4, verticalSpacing: 6) {
                GridRow {
                    Button("Set Description") { setDescription() }.disabled(selection.isEmpty)
                    Button("Account Utilities") { accountUtilitiesMenu() }.disabled(selection.isEmpty)
                }
                GridRow {
                    Button("Edit Theme") { showTheme.toggle() }
                        .popover(isPresented: $showTheme, arrowEdge: .bottom) { ThemeEditor() }
                    Button("Close Roblox") {
                        let n = Launcher.closeManagedRoblox()
                        store.status = n == 0 ? ""
                            : AppSettings.multiInstance
                                ? "Closed \(n) account Roblox window(s) (a Roblox you opened yourself stays open)."
                                : "Closed all Roblox instances."
                    }
                }
                GridRow {
                    Button(store.isUpdating ? "Updating Roblox…" : (store.robloxUpdateAvailable ? "Update Roblox (new version)" : "Update Roblox")) {
                        Task { await store.updateRoblox() }
                    }
                    .disabled(store.isUpdating || store.isLaunching)
                    .help("Checks for a newer Roblox and installs it. Closes every open Roblox window.")
                    .gridCellColumns(2)
                }
            }

            HStack(spacing: 6) {
                if store.isLaunching {
                    ProgressView().controlSize(.mini)
                    Button("Cancel") { store.cancelLaunch() }.buttonStyle(.link)
                }
                Text(store.status).font(.system(size: 11)).opacity(0.65).lineLimit(5).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(ThemedButtonStyle())
    }

    // MARK: Actions

    private func loadSelected() {
        guard selection.count == 1, let a = selectedAccounts.first else {
            aliasText = ""
            descText = ""
            return
        }
        aliasText = a.alias
        descText = a.description
        if let saved = a.savedPlaceId, !saved.isEmpty {
            placeId = saved
            jobId = a.savedJobId ?? ""
        }
    }

    private func update(_ change: (inout Account) -> Void) {
        for id in selection { if let i = store.index(of: id) { change(&store.accounts[i]) } }
    }

    private func setAlias() {
        let v = aliasText
        guard selection.count == 1 || confirm("Set the alias of \(selection.count) accounts to \"\(v)\"?", button: "Set Alias") else { return }
        update { $0.alias = v }
    }

    private func setDescription() {
        let v = descText
        guard selection.count == 1 || confirm("Replace the description of \(selection.count) accounts?",
                                               message: v.isEmpty ? "The description box is empty, so this clears them." : v,
                                               button: "Set Description") else { return }
        update { $0.description = v }
    }

    private func saveToAccount() {
        let p = placeId, j = jobId
        update { $0.savedPlaceId = p.isEmpty ? nil : p; $0.savedJobId = j.isEmpty ? nil : j }
        store.status = p.isEmpty ? "Cleared saved place." : "Saved place to account."
    }

    private func removeSelected() {
        let names = selectedAccounts.map { $0.alias.isEmpty ? $0.username : $0.alias }
        guard confirm("Remove \(names.count) account(s)?", message: names.prefix(8).joined(separator: ", "), button: "Remove") else { return }
        store.remove(selection)
        selection = []
    }

    private func joinPlace() {
        var job = jobId
        if job.isEmpty, placeId.contains("privateServerLinkCode=") || placeId.contains("share?") {
            job = placeId   // private server link pasted into the Place ID box
        } else if job.isEmpty, let linked = Launcher.parseJobId(placeId) {
            job = linked    // join link to a specific server
        }
        guard let pid = Launcher.parsePlaceId(placeId) ?? (job.contains("share") ? 0 : nil) else {
            store.status = "Enter a valid Place ID."
            return
        }
        store.join(orderedSelection, target: .place(placeId: pid, jobId: job), shuffle: shuffle)
    }

    private func followPlayer() {
        let ids = orderedSelection
        let name = followName.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let uid = try await RobloxAPI.userId(forUsername: name)
                store.join(ids, target: .follow(userId: uid))
            } catch { store.status = error.localizedDescription }
        }
    }

    private func utilitiesMenu() {
        let hasPlace = Launcher.parsePlaceId(placeId) != nil
        popUpMenu([
            MenuEntry(title: "Server List…", enabled: hasPlace) { showServers = true },
            MenuEntry(title: "Open Game Page", enabled: hasPlace) {
                if let p = Launcher.parsePlaceId(placeId) { NSWorkspace.shared.open(URL(string: "https://www.roblox.com/games/\(p)")!) }
            },
            MenuEntry(title: "Copy Join Link", enabled: hasPlace) {
                guard let p = Launcher.parsePlaceId(placeId) else { return }
                var link = "https://www.roblox.com/games/start?placeId=\(p)"
                if !jobId.isEmpty, !jobId.contains("/") { link += "&gameInstanceId=\(jobId)" }
                copy(link)
            },
            .divider,
            MenuEntry(title: "Close Accounts' Roblox") { Launcher.closeManagedRoblox() },
            MenuEntry(title: "Close All Roblox (Including Your Own)") { Launcher.killAllRoblox() },
        ])
    }

    private func accountUtilitiesMenu() {
        let one = selectedAccounts.count == 1 ? selectedAccounts.first : nil
        popUpMenu([
            MenuEntry(title: "Set Group…") {
                let current = selectedAccounts.first?.group ?? ""
                if let g = promptText("Set Group", message: "Accounts are listed under their group. Leave empty for Default.", initial: current) {
                    let v = g.trimmingCharacters(in: .whitespaces)
                    update { $0.group = v }
                }
            },
            MenuEntry(title: "Set RAM Limit…") { store.promptRamLimit(for: selection) },
            MenuEntry(title: "Set Max FPS…") { store.promptFpsCap(for: selection) },
            MenuEntry(title: "Toggle Low Graphics") { store.toggleLowGraphics(for: selection) },
            MenuEntry(title: "Check Session") { let ids = selection; Task { await store.validate(ids) } },
            .divider,
            MenuEntry(title: "Copy Username", enabled: one != nil) { copy(one?.username ?? "") },
            MenuEntry(title: "Copy User ID", enabled: one != nil) { copy(one.map { String($0.id) } ?? "") },
            MenuEntry(title: "Copy Cookie", enabled: one != nil) { copy(one?.cookie ?? "") },
            MenuEntry(title: "Open Profile", enabled: one != nil) {
                if let a = one { NSWorkspace.shared.open(URL(string: "https://www.roblox.com/users/\(a.id)/profile")!) }
            },
        ])
    }

    private func importAccountData() {
        let panel = NSOpenPanel()
        panel.title = "Import AccountData.json"
        panel.message = "Choose an AccountData.json from the original Roblox Account Manager."
        panel.allowedContentTypes = [.json, .data]
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url { store.importAccountData(from: url) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        store.status = "Copied."
    }
}

// MARK: - Account list

struct AccountListView: View {
    @EnvironmentObject var store: AccountStore
    @EnvironmentObject var theme: Theme
    @Binding var selection: Set<Account.ID>
    let hideUsernames: Bool
    @State private var anchor: Account.ID?

    struct Group: Identifiable { let name: String; let accounts: [Account]; var id: String { name } }

    static func grouped(_ accounts: [Account]) -> [Group] {
        Dictionary(grouping: accounts) { $0.group.isEmpty ? "Default" : $0.group }
            .map { Group(name: $0.key, accounts: $0.value) }
            .sorted { a, b in a.name == "Default" || (b.name != "Default" && a.name.localizedStandardCompare(b.name) == .orderedAscending) }
    }

    private let usernameWidth: CGFloat = 125
    private let aliasWidth: CGFloat = 120
    private let ramWidth: CGFloat = 72
    private let fpsWidth: CGFloat = 44
    private let gfxWidth: CGFloat = 36

    var body: some View {
        let groups = Self.grouped(store.accounts)
        let flat = groups.flatMap(\.accounts)

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !hideUsernames { headerCell("Username").frame(width: usernameWidth) }
                headerCell("Alias").frame(width: aliasWidth)
                headerCell("RAM").frame(width: ramWidth)
                headerCell("FPS").frame(width: fpsWidth)
                headerCell("Gfx").frame(width: gfxWidth)
                headerCell("Description").frame(maxWidth: .infinity)
            }
            .frame(height: 22)
            .background(theme.header)
            .foregroundStyle(theme.headerText)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { g in
                        Text(g.name)
                            .font(.system(size: 11))
                            .foregroundStyle(theme.accent)
                            .padding(.leading, 12).padding(.top, 3)
                            .frame(height: 18)
                        ForEach(g.accounts) { a in row(a, flat: flat) }
                    }
                }
                .padding(.bottom, 4)
            }
            .overlay {
                if store.accounts.isEmpty {
                    Text("No accounts yet.\nUse Add Account to sign in or import cookies.")
                        .multilineTextAlignment(.center).opacity(0.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { selection = [] }
        }
        .background(theme.list)
        .overlay(Rectangle().stroke(theme.border, lineWidth: 1))
    }

    private func headerCell(_ title: String) -> some View {
        Text(title)
            .padding(.leading, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) { Rectangle().fill(theme.headerText.opacity(0.15)).frame(width: 1) }
    }

    private func row(_ a: Account, flat: [Account]) -> some View {
        let selected = selection.contains(a.id)
        return HStack(spacing: 0) {
            if !hideUsernames { cell(a.username).frame(width: usernameWidth) }
            cell(a.alias.isEmpty && hideUsernames ? "—" : a.alias).frame(width: aliasWidth)
            ramCell(a).frame(width: ramWidth)
            cell(a.fpsCap.map(String.init) ?? "").frame(width: fpsWidth)
                .help(a.fpsCap.map { "Max FPS: \($0)" } ?? "Roblox's normal frame rate")
            cell(a.lowGraphics ? "Low" : "").frame(width: gfxWidth)
                .help(a.lowGraphics ? "Launches at graphics quality 1" : "Roblox's normal graphics setting")
            cell(a.description.replacingOccurrences(of: "\n", with: " ")).frame(maxWidth: .infinity)
        }
        .frame(height: 20)
        .foregroundStyle(a.valid ? theme.text : Color.red.opacity(0.85))
        .background(selected ? theme.accent : Color.clear)
        .contentShape(Rectangle())
        .help(hideUsernames
              ? (a.valid ? "" : "Session expired — re-add this account")
              : (a.valid ? "\(a.username) (\(a.displayName))" : "\(a.username): session expired — re-add this account"))
        .onTapGesture { click(a, flat: flat) }
        .contextMenu {
            // Acts on the whole selection when right-clicking a selected row, otherwise just this one.
            let targets: Set<Account.ID> = selection.contains(a.id) ? selection : [a.id]
            let suffix = targets.count > 1 ? " (\(targets.count) accounts)" : ""
            Button("Set RAM Limit…" + suffix) { selection = targets; store.promptRamLimit(for: targets) }
            Button("Set Max FPS…" + suffix) { selection = targets; store.promptFpsCap(for: targets) }
            Toggle("Low Graphics" + suffix, isOn: Binding(
                get: { store.accounts.contains { targets.contains($0.id) } && store.accounts.allSatisfy { !targets.contains($0.id) || $0.lowGraphics } },
                set: { _ in selection = targets; store.toggleLowGraphics(for: targets) }))
            Divider()
            Button("Open Browser") { AccountBrowser.open(a) }
            Button("Copy Username") { copy(a.username) }
            Button("Copy Cookie") { copy(a.cookie) }
        }
    }

    private func cell(_ s: String) -> some View {
        Text(s).lineLimit(1).truncationMode(.tail)
            .padding(.leading, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Live memory of this account's Roblox (red when over its limit); its limit, dimmed, when not running.
    @ViewBuilder
    private func ramCell(_ a: Account) -> some View {
        if let bytes = store.ramUsage[a.id] {
            let over = store.overLimit.contains(a.id)
            cell("\(bytes / 1_048_576) MB")
                .foregroundStyle(over ? Color.red : theme.text)
                .fontWeight(over ? .bold : .regular)
                .help(a.effectiveRamLimitMB.map { "Limit: \($0) MB" } ?? "No RAM limit")
        } else if let limit = a.effectiveRamLimitMB {
            cell("≤ \(limit)").opacity(0.45).help("RAM limit: \(limit) MB (not running)")
        } else {
            cell("")
        }
    }

    private func click(_ a: Account, flat: [Account]) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if selection.contains(a.id) { selection.remove(a.id) } else { selection.insert(a.id) }
            anchor = a.id
        } else if mods.contains(.shift), let anchor,
                  let i = flat.firstIndex(where: { $0.id == anchor }),
                  let j = flat.firstIndex(where: { $0.id == a.id }) {
            selection = Set(flat[min(i, j)...max(i, j)].map(\.id))
        } else {
            selection = [a.id]
            anchor = a.id
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - Theme editor

struct ThemeEditor: View {
    @EnvironmentObject var theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Edit Theme").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(Theme.defaults, id: \.key) { d in
                    GridRow {
                        Text(d.label)
                        ColorPicker("", selection: theme.binding(d.key), supportsOpacity: false).labelsHidden()
                    }
                }
            }
            Button("Reset to Default") { theme.reset() }
        }
        .padding(14)
        .frame(width: 220)
    }
}
