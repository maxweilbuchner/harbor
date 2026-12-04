import AppKit
import HarborKit
import WebKit

// Answers one Microsoft sign-in request from a bottle (issue #97; the logic is HarborKit's `MicrosoftSignIn`).
// The stand-in for Windows' account broker starts it with the bottle's WINEPREFIX, writes one line to its
// standard input and reads one line back:
//   mode=silent&client_id=…&scope=…          →  status=0&user_name=…&account_id=…&token=…
//   mode=interactive&client_id=…&scope=…&hint=…   (shows the sign-in window)
//   mode=account                              →  status=0&user_name=…&account_id=…   who is signed in
//   mode=sign-out
// `status` is Windows' WebTokenRequestStatus (0 success, 1 cancelled, 3 the user has to sign in, 5 error).
// It prints nothing else, and nothing at all to standard error: a token or an address must not end in a log.

@MainActor func finish(_ reply: MicrosoftSignIn.Reply) -> Never {
    FileHandle.standardOutput.write(Data((reply.form + "\n").utf8))
    exit(0)
}

/// Microsoft's sign-in page in a window. Nothing of it is kept: the page's cookies are gone with the window,
/// and what stays signed in is the refresh token in the Keychain.
@MainActor final class SignInWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var web: WKWebView!
    private let spinner = NSProgressIndicator()
    private var ended: CheckedContinuation<URL?, Never>?

    /// Shows the page at `start` and returns the address the sign-in ended on, or nil once the window is closed.
    func present(_ start: URL) async -> URL? {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        web.navigationDelegate = self
        // Microsoft's page stays blank for a browser it doesn't know.
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        window = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = MicrosoftSignIn.windowTitle
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.delegate = self
        spinner.style = .spinning
        spinner.translatesAutoresizingMaskIntoConstraints = false
        web.addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: web.centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: web.centerYAnchor)])
        spinner.startAnimation(nil)
        window.center()
        window.makeKeyAndOrderFront(nil)
        // In front of the Windows program that asked: the user clicked "Sign in" there a moment ago.
        NSApp.activate(ignoringOtherApps: true)
        web.load(URLRequest(url: start))
        return await withCheckedContinuation { ended = $0 }
    }

    private func end(_ address: URL?) {
        guard let ended else { return }
        self.ended = nil
        window.orderOut(nil)
        ended.resume(returning: address)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let address = action.request.url else { return .allow }
        if MicrosoftSignIn.isRedirect(address) {
            end(address)
            return .cancel
        }
        // A link that asks for a window of its own (the privacy statement): in the user's browser.
        if action.targetFrame == nil {
            NSWorkspace.shared.open(address)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // Not after the sign-in's last address, which is stopped on purpose.
        guard ended != nil else { return }
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        let message = MicrosoftSignIn.pageFailed(error.localizedDescription)
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        web.loadHTMLString("<meta name=\"color-scheme\" content=\"light dark\"><body style=\"font: -apple-system-body; margin: 3em; text-align: center\">\(message)</body>", baseURL: nil)
    }

    func windowWillClose(_ notification: Notification) {
        end(nil)
    }
}

guard let line = readLine(), let request = MicrosoftSignIn.Request(form: line),
      let prefix = ProcessInfo.processInfo.environment["WINEPREFIX"], !prefix.isEmpty else {
    finish(MicrosoftSignIn.Reply(status: .providerError))
}
let signIn = MicrosoftSignIn(store: .keychain, key: SignInStore.key(prefix: URL(filePath: prefix)))

if request.mode == .interactive {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    // The Edit menu's commands, so that ⌘V and ⌘C work in the page's fields.
    let titles = MicrosoftSignIn.menuTitles
    let edit = NSMenu(title: titles.edit)
    edit.addItem(withTitle: titles.cut, action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: titles.copy, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: titles.paste, action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: titles.selectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    // Closing the window is the way out; ⌘Q does the same.
    let application = NSMenu()
    application.addItem(withTitle: titles.close, action: #selector(NSWindow.performClose(_:)), keyEquivalent: "q")
    let menu = NSMenu()
    for submenu in [application, edit] {
        let item = NSMenuItem()
        item.submenu = submenu
        menu.addItem(item)
    }
    app.mainMenu = menu
    let window = SignInWindow()
    Task { @MainActor in finish(await signIn.answer(request) { await window.present($0) }) }
    app.run()
} else {
    Task { @MainActor in finish(await signIn.answer(request) { _ in nil }) }
    dispatchMain()
}
