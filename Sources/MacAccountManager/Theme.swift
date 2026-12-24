import AppKit
import SwiftUI

/// Editable color theme (persisted in UserDefaults), modeled on the Windows version's dark theme.
final class Theme: ObservableObject {
    static let defaults: [(key: String, label: String, hex: String)] = [
        ("background", "Window", "#1F1F1F"),
        ("list", "Account List", "#1C1E26"),
        ("header", "List Header", "#F0F0F0"),
        ("headerText", "List Header Text", "#000000"),
        ("button", "Buttons", "#2D2D30"),
        ("border", "Borders", "#4A4A4E"),
        ("field", "Text Boxes", "#333337"),
        ("text", "Text", "#FFFFFF"),
        ("accent", "Selection", "#0A7FD6"),
    ]

    @Published private var colors: [String: Color] = [:]

    init() {
        for d in Theme.defaults {
            colors[d.key] = Color(hex: UserDefaults.standard.string(forKey: "theme.\(d.key)") ?? d.hex)
        }
    }

    func color(_ key: String) -> Color { colors[key] ?? .gray }

    func binding(_ key: String) -> Binding<Color> {
        Binding(get: { self.color(key) }, set: {
            self.colors[key] = $0
            UserDefaults.standard.set($0.hex, forKey: "theme.\(key)")
        })
    }

    func reset() {
        for d in Theme.defaults {
            UserDefaults.standard.removeObject(forKey: "theme.\(d.key)")
            colors[d.key] = Color(hex: d.hex)
        }
    }

    var background: Color { color("background") }
    var list: Color { color("list") }
    var header: Color { color("header") }
    var headerText: Color { color("headerText") }
    var button: Color { color("button") }
    var border: Color { color("border") }
    var field: Color { color("field") }
    var text: Color { color("text") }
    var accent: Color { color("accent") }
}

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let v = UInt64(s, radix: 16) ?? 0
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: 1)
    }

    var hex: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#000000" }
        return String(format: "#%02X%02X%02X", 
                      Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

// MARK: - Themed controls

struct ThemedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledBody(configuration: configuration) }

    private struct StyledBody: View {
        let configuration: Configuration
        @EnvironmentObject var theme: Theme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 23)
                .background(configuration.isPressed ? theme.accent : theme.button)
                .overlay(Rectangle().stroke(theme.border, lineWidth: 1))
                .foregroundStyle(theme.text.opacity(isEnabled ? 1 : 0.4))
                .contentShape(Rectangle())
        }
    }
}

struct ThemedField: View {
    let placeholder: String
    @Binding var text: String
    @EnvironmentObject var theme: Theme

    init(_ placeholder: String = "", text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(theme.text.opacity(0.35)))
            .textFieldStyle(.plain)
            .foregroundStyle(theme.text)
            .padding(.horizontal, 5)
            .frame(height: 23)
            .background(theme.field)
            .overlay(Rectangle().stroke(theme.border.opacity(0.6), lineWidth: 1))
    }
}

/// Pops up a native menu at the mouse (used for the dropdown-style buttons).
struct MenuEntry {
    var title: String
    var enabled = true
    var action: () -> Void = {}
    static let divider = MenuEntry(title: "-")
}

/// Copies text. `secret` marks it with the nspasteboard.org type that clipboard managers use to
/// skip passwords, so login cookies aren't kept in their history.
func copyToClipboard(_ s: String, secret: Bool = false) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(s, forType: .string)
    if secret { board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
}

@MainActor
func popUpMenu(_ entries: [MenuEntry]) {
    final class Target: NSObject {
        let action: () -> Void
        init(_ a: @escaping () -> Void) { action = a }
        @objc func run() { action() }
    }
    let menu = NSMenu()
    menu.autoenablesItems = false
    for e in entries {
        if e.title == "-" { menu.addItem(.separator()); continue }
        let t = Target(e.action)
        let item = NSMenuItem(title: e.title, action: #selector(Target.run), keyEquivalent: "")
        item.target = t
        item.representedObject = t   // keeps the target alive while the menu is open
        item.isEnabled = e.enabled
        menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
}

@MainActor
func promptText(_ title: String, message: String = "", initial: String = "") -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
    field.stringValue = initial
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}

@MainActor
func confirm(_ title: String, message: String = "", button: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
}
