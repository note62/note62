#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import VaultKit

@testable import SharedUI
@testable import ThemeKit

/// The thickness of the lines of the icons (`style.iconLines`, #1656) on the way from the theme to the icons.
@MainActor
@Suite struct ThemeIconLinesTests {
    private func active(_ lines: ThemeStyle.IconLines) -> ActiveTheme {
        var style = ThemeStyle()
        style.iconLines = lines
        let base = Theme.note62
        let theme = Theme(
            id: base.id, name: base.name, version: base.version, author: base.author, appearances: base.appearances,
            fonts: base.fonts, options: base.options, tokens: base.tokens,
            resolved: Dictionary(
                uniqueKeysWithValues: base.appearances.compactMap { look in base.resolved(look).map { (look, $0) } }),
            style: style)
        return ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:])
    }

    @Test func onlyRioHasThickerLines() {
        for theme in Theme.builtIn {
            let active = ActiveTheme(theme: theme, appearance: .dark, accent: nil, options: [:])
            let isRio = theme.id == "rio"
            #expect(active.iconLines(increaseContrast: false) == (isRio ? .bold : .standard), "\(theme.id)")
            #expect((WidgetSnapshot.Colors(active).iconLines != nil) == isRio, "\(theme.id)")
        }
    }

    @Test func everyChoiceOfAThemeHasItsLines() {
        for choice in ThemeStyle.IconLines.allCases {
            #expect(active(choice).iconLines(increaseContrast: false).rawValue == choice.rawValue)
        }
    }

    @Test func increasedContrastTakesNoThinLines() {
        #expect(active(.thin).iconLines(increaseContrast: true) == .standard)
        #expect(active(.bold).iconLines(increaseContrast: true) == .bold)
    }

    /// The widget draws in its own process: the lines are in the snapshot, and an older snapshot still reads.
    @Test func theWidgetGetsTheLines() throws {
        let colors = WidgetSnapshot.Colors(active(.thin))
        #expect(colors.iconLines == "thin")
        #expect(try JSONDecoder().decode(WidgetSnapshot.Colors.self, from: JSONEncoder().encode(colors)) == colors)
        let plain = try JSONEncoder().encode(WidgetSnapshot.Colors(active(.standard)))
        #expect(String(bytes: plain, encoding: .utf8)?.contains("iconLines") == false)
        #expect(try JSONDecoder().decode(WidgetSnapshot.Colors.self, from: plain).iconLines == nil)
    }

    @Test func theRootOfAWindowSetsTheLinesOfTheApp() {
        defer { CurrentIconLines.shared.set(.standard) }
        let host = NSHostingView(rootView: Color.clear.appIconLines(of: active(.bold), .standard))
        host.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        #expect(CurrentIconLines.shared.lines == .bold)
    }
}
#endif
