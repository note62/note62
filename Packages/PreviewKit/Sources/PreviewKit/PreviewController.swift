import Foundation
import OSLog
import WebKit

/// What the preview reports to the app. Every method is optional (empty by default).
@MainActor
public protocol PreviewControllerDelegate: AnyObject {
    /// A task circle was clicked. The host edits the line (TasksKit) and shows the new text; the preview then updates.
    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int)
    /// A circle in a ```` ```tasks ```` block was clicked. The task is on `line` (0-based) of the note `path`; `source`
    /// is the line as the view saw it, so the host can refuse a change made on stale data.
    func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String)
    /// The button of a ```` ```view ```` block was clicked. `key` is the key of the block in
    /// ``PreviewEnvironment/viewBlocks`` (the text of the block, `PreviewTaskView.key(forBlock:)`).
    func preview(_ preview: PreviewController, openViewBlock key: String)
    /// A link to a note or an attachment was clicked. `path` is what the host's link map resolved, nil when it did not.
    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String)
    /// The source link of a task in a ```` ```tasks ```` block was clicked: show the note `path` at `line` (0-based).
    func preview(_ preview: PreviewController, openNote path: String, atLine line: Int)
    /// A web or mail link was clicked (only `http`, `https` and `mailto` ever arrive here).
    func preview(_ preview: PreviewController, openURL url: URL)
    /// A block was double-clicked: the editor should jump to this line.
    func preview(_ preview: PreviewController, editLine line: Int)
    /// The user scrolled the preview; `line` is the (fractional) source line at the top.
    func preview(_ preview: PreviewController, didScrollToLine line: Double)
}

extension PreviewControllerDelegate {
    public func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) {}
    public func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String) {}
    public func preview(_ preview: PreviewController, openViewBlock key: String) {}
    public func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) {}
    public func preview(_ preview: PreviewController, openNote path: String, atLine line: Int) {}
    public func preview(_ preview: PreviewController, openURL url: URL) {}
    public func preview(_ preview: PreviewController, editLine line: Int) {}
    public func preview(_ preview: PreviewController, didScrollToLine line: Double) {}
}

/// Timings of one update (for the benchmark and diagnostics).
public struct PreviewRenderReport: Sendable, Equatable {
    public enum Transport: Sendable, Equatable {
        /// The whole text was sent.
        case text
        /// Only the change against the text the page held.
        case patch
    }

    /// `incremental` (a few blocks), `full` (all blocks), `whole` (one piece, raw HTML is not self-contained),
    /// `none` (nothing changed).
    public var mode: String
    public var transport: Transport
    /// From the call in Swift to the result of the page, in milliseconds.
    public var totalMs: Double
    /// Time spent in the page: text to DOM (`pageMs` = prepare + render + hydrate).
    public var pageMs: Double
    public var prepareMs: Double
    public var renderMs: Double
    public var hydrateMs: Double
    public var blocks: Int
    public var elements: Int
    /// Size of the re-parsed window in characters (incremental updates).
    public var windowCharacters: Int
}

/// The result of a script run in the page. JSON values, handed from the bridge to the one awaiting task on the
/// main actor, so the value is never shared.
struct JSResult: @unchecked Sendable {
    var value: Any?
}

typealias JSContinuation = CheckedContinuation<JSResult, any Error>

/// The note preview: a `WKWebView` with the bundled page, the `note62://` scheme and the bridge to the host.
///
/// The host gives it the text of the note (`setDocument`, debounced while typing, or `renderNow`), the
/// environment (resolved links, embedded notes) and a theme, and receives clicks and scrolling through the
/// delegate. The view is `PreviewView(controller:)`. Nothing here edits files: a task click is an event,
/// the host changes the line and sends the new text.
@MainActor
public final class PreviewController {
    /// Delay after the last edit before the preview updates (docs/04).
    public static let updateDelay: Duration = .milliseconds(150)
    /// Texts shorter than this are sent whole; longer ones as a change against the text the page holds.
    static let patchThreshold = 2048
    /// The page reports scrolling shortly after a programmatic `scroll(toLine:)`; those reports are dropped.
    static let scrollEchoWindow: TimeInterval = 0.4

    public let webView: WKWebView
    public weak var delegate: (any PreviewControllerDelegate)?

