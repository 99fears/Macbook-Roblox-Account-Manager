import AppKit
import SwiftUI
import WebKit

/// Watches the sign-in web view for Roblox's login cookie.
///
/// WebKit's "cookies changed" callback is unreliable for private (non-persistent) sessions,
/// so this checks on that callback, after every page load, and once a second as a fallback.
@MainActor
final class LoginController: NSObject, ObservableObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    weak var webView: WKWebView?
    var onCookie: ((String) -> Void)?
    private var lastCookie: String?   // report each login once; a failed add can be retried manually
    private var timer: Timer?

    func attach(_ web: WKWebView) {
        webView = web
        web.navigationDelegate = self
        web.configuration.websiteDataStore.httpCookieStore.add(self)
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        webView?.configuration.websiteDataStore.httpCookieStore.remove(self)
    }

    /// Looks for the login cookie. `force` re-reports a cookie that was already tried.
    func check(force: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { completion?(false); return }
        store.getAllCookies { [weak self] cookies in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let c = cookies.first(where: { $0.name == ".ROBLOSECURITY" && !$0.value.isEmpty }) else {
                    completion?(false)
                    return
                }
                if force || c.value != self.lastCookie {
                    self.lastCookie = c.value
                    self.onCookie?(c.value)
                }
                completion?(true)
            }
        }
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.check() }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.check() }
    }

    /// WebKit hook (WKNavigationDelegatePrivate): provide the WebCrypto master key ourselves
    /// instead of WebKit keeping one in the Keychain (which prompted after every update).
    @objc(_webCryptoMasterKeyForWebView:)
    nonisolated func webCryptoMasterKey(for webView: WKWebView) -> Data? { FileStore.webCryptoKey() }
}

/// Navigation delegate for the account browser windows; only supplies the WebCrypto key.
final class WebCryptoKeyDelegate: NSObject, WKNavigationDelegate {
    static let shared = WebCryptoKeyDelegate()

    @objc(_webCryptoMasterKeyForWebView:)
    func webCryptoMasterKey(for webView: WKWebView) -> Data? { FileStore.webCryptoKey() }
}

/// Roblox login page in an isolated web view.
struct LoginWebView: NSViewRepresentable {
    let controller: LoginController

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = RobloxAPI.userAgent
        controller.attach(web)
        web.load(URLRequest(url: URL(string: "https://www.roblox.com/login")!))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        (nsView.navigationDelegate as? LoginController)?.stop()
    }
}

/// Opens a separate browser window already signed in as the given account.
@MainActor
enum AccountBrowser {
    private static var windows: [NSWindow] = []

    static func open(_ account: Account) {
        guard !account.cookie.isEmpty,
              let cookie = HTTPCookie(properties: [
                  .domain: ".roblox.com", .path: "/", .name: ".ROBLOSECURITY", .value: account.cookie,
                  .secure: "TRUE", .expires: Date().addingTimeInterval(60 * 60 * 24 * 30),
              ]) else {
            NSSound.beep()
            return
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760), configuration: config)
        web.customUserAgent = RobloxAPI.userAgent
        web.navigationDelegate = WebCryptoKeyDelegate.shared

        let window = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Roblox — \(account.label)"
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
            MainActor.assumeIsolated { windows.removeAll { $0 === note.object as? NSWindow } }
        }

        config.websiteDataStore.httpCookieStore.setCookie(cookie) {
            web.load(URLRequest(url: URL(string: "https://www.roblox.com/home")!))
        }
    }
}
