import Foundation
import WebKit

@MainActor
protocol PreviewControllerDelegate: AnyObject {
    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int)
    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String)
    func preview(_ preview: PreviewController, openURL url: URL)
    func preview(_ preview: PreviewController, editLine line: Int)
}

/// Owns the WKWebView, the `note62://` handler and the message channel to the Web bundle.
@MainActor
final class PreviewController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let updateDelay: TimeInterval = 0.150

    let webView: WKWebView
    let schemeHandler: NoteSchemeHandler
    let index: VaultIndex
    weak var delegate: PreviewControllerDelegate?

    /// Everything the page reported (errors, CSP violations, render timings), for tests and the benchmark.
    private(set) var consoleErrors: [String] = []
    private(set) var lastDiagramStats: [String: Any] = [:]
    private(set) var isReady = false
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var loadStarted = Date()
    private(set) var readyAfter: TimeInterval = 0
    var onRendered: (([String: Any]) -> Void)?

    /// Revision of the text in the editor and the note it belongs to. Every edit bumps it; a click in
    /// a preview that was rendered from an older revision (or another note) refers to stale line
    /// numbers and is dropped.
    private(set) var documentRevision = 0
    private(set) var documentNote = ""
    private var pendingText: String?
    private var pendingNote = ""
    private var pendingRevision = 0
    private var debounce: DispatchWorkItem?
    private var updating = false
    private var callCounter = 0
    private var resultWaiters: [Int: CheckedContinuation<Any?, Error>] = [:]

    init(appRoot: URL, vaultRoot: URL) {
        schemeHandler = NoteSchemeHandler(appRoot: appRoot, vaultRoot: vaultRoot)
        index = VaultIndex(root: vaultRoot)

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: NoteSchemeHandler.scheme)
        let proxy = WeakScriptHandler()
        config.userContentController.add(proxy, name: "note62")
        // forward page errors and CSP violations so tests can see them
        let script = """
        (function () {
          const post = (o) => window.webkit.messageHandlers.note62.postMessage(o);
          window.addEventListener('error', (e) => post({type: 'console', text: 'error: ' + e.message + ' @' + (e.filename || '') + ':' + e.lineno}));
          window.addEventListener('unhandledrejection', (e) => post({type: 'console', text: 'rejection: ' + (e.reason && e.reason.message || e.reason)}));
          document.addEventListener('securitypolicyviolation', (e) => post({type: 'console', text: 'csp: ' + e.violatedDirective + ' ' + e.blockedURI}));
          const oe = console.error;
          console.error = function () { post({type: 'console', text: 'console.error: ' + Array.from(arguments).join(' ')}); oe.apply(console, arguments); };
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: config)
        if #available(macOS 13.3, iOS 16.4, *) { webView.isInspectable = true }
        super.init()
        proxy.target = self
        webView.navigationDelegate = self
    }

    // MARK: loading

    func load() {
        loadStarted = Date()
        webView.load(URLRequest(url: URL(string: "note62://app/index.html")!))
    }

    func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    // MARK: updating

    /// Debounced update used while typing (150 ms after the last edit, docs/04).
    func scheduleUpdate(text: String, notePath: String) {
        documentRevision += 1
        documentNote = notePath
        pendingText = text
        pendingNote = notePath
        pendingRevision = documentRevision
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.updateDelay, execute: work)
    }

    private func flush() {
        guard !updating, let text = pendingText else { return }
        pendingText = nil
        updating = true
        let note = pendingNote
        let revision = pendingRevision
        Task { @MainActor in
            _ = try? await self.update(text: text, notePath: note, revision: revision)
            self.updating = false
            if self.pendingText != nil { self.flush() } // typed more while rendering
        }
    }

    /// Renders immediately. Returns the timings measured in JS plus the Swift side.
    @discardableResult
    func update(text: String, notePath: String, revision: Int? = nil) async throws -> [String: Any] {
        await waitUntilReady()
        let rev: Int
        if let revision {
            rev = revision
        } else { // immediate update outside the editor flow (tests, benchmark): this text is the document
            documentRevision += 1
            documentNote = notePath
            rev = documentRevision
        }
        let t0 = Date()
        let env = index.environment(for: notePath, text: text)
        let t1 = Date()
        let payload: [String: Any] = [
            "text": text,
            "notePath": notePath,
            "rev": rev,
            "links": env.links,
            "noteLinks": env.noteLinks,
            "notes": env.notes,
            "labels": Labels.dictionary(),
            "today": TaskEditing.todayString(),
        ]
        let result = try await callAsync("return await window.note62.update(payload)", arguments: ["payload": payload])
        let t2 = Date()
        var timings = result as? [String: Any] ?? [:]
        timings["swiftEnvMs"] = t1.timeIntervalSince(t0) * 1000
        timings["swiftRoundTripMs"] = t2.timeIntervalSince(t1) * 1000
        timings["endToEndMs"] = t2.timeIntervalSince(t0) * 1000
        return timings
    }

    func scroll(toLine line: Double) {
        guard line.isFinite, line >= 0 else { return }
        webView.evaluateJavaScript("window.note62 && window.note62.scrollToLine(\(line))", completionHandler: nil)
    }

    /// Waits until no diagram is rendering (at most `timeout` seconds, so a throttled page cannot hang a test).
    func whenDiagramsIdle(timeout: Double = 20) async {
        _ = try? await callAsync("await Promise.race([window.note62.whenIdle(), new Promise((r) => setTimeout(r, \(Int(timeout * 1000))))]); return true")
    }

    func evaluate(_ js: String) async throws -> Any? {
        try await callAsync(js)
    }

    /// Runs an async JS function body and returns its result. Implemented with evaluateJavaScript plus a
    /// result message: every `callAsyncJavaScript` overload is an extension from the Swift WebKit overlay
    /// (libswiftWebKit), which iOS 17/18 runtimes do not have when building with the Xcode 27 SDK.
    func callAsync(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        callCounter += 1
        let id = callCounter
        var prelude = ""
        for (name, value) in arguments {
            let data = try JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed])
            // a JS object literal would turn a key "__proto__" into the prototype; JSON.parse keeps it an own key
            let literal = try JSONSerialization.data(withJSONObject: [String(decoding: data, as: UTF8.self)], options: [])
            var quoted = String(decoding: literal, as: UTF8.self)
            quoted.removeFirst()
            quoted.removeLast() // the JSON text as one string literal
            prelude += "const \(name) = JSON.parse(\(quoted))[0];\n"
        }
        let script = """
        (async () => {
          const post = (o) => window.webkit.messageHandlers.note62.postMessage(o);
          try {
            \(prelude)
            const value = await (async () => { \(body) })();
            post({type: 'result', id: \(id), value: value === undefined ? null : value});
          } catch (e) {
            post({type: 'result', id: \(id), error: String((e && e.message) || e)});
          }
        })();
        undefined;
        """
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Any?, Error>) in
            resultWaiters[id] = c
            webView.evaluateJavaScript(script) { _, error in
                if let error, let w = self.resultWaiters.removeValue(forKey: id) { w.resume(throwing: error) }
            }
        }
    }

    // MARK: messages

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the preview page itself may talk to Swift; a frame (e.g. an embedded vault file) may not.
        guard message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            readyAfter = Date().timeIntervalSince(loadStarted)
            let waiters = readyWaiters
            readyWaiters = []
            waiters.forEach { $0.resume() }
        case "result":
            if let id = body["id"] as? Int, let w = resultWaiters.removeValue(forKey: id) {
                if let e = body["error"] as? String {
                    w.resume(throwing: NSError(domain: "preview.js", code: 1, userInfo: [NSLocalizedDescriptionKey: e]))
                } else {
                    w.resume(returning: body["value"] is NSNull ? nil : body["value"])
                }
            }
        case "console":
            consoleErrors.append(body["text"] as? String ?? "?")
            if ProcessInfo.processInfo.environment["PREVIEW_VERBOSE"] != nil { NSLog("page: %@", "\(body["text"] ?? "?")") }
        case "rendered":
            onRendered?(body["timings"] as? [String: Any] ?? [:])
        case "diagramsDone":
            lastDiagramStats = body["stats"] as? [String: Any] ?? [:]
        case "toggleTask":
            if isCurrent(body), let line = body["line"] as? Int, line >= 0 { delegate?.preview(self, toggleTaskAtLine: line) }
        case "openNote":
            delegate?.preview(self, openNote: body["path"] as? String, target: body["target"] as? String ?? "", fragment: body["fragment"] as? String ?? "")
        case "openURL":
            // raw HTML in a note can forge this message: only plain web and mail links are opened
            if let s = body["url"] as? String, let url = URL(string: s), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                delegate?.preview(self, openURL: url)
            }
        case "editLine":
            if isCurrent(body), let line = body["line"] as? Int, line >= 0 { delegate?.preview(self, editLine: line) }
        default:
            break
        }
    }

    /// The page never navigates away: links are handled through messages. Allowed are the initial load
    /// of the app page, jumps to a fragment inside it (headings, table of contents, footnotes) and
    /// navigation inside sub-frames (PDF viewer).
    static func allowsNavigation(to url: URL?, current: URL?, isMainFrame: Bool) -> Bool {
        if !isMainFrame { return true }
        guard let url else { return false }
        func bare(_ u: URL) -> String {
            var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
            c?.fragment = nil
            return c?.string ?? u.absoluteString
        }
        if bare(url) == "note62://app/index.html" {
            // first load (no current page yet) or a fragment of the current page; a reload of the same page is fine too
            return current == nil || bare(current!) == bare(url)
        }
        return false
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let ok = Self.allowsNavigation(to: navigationAction.request.url, current: webView.url, isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true)
        decisionHandler(ok ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("navigation failed: %@", "\(error)")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        NSLog("navigation failed: %@", "\(error)")
    }

    /// A line-bound message is valid only for the revision and note the editor holds right now.
    private func isCurrent(_ body: [String: Any]) -> Bool {
        (body["rev"] as? Int) == documentRevision && (body["note"] as? String) == documentNote
    }

    func clearConsole() { consoleErrors.removeAll() }
}

/// WKUserContentController retains its handlers; this avoids a retain cycle.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
