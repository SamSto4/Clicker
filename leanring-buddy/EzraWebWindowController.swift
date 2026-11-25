//
//  EzraWebWindowController.swift
//  leanring-buddy
//
//  The Ezra window (the interface merge, option A, 25 Nov 2026): one ordinary Mac window inside
//  Clicker that shows Ezra's own pages (home, agents, tasks, lessons) from `ezra ui` on this Mac.
//  The notch stays for quick things; this window is for the details. Sam asked for it not to be
//  crowded, so there is exactly one way in (the agents tab) and the window holds nothing but the
//  pages themselves.
//
//  The pages are Ezra's web UI, so whatever Ezra's UI gains (the agent map, image upload, memory)
//  shows here without changes in this app. Only Ezra's own address is shown in the window; any
//  other link opens in the default browser, and nothing else is ever loaded here.
//

import AppKit
import WebKit

@MainActor
final class EzraWebWindowController: NSObject, WKNavigationDelegate, NSWindowDelegate {
    static let shared = EzraWebWindowController()

    private static let defaultWindowSize = NSSize(width: 1180, height: 780)
    private static let minimumWindowSize = NSSize(width: 760, height: 520)

    private var window: NSWindow?
    private var webView: WKWebView?

    /// Opens the window (or brings it forward) on one of Ezra's pages, such as "home", "agents" or
    /// "task/task_123". The route is kept to the characters Ezra's routes use.
    func open(route: String = "home") {
        let safeRoute = String(route.unicodeScalars.filter {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-/")).contains($0)
        }.map(Character.init))
        guard let pageURL = URL(string: "\(EzraAgentsAddress.defaultBaseURL.absoluteString)/#/\(safeRoute)") else { return }

        let webView = existingOrNewWebView()
        if webView.url?.absoluteString != pageURL.absoluteString {
            webView.load(URLRequest(url: pageURL))
        }
        let window = existingOrNewWindow(showing: webView)
        // A menu bar app is never the active app on its own, so the window would open behind
        // whatever Sam is using without this.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Building

    private func existingOrNewWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        // Nothing the pages store (such as the UI's own settings) needs to outlive the app, and
        // nothing from a browser profile is shared with them.
        configuration.websiteDataStore = .nonPersistent()
        let newWebView = WKWebView(frame: .zero, configuration: configuration)
        newWebView.navigationDelegate = self
        newWebView.setValue(false, forKey: "drawsBackground")
        webView = newWebView
        return newWebView
    }

    private func existingOrNewWindow(showing webView: WKWebView) -> NSWindow {
        if let window { return window }
        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Ezra"
        // The pages draw their own dark header, so the title bar stays out of the way.
        newWindow.titlebarAppearsTransparent = true
        newWindow.titleVisibility = .hidden
        newWindow.appearance = NSAppearance(named: .darkAqua)
        newWindow.backgroundColor = NSColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1)
        newWindow.minSize = Self.minimumWindowSize
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.contentView = webView
        newWindow.setFrameAutosaveName("EzraWebWindow")
        if !newWindow.setFrameUsingName("EzraWebWindow") {
            newWindow.center()
        }
        window = newWindow
        return newWindow
    }

    // MARK: - WKNavigationDelegate

    /// Only Ezra's own pages load in this window. Any other link (an outside page a task mentions)
    /// opens in the default browser instead.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let destinationURL = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if Self.isEzraPage(destinationURL) || destinationURL.scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if destinationURL.scheme == "http" || destinationURL.scheme == "https" {
            NSWorkspace.shared.open(destinationURL)
        }
        decisionHandler(.cancel)
    }

    /// When Ezra is not running the page can't load: a short, plain page says how to start it,
    /// instead of an empty window.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webView.loadHTMLString(Self.agentsOffPageHTML, baseURL: nil)
    }

    static func isEzraPage(_ url: URL) -> Bool {
        let ezraBaseURL = EzraAgentsAddress.defaultBaseURL
        return url.scheme == ezraBaseURL.scheme && url.host == ezraBaseURL.host && url.port == ezraBaseURL.port
    }

    private static let agentsOffPageHTML = """
    <html><body style="margin:0;height:100vh;display:flex;align-items:center;justify-content:center;\
    background:#0b0d12;color:#adb5b2;font:15px -apple-system,system-ui,sans-serif;text-align:center">
    <div><div style="color:#ecEEed;font-size:20px;margin-bottom:8px">Ezra isn't running</div>
    Start it with <code style="color:#7eb0ff">ezra ui</code> in the Ezra folder, then open this window again.</div>
    </body></html>
    """
}
