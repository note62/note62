import Foundation
import Testing

#if os(macOS)
import AppKit
#endif

/// Tests must never show a window or take the focus of the person who runs them (issue #659).
@Suite struct OffscreenWindowPolicyTests {
    /// `Packages/` of this checkout, from the path of this file.
    private static var packages: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func testSources() -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        let packageDirs = (try? fm.contentsOfDirectory(at: packages, includingPropertiesForKeys: nil)) ?? []
        for dir in packageDirs {
            let tests = dir.appendingPathComponent("Tests")
            guard let walker = fm.enumerator(at: tests, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" { result.append(url) }
        }
        return result
    }

    /// Strips `//` comments, so that a remark about a forbidden call is not taken for a call.
    private static func code(_ url: URL) -> String {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if let comment = line.range(of: "//") { return String(line[..<comment.lowerBound]) }
            return String(line)
        }.joined(separator: "\n")
    }

    @Test func thePackagesAreFound() {
        #expect(Self.testSources().count > 50)
    }

    @Test func noTestOrdersAWindowInOrActivatesTheApp() {
        let forbidden = [
            "orderFront(", "orderFrontRegardless(", "makeKeyAndOrderFront(", "makeKey(", "makeMain(",
            "orderWindow(", "NSApp.activate", "NSApplication.shared.activate", ".activate(ignoringOtherApps",
            "NSRunningApplication.current.activate", "unhide(", "makeKeyAndVisible(",
        ]
        var offences: [String] = []
        for url in Self.testSources() {
            // the one helper that orders a window in, outside all displays
            if url.lastPathComponent == "OffscreenWindow.swift" { continue }
            // this file only lists the forbidden calls
            if url.lastPathComponent == "OffscreenWindowPolicyTests.swift" { continue }
            let text = Self.code(url)
            for call in forbidden where text.contains(call) { offences.append("\(url.lastPathComponent): \(call)") }
        }
        #expect(offences.isEmpty, "use OffscreenWindow (PreviewKitTests) instead: \(offences)")
    }

    #if os(macOS)
    @Test func theHelperKeepsTheWindowOffEveryScreen() {
        let helper = Self.packages.appendingPathComponent("PreviewKit/Tests/PreviewKitTests/OffscreenWindow.swift")
        let text = Self.code(helper)
        #expect(text.contains("NSScreen.screens"))
        #expect(text.contains(".borderless"))
        #expect(text.contains("canBecomeKey: Bool { false }"))
        #expect(!text.contains("NSApp.activate"))
        #expect(!text.contains("makeKeyAndOrderFront"))
    }

    @MainActor @Test func theFrameTouchesNoScreen() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: -2560, y: 200, width: 2560, height: 1440),
        ]
        let frame = OffscreenWindow.frame(size: CGSize(width: 900, height: 700), screens: screens)
        for screen in screens { #expect(!frame.intersects(screen)) }
        for screen in NSScreen.screens.map(\.frame) {
            #expect(!OffscreenWindow.frame(size: CGSize(width: 900, height: 700)).intersects(screen))
        }
    }
    #endif
}
