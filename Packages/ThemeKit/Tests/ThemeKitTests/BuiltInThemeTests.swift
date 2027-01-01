import Foundation
import Testing

@testable import ThemeKit

extension Theme {
    /// The themes from before schema 2, which no later step may change.
    static let ofSchemaOne = [note62, paper, highContrast, studio, ocean]
}

@Test func builtInThemesAreTheElevenExpected() {
    #expect(
        Theme.builtIn.map(\.id) == [
            "note62", "high-contrast", "studio", "boston", "copenhagen", "paper", "ocean", "marrakesh", "prague",
            "reykjavik", "rio",
        ])
    for theme in Theme.builtIn {
        #expect(theme.appearances == [.light, .dark])
        #expect(theme.version == "1.0.0")
    }
}

@Test func builtInThemesHaveNoOptions() {
    // Bold and dimmed folders are settings of the app, the rest the themes fix themselves (docs/14).
    for theme in Theme.builtIn {
        #expect(theme.options.isEmpty, "\(theme.id)")
    }
}

@Test func note62UsesTheLogoAccents() {
    #expect(Theme.note62.resolved(.light)?[.accent].hex == "#1F6FEB")
    #expect(Theme.note62.resolved(.dark)?[.accent].hex == "#3B82F6")
}

@Test func builtInThemesDiffer() {
    for appearance in Appearance.allCases {
        let colors = Theme.builtIn.compactMap { theme in
            theme.resolved(appearance).map { $0[.background].hex + $0[.text].hex + $0[.accent].hex }
        }
        #expect(Set(colors).count == Theme.builtIn.count)
    }
    #expect(Theme.paper.fonts.preview == "system-serif")
}

@Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
func builtInThemeMeetsAAForTextOnItsBackgrounds(id: String, appearance: Appearance) throws {
    let theme = try #require(Theme.builtIn.first { $0.id == id })
    let tokens = try #require(theme.resolved(appearance))
    let report = tokens.contrastReport()
    #expect(report.count == ContrastPair.standard.count)
    for result in report {
        #expect(
            result.passes,
            "\(id) \(appearance): \(result.pair.foreground.rawValue) on \(result.pair.background.rawValue): \(result.ratio)"
        )
    }
}

@Test func highContrastReachesAAAForMainText() throws {
    for appearance in Appearance.allCases {
        let tokens = try #require(Theme.highContrast.resolved(appearance))
        for pair in [ContrastPair(.text, on: .background), ContrastPair(.textMuted, on: .background)] {
            #expect(tokens.contrast(of: pair).ratio >= Contrast.aaaNormalText, "\(appearance) \(pair.foreground)")
        }
    }
}

@Test func contrastOfTranslucentChipsIsComputedOverTheBackground() throws {
    let tokens = try #require(Theme.note62.resolved(.light))
    let result = tokens.contrast(of: ContrastPair(.tagFG, on: .tagBG))
    let chip = tokens[.tagBG].composited(over: tokens[.background])
    #expect(abs(result.ratio - Contrast.ratio(tokens[.tagFG], chip)) < 1e-12)
}

@Test func accentOverrideCanBreakContrastAndTheReportShowsIt() throws {
    let tokens = try #require(Theme.note62.resolved(.light, accent: RGBA(hex: "#FFFF00")))
    let failing = tokens.contrastReport().filter { !$0.passes }.map(\.pair.foreground)
    #expect(failing.contains(.accent))
}

@Test func darkAndLightAreDistinct() {
    #expect(Theme.note62.resolved(.light) != Theme.note62.resolved(.dark))
}

@Test func theDefaultThemeUsesOnlySystemFonts() {
    // The app bundles no font (docs/09, docs/14): the default theme names the system keywords, a theme may name a family.
    #expect(Theme.note62.fonts.ui == "system")
    #expect(Theme.note62.fonts.editor == "system-mono")
    #expect(Theme.note62.fonts.preview == "system")
}