    /// Links, embedded notes and labels. A change re-renders the note.
    public var environment = PreviewEnvironment() {
        didSet {
            guard environment != oldValue else { return }
            environmentVersion += 1
            if let text = lastText { setDocument(text: text, notePath: documentNote) }
        }
    }

    /// Remote images (`![](https://…)`) are off by default (docs/04). The CSP comes with the page, so a change
    /// loads the page again (with the new policy), shows the document again and keeps the scroll position.
    public var allowsRemoteImages: Bool {
        get { schemeHandler.allowsRemoteImages }
        set {
            guard newValue != schemeHandler.allowsRemoteImages else { return }
            schemeHandler.allowsRemoteImages = newValue
            reloadPage()
        }
    }

    /// Root folder of the vault whose attachments `note62://vault/…` serves.
    public var vaultRoot: URL? {
        get { schemeHandler.vaultRoot }
        set { schemeHandler.vaultRoot = newValue }
    }

    /// Source of today's date for overdue marks (`yyyy-MM-dd`, local calendar). Replaceable for tests.
    public var todayProvider: @MainActor () -> String = { PreviewController.todayString() }
    /// Source of the minute now for overdue marks (`HH:mm`): a due time that has come makes the date overdue.
    public var timeProvider: @MainActor () -> String = { PreviewController.timeString() }

    /// Revision of the text of the note: every `setDocument` bumps it. A click in a preview that was rendered from
    /// an older revision (or from another note) refers to stale line numbers and is dropped.
    public private(set) var documentRevision = 0
    public private(set) var documentNote = ""
    public private(set) var isReady = false

    /// Page errors, CSP violations and `console.error` output (newest last, capped).
    public private(set) var consoleMessages: [String] = []
    public private(set) var diagramStats: [String: Any] = [:]
    /// Time from `load` to the `ready` message of the page.
    public private(set) var loadDuration: TimeInterval = 0

    let schemeHandler: PreviewSchemeHandler
    private let bridge = PageBridge()
    private let log = Logger(subsystem: "com.note62.PreviewKit", category: "preview")
    private var loadStarted = Date()
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []

    private var lastText: String?
    private var pendingText: String?
    private var pendingNote = ""
    private var pendingRevision = 0
    private var debounce: Task<Void, Never>?
    private var isUpdating = false

    /// What the page holds: the text (UTF-16) and the revision it was rendered at.
    private var page: (units: [UInt16], revision: Int)?
    private var environmentVersion = 1
    private var sentEnvironmentVersion = 0
    /// The day and the minute the page was last given (`yyyy-MM-dd HH:mm`).
    private var sentClock = ""

    private var theme = PreviewTheme()
    private var colorScheme = PreviewColorScheme.system
    private var scrollSuppressedUntil = Date.distantPast
    private var callCounter = 0
    private var resultWaiters: [Int: JSContinuation] = [:]

