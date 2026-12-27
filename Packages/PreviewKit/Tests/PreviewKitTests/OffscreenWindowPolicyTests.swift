import Foundation
import Testing

#if os(macOS)
import AppKit
import CoreGraphics

@testable import PreviewKit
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

    /// Path of `url` relative to `Packages/`.
    private static func relativePath(_ url: URL) -> String {
        let root = packages.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    /// Strips `//` and `/* */` comments (not inside string literals), so that a remark about a forbidden call is
    /// not taken for a call. A small lexer: string literals (also `"""`) are copied as they are.
    static func stripComments(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        var i = 0
        func at(_ k: Int) -> UInt8? { k < bytes.count ? bytes[k] : nil }
        while i < bytes.count {
            if bytes[i] == 34 {
                let multiline = at(i + 1) == 34 && at(i + 2) == 34
                let quote = multiline ? 3 : 1
                out.append(contentsOf: bytes[i..<(i + quote)])
                i += quote
                while i < bytes.count {
                    if bytes[i] == 92, i + 1 < bytes.count {
                        out.append(bytes[i])
                        out.append(bytes[i + 1])
                        i += 2
                        continue
                    }
                    if bytes[i] == 34, !multiline || (at(i + 1) == 34 && at(i + 2) == 34) {
                        out.append(contentsOf: bytes[i..<(i + quote)])
                        i += quote
                        break
                    }
                    if bytes[i] == 10, !multiline { break }  // unterminated: do not swallow the rest of the file
                    out.append(bytes[i])
                    i += 1
                }
            } else if bytes[i] == 47, at(i + 1) == 47 {
                while i < bytes.count, bytes[i] != 10 { i += 1 }
            } else if bytes[i] == 47, at(i + 1) == 42 {
                var depth = 1
                i += 2
                while i < bytes.count, depth > 0 {
                    if bytes[i] == 47, at(i + 1) == 42 {
                        depth += 1
                        i += 2
                    } else if bytes[i] == 42, at(i + 1) == 47 {
                        depth -= 1
                        i += 2
                    } else {
                        if bytes[i] == 10 { out.append(10) }
                        i += 1
                    }
                }
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }

    private static func code(_ url: URL) -> String {
        stripComments((try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }

    /// Calls that show a window, take the focus or open something in front of the person who runs the tests
    /// (regular expressions; `\s*\(` allows white space before the parenthesis).
    static let forbiddenCalls = [
        #"\borderFront\s*\("#, #"\borderFrontRegardless\b"#, #"\bmakeKeyAndOrderFront\s*\("#,
        #"\bmakeKey\s*\("#, #"\bmakeMain\s*\("#, #"\borderWindow\s*\("#, #"\borderBack\s*\("#,
        #"\bshowWindow\s*\("#, #"\bsetIsVisible\s*\(\s*true"#, #"\brunModal\s*\("#,
        #"\brunModal\s*\(\s*for\s*:"#, #"\baddChildWindow\s*\("#, #"\.show\s*\(\s*relativeTo\s*:"#,
        #"\bpopUp\s*\("#, #"NSWorkspace\.shared\.open\s*\("#, #"\bbeginSheet\s*\("#,
        #"NSApp\.activate\b"#, #"NSApplication\.shared\.activate\b"#, #"\.activate\s*\(\s*ignoringOtherApps"#,
        #"NSRunningApplication\.current\.activate\b"#, #"\bunhide\s*\("#, #"\bmakeKeyAndVisible\s*\("#,
    ]

    static func offences(in text: String) -> [String] {
        forbiddenCalls.filter { pattern in
            text.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// A `UIWindow` exists only on a device or in the simulator, so showing one takes nothing from the person at the
    /// Mac. That holds for a file compiled for iOS alone, and only for this call.
    private static let allowedOnIOS = #"\bmakeKeyAndVisible\s*\("#
    private static let iOSOnly = "#if canImport(UIKit) && !canImport(AppKit)"

    /// Whether all of the code of the file `name` with the (comment free) `text` is inside the iOS condition.
    static func isCompiledForIOSAlone(_ name: String, _ text: String) -> Bool {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard name.hasSuffix("+iOS.swift"), lines.first == iOSOnly else { return false }
        var depth = 0
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("#if ") {
                depth += 1
            } else if line.hasPrefix("#else") {
                // Also `#elseif`: a branch of the outer condition is compiled for something else.
                if depth == 1 { return false }
            } else if line.hasPrefix("#endif") {
                depth -= 1
                if depth == 0 { return index == lines.count - 1 }
            }
        }
        return false
    }

    static func offences(in text: String, file name: String) -> [String] {
        let found = offences(in: text)
        return isCompiledForIOSAlone(name, text) ? found.filter { $0 != allowedOnIOS } : found
    }

    @Test func thePackagesAreFound() {
        #expect(Self.testSources().count > 50)
    }

    @Test func noTestOrdersAWindowInOrActivatesTheApp() {
        // the one helper that orders a window in outside all displays, and this file, which lists the calls
        let exempt: Set<String> = [
            "PreviewKit/Tests/PreviewKitTests/OffscreenWindow.swift",
            "PreviewKit/Tests/PreviewKitTests/OffscreenWindowPolicyTests.swift",
        ]
        var found: [String] = []
        for url in Self.testSources() {
            let path = Self.relativePath(url)
            if exempt.contains(path) { continue }
            for pattern in Self.offences(in: Self.code(url), file: url.lastPathComponent) {
                found.append("\(path): \(pattern)")
            }
        }
        #expect(found.isEmpty, "use OffscreenWindow (PreviewKitTests) instead: \(found)")
    }

    @Test func theForbiddenCallsAreRecognised() {
        for call in [
            "w.orderFront(nil)", "w.orderFront (nil)", "w.orderBack(nil)", "w.orderFrontRegardless()",
            "w.orderFrontRegardless", "showWindow(nil)", "w.setIsVisible(true)", "NSApp.runModal(for: w)",
            "alert.runModal ()", "w.addChildWindow(c, ordered: .above)",
            "p.show(relativeTo: r, of: v, preferredEdge: .minY)",
            "menu.popUp(positioning: nil, at: p, in: v)", "NSWorkspace.shared.open(url)", "w.beginSheet(s)",
            "NSApp.activate(ignoringOtherApps: true)", "w.makeKeyAndOrderFront(nil)", "w.makeKey()",
        ] {
            #expect(!Self.offences(in: call).isEmpty, "not recognised: \(call)")
        }
        #expect(Self.offences(in: "let x = order.front(1); view.orderedFront = 1").isEmpty)
    }

    @Test func onlyAnIOSFileMayMakeItsWindowVisible() {
        let condition = "#if canImport(UIKit) && !canImport(AppKit)"
        let call = "window.makeKeyAndVisible()"
        func found(_ text: String, _ name: String = "A+iOS.swift") -> Bool {
            !Self.offences(in: text, file: name).isEmpty
        }
        #expect(!found("\(condition)\nimport UIKit\n\(call)\n#endif\n"))
        #expect(!found("\(condition)\n#if DEBUG\n#else\n#endif\n\(call)\n#endif"))
        // Without the condition, or with a part of the file outside it.
        #expect(found("import UIKit\n\(call)\n"))
        #expect(found("\(condition)\n#endif\n\(call)\n"))
        #expect(found("\(condition)\n#else\n\(call)\n#endif"))
        #expect(found("\(condition)\n#elseif os(macOS)\n\(call)\n#endif"))
        #expect(found("#if canImport(UIKit)\n\(call)\n#endif"))
        #expect(found("\(condition)\n\(call)\n#endif", "A.swift"))
        // Every other call stays forbidden there.
        #expect(found("\(condition)\nw.orderFront(nil)\n#endif"))
        #expect(found("\(condition)\nw.makeKey()\n\(call)\n#endif"))
    }

    @Test func commentsAreStrippedButStringsAreNot() {
        #expect(Self.stripComments("a // w.orderFront(nil)\nb") == "a \nb")
        #expect(Self.stripComments("a /* w.orderFront(nil)\n */ b") == "a \n b")
        #expect(Self.stripComments("a /* x /* y */ z */ b") == "a  b")
        // `//` inside a string is not a comment
        #expect(Self.stripComments("let u = \"http://x\"; w.orderFront(nil)").contains("orderFront"))
        #expect(Self.stripComments("let u = \"a \\\" // b\"; c").hasSuffix("; c"))
        #expect(Self.stripComments("let s = \"\"\"\nhttp://x\n\"\"\"; d").hasSuffix("; d"))
        #expect(Self.offences(in: Self.stripComments("// w.orderFront(nil)\n/* w.makeKey() */")).isEmpty)
    }

    #if os(macOS)
    @Test func theHelperKeepsTheWindowOffEveryScreen() {
        let helper = Self.packages.appendingPathComponent("PreviewKit/Tests/PreviewKitTests/OffscreenWindow.swift")
        let text = Self.code(helper)
        #expect(text.contains("NSScreen.screens"))
        #expect(text.contains(".borderless"))
        #expect(text.contains("window.alphaValue = 0"))
        #expect(text.contains("canBecomeKey: Bool { false }"))
        #expect(!text.contains("NSApp.activate"))
        #expect(!text.contains("makeKeyAndOrderFront"))
    }

    /// What `CGWindowListCopyWindowInfo` reports, with `bounds` and `alpha` given.
    private static func info(
        pid: Int = 7, bounds: CGRect, alpha: Double = 1, onscreen: Bool = true
    ) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: 1, kCGWindowAlpha as String: alpha,
            kCGWindowIsOnscreen as String: onscreen,
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
        ]
    }

    @MainActor @Test func theRuntimeCheckFindsOnlyWindowsThatCanBeSeen() {
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
        let inside = CGRect(x: 10, y: 10, width: 100, height: 100)
        let edge = CGRect(x: 950, y: 750, width: 100, height: 100)
        let away = CGRect(x: -20_000, y: 20_000, width: 100, height: 100)
        func found(_ windows: [[String: Any]]) -> Int {
            OffscreenWindow.visibleWindows(in: windows, pid: 7, screens: screens).count
        }
        #expect(found([Self.info(bounds: inside)]) == 1)
        #expect(found([Self.info(bounds: edge)]) == 1)  // partly on a display
        #expect(found([Self.info(bounds: away)]) == 0)
        #expect(found([Self.info(bounds: inside, alpha: 0)]) == 0)
        #expect(found([Self.info(bounds: inside, onscreen: false)]) == 0)
        #expect(found([Self.info(pid: 8, bounds: inside)]) == 0)
    }

    /// The real thing: the harness window is listed by the window server and cannot be seen.
    @MainActor @Test func theHarnessWindowIsInTheWindowListAndInvisible() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let all = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
        let screens = OffscreenWindow.screensForWindowList()
        let ours = all.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }
        // the check is not vacuous: the window exists and is ordered in
        let ordered = ours.filter { ($0[kCGWindowIsOnscreen as String] as? Bool) ?? false }
        #expect(!ordered.isEmpty)
        #expect(OffscreenWindow.visibleWindows().isEmpty)
        // both protections hold on their own: the window is transparent AND it overlaps no display
        for info in ordered {
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1
            #expect(alpha == 0, "the window is not transparent")
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap {
                CGRect(dictionaryRepresentation: $0)
            }
            #expect(bounds != nil)
            #expect(!screens.contains { $0.intersects(bounds ?? .null) }, "the window overlaps a display")
        }
    }

    /// The known limitation: a transparent window outside the displays is a hidden page for WebKit, so
    /// `requestAnimationFrame` does not fire. If WebKit ever changes this, the test says so (and the doc comments of
    /// `OffscreenWindow` and `PageHarness` and the tests that avoid animation frames can be revisited).
    @MainActor @Test func theHarnessPageIsHiddenForWebKit() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let state = await harness.js("return document.visibilityState") as? String
        #expect(state == "hidden", "WebKit now treats the off-screen window as \(state ?? "?"), see OffscreenWindow")
    }

    @MainActor @Test func theScreensAreConvertedForMoreDisplaysWithNonZeroOrigins() {
        // NSScreen: origin at the bottom left of the main display (the first one)
        let frames = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: -2560, y: 200, width: 2560, height: 1440),  // left, taller, raised
            CGRect(x: 0, y: 1080, width: 1920, height: 1080),  // above the main one
            CGRect(x: 1920, y: -300, width: 1280, height: 800),  // right, lower
        ]
        let converted = OffscreenWindow.screensForWindowList(frames: frames)
        #expect(converted[0] == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(converted[1] == CGRect(x: -2560, y: -560, width: 2560, height: 1440))
        #expect(converted[2] == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
        #expect(converted[3] == CGRect(x: 1920, y: 580, width: 1280, height: 800))
        #expect(OffscreenWindow.screensForWindowList(frames: []).isEmpty)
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
