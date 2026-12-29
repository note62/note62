import Foundation
import WebKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The rendered view of an HTML file in the vault (docs/04, #832): the page as a browser would draw it, but inert.
/// The file is user data (it may come from anywhere), so it can neither run code nor reach the network:
///
/// - JavaScript is off (`allowsContentJavaScript = false`),
/// - a content rule list blocks every load except `data:` and the files of the vault (`note62://vault/…`),
/// - the document is served with a Content-Security-Policy that says the same (and forbids forms),
/// - the navigation delegate refuses every navigation after the first load: a click on an `http(s)` link opens the
///   default browser instead, a form is never sent, anything else is dropped.
///
/// The document is the text of the editor (not the file on disk), so unsaved changes show too. Its URL is the one of
/// the file in the vault, so relative links to images and style sheets resolve to the vault.
@MainActor
public final class HTMLRenderer: NSObject {
    /// The protections of the page. All of them are on in the app; a test switches them off one by one to show that
    /// each one holds on its own (and that the test can see a load when nothing stops it).
    struct Protections: OptionSet {
        let rawValue: Int
        static let noScript = Protections(rawValue: 1)
        static let ruleList = Protections(rawValue: 2)
        static let policy = Protections(rawValue: 4)
        static let navigation = Protections(rawValue: 8)
        static let all: Protections = [.noScript, .ruleList, .policy, .navigation]
    }

    public let webView: WKWebView
    /// Opens a link to the web (`http`, `https`) outside the app. The default hands it to the default browser.
    public var openExternally: @MainActor (URL) -> Void = { url in
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    private let protections: Protections
    private let handler: RenderSchemeHandler
    private var documentURL: URL?
    private var loadedHTML: String?
    private var pending: Task<Void, Never>?
    private var ruleList: WKContentRuleList?
    private var ruleListTask: Task<Void, Never>?
    /// The load of the document that the app asked for and the delegate has not seen yet.
    private var expectedLoads = 0
    /// How long a change of the text waits for the next one before the page is drawn again.
    static let debounce: Duration = .milliseconds(250)

    /// Decrypts a protected file the page asks for, as in the preview of a note.
    public var protectedResourceLoader: ProtectedResourceLoader? {
        get { handler.protectedResourceLoader }
        set { handler.protectedResourceLoader = newValue }
    }

    public convenience init(vaultRoot: URL?) {
        self.init(vaultRoot: vaultRoot, protections: .all)
    }

    init(vaultRoot: URL?, protections: Protections) {
        self.protections = protections
        handler = RenderSchemeHandler(vaultRoot: vaultRoot)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: PreviewSchemeHandler.scheme)
        configuration.websiteDataStore = .nonPersistent()
        if protections.contains(.noScript) {
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        }
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if protections.contains(.ruleList) {
            ruleListTask = Task { [weak self] in
                let list = try? await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "note62.html-render", encodedContentRuleList: Self.contentRules)
                guard let self, let list else { return }
                self.ruleList = list
                self.webView.configuration.userContentController.add(list)
            }
        }
    }

    /// Draws `html`, the text of the file at the vault path `path`. A change that follows quickly is waited for.
    public func render(html: String, path: String, immediately: Bool = false) {
        // A change that was waiting for its turn is outdated now, also when the text came back to what is shown.
        pending?.cancel()
        guard html != loadedHTML || documentURL != Self.documentURL(for: path) else { return }
        let wait = loadedHTML == nil || immediately ? Duration.zero : Self.debounce
        pending = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self else { return }
            // The rules must be in place before the first byte of the page is asked for.
            await self.ruleListTask?.value
            guard !Task.isCancelled else { return }
            self.load(html: html, path: path)
        }
    }

    /// What was decrypted for the page is not available any more (the vault was locked) or became available: the
    /// next `render` draws the page again, also with the same text.
    public func discardProtectedResources() {
        loadedHTML = nil
    }

    /// Waits until the page that was asked for is loaded (for tests).
    func waitUntilLoaded() async {
        await pending?.value
        while webView.isLoading { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func load(html: String, path: String) {
        guard let url = Self.documentURL(for: path) else { return }
        loadedHTML = html
        documentURL = url
        handler.document = .init(url: url, body: Data(html.utf8), appliesPolicy: protections.contains(.policy))
        expectedLoads += 1
        webView.load(URLRequest(url: url))
    }

    // MARK: Rules

    /// The URL of a file of the vault as the page sees it: `note62://vault/<path>`.
    nonisolated static func documentURL(for path: String) -> URL? {
        var components = URLComponents()
        components.scheme = PreviewSchemeHandler.scheme
        components.host = "vault"
        components.path = "/" + path.split(separator: "/").joined(separator: "/")
        return components.url
    }

    /// Block everything, then let `data:` and the vault through again (the later rule wins).
    nonisolated static let contentRules = """
        [
          {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
          {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
          {"trigger": {"url-filter": "^note62://vault/"}, "action": {"type": "ignore-previous-rules"}}
        ]
        """

    /// The policy of the page (CSP): data and files of the vault only, no script, no forms, no frames, no base.
    nonisolated static let contentSecurityPolicy = [
        "default-src 'none'",
        "img-src note62://vault data:",
        "style-src note62://vault data: 'unsafe-inline'",
        "font-src note62://vault data:",
        "media-src note62://vault data:",
        "script-src 'none'",
        "frame-src 'none'",
        "object-src 'none'",
        "connect-src 'none'",
        "form-action 'none'",
        "base-uri 'none'",
    ].joined(separator: "; ")
}

// MARK: Navigation

extension HTMLRenderer {
    /// What the page may do when it is asked to go somewhere.
    enum NavigationDecision: Equatable {
        case allow
        case cancel
        case openExternally(URL)
    }

    /// The decision for one navigation. Only the load of the document itself (that the app started) and a jump to
    /// an anchor of it pass; a link to the web goes to the browser; everything else (forms, redirects, links to
    /// other schemes, frames) is dropped.
    nonisolated static func decide(
        url: URL?, isLinkClick: Bool, isMainFrame: Bool, documentURL: URL?, isExpectedLoad: Bool
    ) -> NavigationDecision {
        guard let url else { return .cancel }
        if isMainFrame, isExpectedLoad, url == documentURL { return .allow }
        if isLinkClick, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return .openExternally(url)
        }
        // an anchor inside the document
        let sameDocument = documentURL.map { Self.withoutFragment(url) == Self.withoutFragment($0) } ?? false
        if isMainFrame, isLinkClick, url.fragment != nil, sameDocument {
            return .allow
        }
        return .cancel
    }

    private nonisolated static func withoutFragment(_ url: URL) -> URL? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url
    }
}

