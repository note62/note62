import Foundation
import Testing
import WebKit

@testable import PreviewKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A preview controller with a throw-away vault and a recording delegate, for tests that run the real page in
/// a `WKWebView` (macOS and iOS Simulator).
///
/// Limitation (macOS): the window is transparent and outside every display, which WebKit treats as a hidden page
/// (`document.visibilityState == 'hidden'`), so `requestAnimationFrame` does not fire. Layout, scrolling and timers
/// work. Tests must not wait for animation frames.
@MainActor
final class PageHarness: PreviewControllerDelegate {
    let controller: PreviewController
    let container: URL
    let vault: URL

    private var window: AnyObject?
    var toggled: [Int] = []
    struct ViewToggle: Equatable {
        var path: String
        var line: Int
        var source: String
    }
    var toggledInNotes: [ViewToggle] = []
    var edited: [Int] = []
    var editedAt: [PreviewEditPoint] = []
    var editedLines: [ClosedRange<Int>] = []
    var openedViewBlocks: [String] = []
    var opened: [(path: String?, target: String)] = []
    var openedAtLine: [(path: String, line: Int)] = []
    var urls: [URL] = []
    var scrolls: [Double] = []

    /// A 1x1 PNG.
    static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    init() throws {
        let fm = FileManager.default
        container = fm.temporaryDirectory.appendingPathComponent("previewkit-\(UUID().uuidString)")
        vault = container.appendingPathComponent("vault")
        try fm.createDirectory(at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try
            "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='10'><rect width='20' height='10' fill='red'/></svg>"
            .write(to: vault.appendingPathComponent("attachments/logo.svg"), atomically: true, encoding: .utf8)
        try Self.png.write(to: vault.appendingPathComponent("attachments/pic.png"))
        try "%PDF-1.4\n%%EOF\n".write(
            to: vault.appendingPathComponent("attachments/doc.pdf"), atomically: true, encoding: .utf8)
        try "# Vložená\n\nText vložené poznámky.\n".write(
            to: vault.appendingPathComponent("Vlozena.md"), atomically: true, encoding: .utf8)
        try "secret".write(to: container.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        controller = PreviewController(vaultRoot: vault)
        controller.delegate = self
        // layout and scrolling need a view with a size, in a window
        #if os(macOS)
        // outside every display: a test never shows a window to the person who runs it
        let window = OffscreenWindow.make(containing: controller.webView, size: CGSize(width: 900, height: 700))
        self.window = window
        #else
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 800))
        let host = UIViewController()
        host.view = controller.webView
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        #endif
    }

    static func make() async throws -> PageHarness {
        let harness = try PageHarness()
        await harness.controller.waitUntilReady()
        #if os(macOS)
        #expect(OffscreenWindow.visibleWindows().isEmpty, "a test window can be seen on a display (issue #659)")
        #endif
        return harness
    }

    func cleanup() {
        #if os(macOS)
        // catches a window shown during the test
        #expect(OffscreenWindow.visibleWindows().isEmpty, "a test window can be seen on a display (issue #659)")
        #endif
        try? FileManager.default.removeItem(at: container)
    }

    // MARK: delegate

    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) { toggled.append(line) }
    func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String) {
        toggledInNotes.append(ViewToggle(path: path, line: line, source: source))
    }
    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) {
        opened.append((path, target))
    }
    func preview(_ preview: PreviewController, openNote path: String, atLine line: Int) {
        openedAtLine.append((path, line))
    }
    func preview(_ preview: PreviewController, openViewBlock key: String) { openedViewBlocks.append(key) }
    func preview(_ preview: PreviewController, openURL url: URL) { urls.append(url) }
    func preview(_ preview: PreviewController, editLine line: Int) { edited.append(line) }
    func preview(_ preview: PreviewController, editAt point: PreviewEditPoint) { editedAt.append(point) }
    func preview(_ preview: PreviewController, editLines lines: ClosedRange<Int>) { editedLines.append(lines) }
    func preview(_ preview: PreviewController, didScrollToLine line: Double) { scrolls.append(line) }

    // MARK: helpers

    @discardableResult
    func render(_ text: String, note: String = "N.md") async throws -> PreviewRenderReport {
        try await controller.renderNow(text: text, notePath: note)
    }

    func js(_ body: String, _ args: [String: Any] = [:], at location: SourceLocation = #_sourceLocation) async -> Any? {
        do {
            return try await controller.callJS(body, arguments: args)
        } catch {
            Issue.record("JS error: \(error)", sourceLocation: location)
            return nil
        }
    }

    func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? .nan }

    func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    /// Waits until `condition` holds (or the timeout passes): for what the page reports after a debounce, whose delay
    /// on a loaded runner is not a fixed number of seconds.
    func wait(timeout: Double = 15, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { await sleep(0.05) }
    }

    /// Waits until no diagram is rendering (at most `timeout` seconds).
    func diagramsIdle(timeout: Double = 20) async {
        _ = try? await controller.callJS(
            "await Promise.race([window.note62.whenIdle(), new Promise((r) => setTimeout(r, \(Int(timeout * 1000))))]); return true"
        )
    }

    /// Waits until the page shows `svgs` drawn diagrams and `errors` messages in place of diagrams.
    ///
    /// Drawing a diagram takes the engine of the page a time that depends on the machine (a loaded CI runner needs
    /// many times what a laptop does), so the state is waited for, not a fixed time. It stops at once when more
    /// than expected is there (it can only get worse), and `timeout` only keeps a page that never draws from hanging
    /// the run; it is well above what the slowest runner needed.
    @discardableResult
    func waitForDiagrams(
        svgs: Int, errors: Int = 0, timeout: Double = 120, at location: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let counts = """
            return [document.querySelectorAll('.diagram svg').length,
                    document.querySelectorAll('.diagram-error').length]
            """
        let deadline = Date().addingTimeInterval(timeout)
        var seen: [Double] = []
        while Date() < deadline {
            seen = ((try? await controller.callJS(counts)) as? [NSNumber])?.map(\.doubleValue) ?? []
            if seen.count == 2, seen[0] >= Double(svgs), seen[1] >= Double(errors) { return true }
            await sleep(0.25)
        }
        Issue.record(
            "expected \(svgs) diagrams and \(errors) messages within \(Int(timeout)) s, the page shows \(seen)",
            sourceLocation: location)
        return false
    }

    /// Runs `change`, which loads the page again, and returns once the new page is ready (an event, not a time).
    func afterReload(
        _ change: () -> Void, timeout: Double = 120, at location: SourceLocation = #_sourceLocation
    ) async {
        let before = controller.pageLoads
        change()
        let deadline = Date().addingTimeInterval(timeout)
        while controller.pageLoads == before, Date() < deadline { await sleep(0.05) }
        if controller.pageLoads == before {
            Issue.record("the page was not loaded again within \(Int(timeout)) s", sourceLocation: location)
        }
    }

    /// Does the page show what a fresh render of the current text gives?
    func pageMatchesFreshRender(sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        guard let result = await js("return window.note62.verify()", at: sourceLocation) as? [String: Any]
        else { return false }
        let equal = result["equal"] as? Bool == true
        if !equal {
            Issue.record(
                "page differs from a fresh render at \(result["at"] ?? "?"): shown \(result["shown"] ?? "") fresh \(result["fresh"] ?? "")",
                sourceLocation: sourceLocation)
        }
        return equal
    }
}

/// A seeded generator (the same edits on every run and platform).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 33)) &* 0xff51afd7ed558ccd
        z = (z ^ (z >> 33)) &* 0xc4ceb9fe1a85ec53
        return z ^ (z >> 33)
    }
}
