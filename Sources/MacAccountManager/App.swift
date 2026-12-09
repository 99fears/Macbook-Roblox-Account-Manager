import AppKit
import SwiftUI

@main
struct MacAccountManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AccountStore()
    @StateObject private var theme = Theme()

    var body: some Scene {
        WindowGroup("Roblox Account Manager") {
            ContentView()
                .environmentObject(store)
                .environmentObject(theme)
                .frame(minWidth: 680, minHeight: 400)
        }
        .defaultSize(width: 790, height: 420)

        Settings {
            SettingsView().preferredColorScheme(.dark)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["RAM_DEMO"] == nil {
            UpdaterGuard.restore()
            LaunchSettings.restoreBase()
        }
    }
}
