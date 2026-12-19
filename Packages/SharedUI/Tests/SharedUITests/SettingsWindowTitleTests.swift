#if os(macOS)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import SharedUI

/// The Settings window is an ordinary window with the system title (docs/09, #896): the title "Settings" in the
/// title bar, the content below it, the bar in the background colour of the theme. The window is made and styled
/// as the app does (`SettingsWindowStyle`), never shown.
@Suite("Okno Nastavení: systémový titulek")
@MainActor
struct SettingsWindowTitleTests {
    private static func source(_ name: String) throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A window as the `Settings` scene makes it (title bar, content under it, no resize control), not shown.
    private static func sceneWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "scene")
        return window
    }

    private static func background(_ appearance: Appearance) -> NSColor {
        NSColor(ThemePalette(ActiveTheme(theme: .note62, appearance: appearance, accent: nil, options: [:])).background)
    }

    @Test func theWindowIsAnOrdinaryWindowWithTheSystemTitle() {
        let window = Self.sceneWindow()
        let background = Self.background(.light)
        SettingsWindowStyle.apply(
            to: window, title: "Nastavení", background: background, minSize: NSSize(width: 780, height: 480))
        #expect(window.title == "Nastavení")
        #expect(window.titleVisibility == .visible)
        #expect(!window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.toolbar == nil)
        #expect(window.backgroundColor == background)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.contentMinSize == NSSize(width: 780, height: 480))
        #expect(window.standardWindowButton(.zoomButton)?.isEnabled == false)
    }

    @Test func theTitleBarFollowsTheTheme() {
        let window = Self.sceneWindow()
        let light = Self.background(.light)
        let dark = Self.background(.dark)
        #expect(light != dark)
        let size = NSSize(width: 780, height: 480)
        SettingsWindowStyle.apply(to: window, title: "Settings", background: light, minSize: size)
        SettingsWindowStyle.apply(to: window, title: "Settings", background: dark, minSize: size)
        #expect(window.backgroundColor == dark)
        #expect(window.titleVisibility == .visible)
    }

    /// Nothing of the old title of its own is left: no row with a title in the list, no content under the title
    /// bar, no hidden toolbar.
    @Test func theViewHasNoTitleOfItsOwn() throws {
        let view = try Self.source("SettingsView.swift")
        #expect(!view.contains("Text(\"Settings\")"))
        #expect(!view.contains("titleRow"))
        #expect(!view.contains("ignoresSafeArea"))
        #expect(!view.contains("withoutWindowToolbarChrome"))
        #expect(!view.contains("WindowChrome("))
        #expect(view.contains("title: String(localized: \"Settings\")"))
        #expect(view.contains("background: NSColor(chrome.background)"))
        let sizing = try Self.source("SettingsWindowSizing.swift")
        #expect(sizing.contains("SettingsWindowStyle.apply"))
    }

    @Test func theWindowTitleIsLocalized() throws {
        let catalog = try Self.source("Localizable.xcstrings")
        let entry = try #require(catalog.range(of: "\"Settings\": {"))
        #expect(catalog[entry.upperBound...].prefix(400).contains("\"value\": \"Nastavení\""))
    }
}
#endif