extension HTMLRenderer: WKNavigationDelegate, WKUIDelegate {
    public func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let isMain = navigationAction.targetFrame?.isMainFrame ?? false
        let isExpected = expectedLoads > 0 && navigationAction.navigationType == .other
        let decision = Self.decide(
            url: navigationAction.request.url, isLinkClick: navigationAction.navigationType == .linkActivated,
            isMainFrame: isMain, documentURL: documentURL, isExpectedLoad: isExpected)
        guard protections.contains(.navigation) else {
            decisionHandler(.allow)
            return
        }
        switch decision {
        case .allow:
            if isExpected { expectedLoads -= 1 }
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openExternally(let url):
            openExternally(url)
            decisionHandler(.cancel)
        }
    }

    /// A page that asks for a new window (`target="_blank"`, `window.open`) gets none.
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        let isWeb = scheme == "http" || scheme == "https"
        if navigationAction.navigationType == .linkActivated, isWeb, let url = navigationAction.request.url {
            openExternally(url)
        }
        return nil
    }
}

// MARK: Scheme handler

/// Serves the document itself (the text of the editor, with the policy of the page as a header) and the files of
/// the vault (through the handler of the preview: hidden files and paths outside the vault are refused there).
@MainActor
private final class RenderSchemeHandler: NSObject, WKURLSchemeHandler {
    private let vault: PreviewSchemeHandler
    struct Document {
        var url: URL
        var body: Data
        var appliesPolicy: Bool
    }

    var document: Document?

    var protectedResourceLoader: ProtectedResourceLoader? {
        get { vault.protectedResourceLoader }
        set { vault.protectedResourceLoader = newValue }
    }

    init(vaultRoot: URL?) {
        // The folder of the app files is empty: nothing of `note62://app/…` is ever served.
        vault = PreviewSchemeHandler(
            appRoot: FileManager.default.temporaryDirectory.appendingPathComponent("note62-no-app"),
            vaultRoot: vaultRoot)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        if let document, url == document.url {
            var headers = [
                "Content-Type": "text/html; charset=utf-8", "Content-Length": String(document.body.count),
                "Cache-Control": "no-store",
            ]
            if document.appliesPolicy { headers["Content-Security-Policy"] = HTMLRenderer.contentSecurityPolicy }
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
            else {
                urlSchemeTask.didFailWithError(URLError(.badServerResponse))
                return
            }
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(document.body)
            urlSchemeTask.didFinish()
            return
        }
        guard url.host == "vault" else {
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        vault.webView(webView, start: urlSchemeTask)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        vault.webView(webView, stop: urlSchemeTask)
    }
}
