import AppKit
import PeluCore
import SwiftUI
import WebKit

/// Settings section for Pelu's own cursor.com sign-in (`CursorWebSession`).
/// Cursor 3.x encrypts its token with its own Keychain key, so on those Macs
/// this is the only way to read Cursor and Grok Bot usage.
struct CursorAccountSection: View {
    @State private var signedIn = CursorWebSession.isSignedIn
    @State private var expiresAt = CursorWebSession.expiresAt()

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(signedIn ? "已在 Pelu 登入 Cursor" : "尚未在 Pelu 登入 Cursor")
                    if signedIn, let expiresAt {
                        Text("登入有效至 \(expiresAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(expiresAt < Date() ? .red : .secondary)
                    }
                }
                Spacer()
                if signedIn {
                    Button("登出") { CursorWebSession.delete() }
                }
                Button(signedIn ? "重新登入" : "登入 Cursor") { CursorSignInWindow.shared.show() }
            }
        } header: {
            Text("Cursor 與 Grok Bot")
        } footer: {
            Text("登入後才能讀取 Cursor 與 Grok Bot 用量。")
                .font(.caption)
        }
        .onReceive(NotificationCenter.default.publisher(for: CursorWebSession.didChange).receive(on: RunLoop.main)) { _ in
            signedIn = CursorWebSession.isSignedIn
            expiresAt = CursorWebSession.expiresAt()
        }
    }
}

/// A plain cursor.com sign-in page in a throwaway web view. As soon as
/// cursor.com sets its session cookie, Pelu keeps that cookie and closes the
/// window. The web view's own data store is discarded with the window.
@MainActor
final class CursorSignInWindow: NSObject, NSWindowDelegate, WKNavigationDelegate {
    static let shared = CursorSignInWindow()
    private static let startURL = URL(string: "https://cursor.com/dashboard")!

    private var window: NSWindow?
    private var webView: WKWebView?
    private var cookiePoll: Timer?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 720), configuration: config)
        webView.navigationDelegate = self

        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "登入 Cursor"
        window.contentView = webView
        window.isReleasedWhenClosed = false
        // Settings floats; this has to sit above it.
        window.level = .floating
        window.delegate = self
        window.center()
        self.window = window
        self.webView = webView

        webView.load(URLRequest(url: Self.startURL))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Some sign-in steps set the cookie from script without a navigation.
        cookiePoll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.captureSession() }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await captureSession() }
    }

    private func captureSession() async {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
        let cookies = await store.allCookies()
        guard let cookie = cookies.first(where: {
            $0.name == CursorWebSession.cookieName
                && ($0.domain == "cursor.com" || $0.domain.hasSuffix(".cursor.com"))
        }) else { return }
        if CursorWebSession.save(cookieValue: cookie.value) {
            window?.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        cookiePoll?.invalidate()
        cookiePoll = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        window = nil
    }
}