    /// - Parameters:
    ///   - vaultRoot: folder of the vault (attachments); may be set later.
    ///   - appRoot: folder with the page (defaults to the bundle of this package; tests and tools may point elsewhere).
    public init(vaultRoot: URL? = nil, appRoot: URL? = nil) {
        let root =
            appRoot ?? Bundle.module.resourceURL?.appendingPathComponent("web") ?? URL(fileURLWithPath: "/nonexistent")
        schemeHandler = PreviewSchemeHandler(appRoot: root, vaultRoot: vaultRoot)

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: PreviewSchemeHandler.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(bridge, name: PageBridge.name)
        // forward page errors and CSP violations so they can be seen (and tested)
        configuration.userContentController.addUserScript(
            WKUserScript(source: PageBridge.diagnosticsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        #if DEBUG
        webView.isInspectable = true
        #endif
        bridge.controller = self
        webView.navigationDelegate = bridge
        load()
    }

    // MARK: loading

    /// Source line at the top before the page was reloaded; scrolled back to once the document is shown again.
    private var restoreLine: Double?

    private func reloadPage() {
        let wasReady = isReady
        Task { [weak self] in
            guard let self else { return }
            if wasReady { self.restoreLine = await self.firstVisibleLine() }
            self.load()
        }
    }

    private func load() {
        loadStarted = Date()
        isReady = false
        page = nil
        sentEnvironmentVersion = 0
        if let url = URL(string: PreviewSchemeHandler.pageURL) { webView.load(URLRequest(url: url)) }
    }

    /// Suspends until the page has loaded and its script has started.
    public func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    // MARK: rendering

    /// Shows this text after `updateDelay` without further calls (the editor calls this on every change).
    public func setDocument(text: String, notePath: String) {
        documentRevision += 1
        documentNote = notePath
        lastText = text
        pendingText = text
        pendingNote = notePath
        pendingRevision = documentRevision
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: Self.updateDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Renders the shown text again when the day or the minute is not the one the page was given: the overdue marks
    /// of the date chips depend on them, also in a note whose text and blocks did not change.
    public func refreshClock() {
        guard let text = lastText, sentClock != "\(todayProvider()) \(timeProvider())" else { return }
        setDocument(text: text, notePath: documentNote)
    }

    private func flush() {
        guard !isUpdating, let text = pendingText else { return }
        pendingText = nil
        isUpdating = true
        let note = pendingNote
        let revision = pendingRevision
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.perform(text: text, notePath: note, revision: revision)
            } catch {
                self.log.error("preview update failed: \(String(describing: error), privacy: .public)")
            }
            self.isUpdating = false
            if self.pendingText != nil { self.flush() }  // typed more while rendering
        }
    }

    /// Shows the text now and returns when the page has applied it.
    @discardableResult
    public func renderNow(text: String, notePath: String) async throws -> PreviewRenderReport {
        documentRevision += 1
        documentNote = notePath
        lastText = text
        pendingText = nil
        debounce?.cancel()
        return try await perform(text: text, notePath: notePath, revision: documentRevision)
    }

    /// One text on its way to the page.
    private struct Update {
        let text: String
        let units: [UInt16]
        let notePath: String
        let revision: Int
    }

    private func perform(text: String, notePath: String, revision: Int) async throws -> PreviewRenderReport {
        await waitUntilReady()
        let update = Update(text: text, units: Array(text.utf16), notePath: notePath, revision: revision)
        do {
            return try await send(update, allowPatch: true)
        } catch let error as NSError {
            guard error.domain == Self.pageErrorDomain, error.localizedDescription == "resync" else { throw error }
            // the page holds another text than we think (a failed update): start again with the whole text
            page = nil
            return try await send(update, allowPatch: false)
        }
    }

    /// The change against the text the page holds, for texts long enough that it pays off.
    private func patchPayload(for units: [UInt16]) -> [String: Any]? {
        guard units.count >= Self.patchThreshold, let page else { return nil }
        // equal texts: an empty patch keeps the transfer small
        let patch =
            TextPatch.between(old: page.units, new: units)
            ?? TextPatch(from: 0, to: 0, insert: "", baseLength: units.count)
        return patch.json(baseRevision: page.revision)
    }

    private func send(_ update: Update, allowPatch: Bool) async throws -> PreviewRenderReport {
        let started = Date()
        let today = todayProvider()
        let time = timeProvider()
        sentClock = "\(today) \(time)"
        var payload: [String: Any] = [
            "rev": update.revision, "notePath": update.notePath, "today": today, "time": time,
        ]
        let version = environmentVersion
        if version != sentEnvironmentVersion { payload["environment"] = environment.json }
        var transport = PreviewRenderReport.Transport.text
        if allowPatch, let patch = patchPayload(for: update.units) {
            payload["patch"] = patch
            transport = .patch
        } else {
            payload["text"] = update.text
        }
        let value = try await callJS("return await window.note62.update(payload)", arguments: ["payload": payload])
        let result = value as? [String: Any] ?? [:]
        page = (update.units, update.revision)
        sentEnvironmentVersion = version
        if let line = restoreLine {
            restoreLine = nil
            scroll(toLine: line)
        }
        func number(_ key: String) -> Double { (result[key] as? NSNumber)?.doubleValue ?? 0 }
        return PreviewRenderReport(
            mode: result["mode"] as? String ?? "",
            transport: transport,
            totalMs: Date().timeIntervalSince(started) * 1000,
            pageMs: number("total"),
            prepareMs: number("prepare"),
            renderMs: number("render"),
            hydrateMs: number("hydrate"),
            blocks: Int(number("blocks")),
            elements: Int(number("elements")),
            windowCharacters: Int(number("windowChars"))
        )
    }

    // MARK: scrolling

    /// Scrolls the preview so that this (fractional) source line is at the top.
    public func scroll(toLine line: Double) {
        guard line.isFinite, line >= 0, line <= Double(BridgeMessage.maxLine) else { return }
        scrollSuppressedUntil = Date().addingTimeInterval(Self.scrollEchoWindow)
        webView.evaluateJavaScript(
            String(format: "window.note62 && window.note62.scrollToLine(%.3f)", line), completionHandler: nil)
    }

    /// The (fractional) source line at the top of the preview.
    public func firstVisibleLine() async -> Double? {
        await waitUntilReady()
        return (try? await callJS("return window.note62.firstVisibleLine()") as? NSNumber)?.doubleValue
    }

    // MARK: theme

    /// Applies the app theme to the page (CSS variables `--n62-*`) and sets light or dark rendering (by default the
    /// `color-scheme` the theme CSS names, otherwise the system setting).
    public func setTheme(_ theme: PreviewTheme, colorScheme: PreviewColorScheme? = nil) {
        self.theme = theme
        self.colorScheme = colorScheme ?? theme.colorScheme ?? .system
        if isReady { applyTheme() }
    }

    private func applyTheme() {
        let variables = theme.variables
        let scheme = colorScheme.rawValue
        Task { [weak self] in
            _ = try? await self?.callJS(
                "window.note62.setThemeVariables(variables); window.note62.setTheme(scheme); return true",
                arguments: ["variables": variables, "scheme": scheme])
        }
    }

    // MARK: JavaScript

    static let pageErrorDomain = "PreviewKit.page"

    /// Runs the body of an async JS function in the page and returns its result. Implemented with
    /// `evaluateJavaScript` plus a `result` message: every `callAsyncJavaScript` overload comes from the Swift
    /// WebKit overlay (libswiftWebKit), which iOS 18 runtimes do not have when building with the Xcode 27 SDK
    /// (docs/adr/0002-nahled.md, point 9).
    func callJS(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        callCounter += 1
        let id = callCounter
        var prelude = ""
        for (name, value) in arguments {
            let data = try JSONSerialization.data(withJSONObject: [value], options: [])
            // the JSON text as one string literal, parsed in the page: a JS object literal would turn a key
            // "__proto__" into the prototype, JSON.parse keeps it an own key
            let literal = try JSONSerialization.data(
                withJSONObject: [String(bytes: data, encoding: .utf8) ?? ""], options: [])
            var quoted = String(bytes: literal, encoding: .utf8) ?? ""
            quoted.removeFirst()
            quoted.removeLast()
            prelude += "const \(name) = JSON.parse(\(quoted))[0];\n"
        }
        let script = """
            (async () => {
              const post = (o) => window.webkit.messageHandlers.\(PageBridge.name).postMessage(o);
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
        let result = try await withCheckedThrowingContinuation { (continuation: JSContinuation) in
            resultWaiters[id] = continuation
            webView.evaluateJavaScript(script) { [weak self] _, error in
                guard let error, let waiter = self?.resultWaiters.removeValue(forKey: id) else { return }
                waiter.resume(throwing: error)
            }
        }
        return result.value
    }

    // MARK: messages from the page

    func handle(_ message: BridgeMessage) {
        switch message {
        case .ready:
            pageReady()
        case .result(let id, let value, let error):
            receiveResult(id: id, value: value, error: error)
        case .console(let text):
            consoleMessages.append(text)
            if consoleMessages.count > 200 { consoleMessages.removeFirst(consoleMessages.count - 200) }
            log.error("page: \(text, privacy: .public)")
        case .rendered:
            break
        case .diagramsDone(let stats):
            diagramStats = stats
        default:
            deliverToDelegate(message)
        }
    }

    private func pageReady() {
        isReady = true
        loadDuration = Date().timeIntervalSince(loadStarted)
        let waiters = readyWaiters
        readyWaiters = []
        waiters.forEach { $0.resume() }
        if !theme.variables.isEmpty || colorScheme != .system { applyTheme() }
        // the page was reloaded: show the document again
        if let text = lastText, page == nil, pendingText == nil { setDocument(text: text, notePath: documentNote) }
    }

    private func receiveResult(id: Int, value: Any?, error: String?) {
        guard let waiter = resultWaiters.removeValue(forKey: id) else { return }
        if let error {
            let info = [NSLocalizedDescriptionKey: error]
            waiter.resume(throwing: NSError(domain: Self.pageErrorDomain, code: 1, userInfo: info))
        } else {
            waiter.resume(returning: JSResult(value: value))
        }
    }

    /// Clicks and scrolling: validated by `BridgeMessage`, line-bound ones also have to be about the current document.
    private func deliverToDelegate(_ message: BridgeMessage) {
        switch message {
        case .toggleTask(let line, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, toggleTaskAtLine: line) }
        case .toggleViewTask(let path, let line, let source, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, toggleTaskInNote: path, line: line, source: source) }
        case .openViewBlock(let key, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, openViewBlock: key) }
        case .editLine(let line, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, editLine: line) }
        case .openNote(let path, let target, let fragment):
            delegate?.preview(self, openNote: path, target: target, fragment: fragment)
        case .openNoteAtLine(let path, let line):
            delegate?.preview(self, openNote: path, atLine: line)
        case .openURL(let url):
            delegate?.preview(self, openURL: url)
        case .scrolled(let line):
            if Date() >= scrollSuppressedUntil { delegate?.preview(self, didScrollToLine: line) }
        default:
            break
        }
    }

    /// A line-bound message is valid only for the revision and note the editor holds right now.
    private func isCurrent(_ stamp: DocumentStamp) -> Bool {
        stamp.revision == documentRevision && stamp.note == documentNote
    }

    func clearConsole() { consoleMessages.removeAll() }

    func pageProcessTerminated() {
        log.error("web content process terminated, reloading the preview")
        for (_, waiter) in resultWaiters { waiter.resume(throwing: URLError(.networkConnectionLost)) }
        resultWaiters = [:]
        load()
    }

    // MARK: navigation policy

    /// The page never navigates away: links are handled through messages. Allowed are the initial load of the
    /// app page, jumps to a fragment inside it (headings, table of contents, footnotes) and navigation inside
    /// sub-frames (PDF viewer).
    nonisolated static func allowsNavigation(to url: URL?, current: URL?, isMainFrame: Bool) -> Bool {
        if !isMainFrame { return true }
        guard let url else { return false }
        func bare(_ url: URL) -> String {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            return components?.string ?? url.absoluteString
        }
        guard bare(url) == PreviewSchemeHandler.pageURL else { return false }
        // first load (no current page yet) or a fragment of the current page; a reload of the same page is fine too
        guard let current else { return true }
        return bare(current) == bare(url)
    }

    /// The minute of `now` as `HH:mm` in the given time zone.
    public nonisolated static func timeString(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Today as `yyyy-MM-dd` in the local calendar.
    /// Always the Gregorian calendar (task dates are ISO dates, whatever calendar the user's region uses), in the
    /// given time zone.
    public nonisolated static func todayString(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }
}

/// The page's side of the bridge: receives its messages and decides on navigation. A separate object, because
/// `WKUserContentController` retains its handlers and the web view only weakly holds its delegate.
@MainActor
final class PageBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let name = "note62"
    static let diagnosticsScript = """
        (function () {
          const post = (o) => window.webkit.messageHandlers.note62.postMessage(o);
          const report = (text) => post({type: 'console', text: text});
          window.addEventListener('error', (e) =>
            report('error: ' + e.message + ' @' + (e.filename || '') + ':' + e.lineno));
          window.addEventListener('unhandledrejection', (e) =>
            report('rejection: ' + ((e.reason && e.reason.message) || e.reason)));
          document.addEventListener('securitypolicyviolation', (e) =>
            report('csp: ' + e.violatedDirective + ' ' + e.blockedURI));
          const original = console.error;
          console.error = function () {
            report('console.error: ' + Array.from(arguments).join(' '));
            original.apply(console, arguments);
          };
        })();
        """

    weak var controller: PreviewController?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the preview page itself may talk to the host; a frame (e.g. an embedded vault file) may not.
        guard let parsed = BridgeMessage.parse(message.body, isMainFrame: message.frameInfo.isMainFrame) else { return }
        controller?.handle(parsed)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let allowed = PreviewController.allowsNavigation(
            to: action.request.url, current: webView.url, isMainFrame: action.targetFrame?.isMainFrame ?? true)
        return allowed ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.pageProcessTerminated()
    }
}
