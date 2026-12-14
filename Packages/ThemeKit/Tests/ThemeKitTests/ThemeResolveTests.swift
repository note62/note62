import Foundation
import Testing

@testable import ThemeKit

private func theme(light tokens: String, extra: String = "") throws -> Theme {
    try Theme(json: themeJSON(appearances: "[\"light\"]", extra: "\"tokens\": {\"light\": {\(tokens)}}" + extra))
}

private func hex(_ theme: Theme, _ token: ColorToken, accent: RGBA? = nil) -> String? {
    theme.resolved(.light, accent: accent)?[token].hex
}

@Test func referencesFollowTheirTarget() throws {
    let result = try theme(light: ##""accent": "#112233", "heading": "accent", "syntax": {"link": "heading"}"##)
    #expect(hex(result, .heading) == "#112233")
    #expect(hex(result, .syntaxLink) == "#112233")
}

@Test func mixAndAlphaAreResolved() throws {
    let result = try theme(
        light: ##"""
            "accent": "#1F6FEB", "background": "#FFFFFF",
            "chrome": {"mix": ["background", "#000000", 0.5]},
            "tag": {"bg": {"alpha": ["accent", 0.15]}}
            """##)
    #expect(hex(result, .chrome) == "#636363")
    let bg = result.resolved(.light)?[.tagBG]
    #expect(bg?.alpha == 0.15)
    #expect(bg?.hex == "#1F6FEB26")
}

@Test func derivedColorsFollowAnAccentOverride() throws {
    let result = Theme.note62
    let custom = RGBA(hex: "#FF8800")!
    let overridden = try #require(result.resolved(.light, accent: custom))
    #expect(overridden[.accent] == custom)
    #expect(overridden[.heading] == custom)
    #expect(overridden[.selection].alpha == 0.25)
    #expect(overridden[.selection].hex.hasPrefix("#FF8800"))
    #expect(overridden[.cursor] == custom)
    // The accent override ignores a translucent value (the accent is always opaque).
    #expect(result.resolved(.light, accent: custom.withAlpha(0.3))?[.accent].alpha == 1)
}

@Test func mixOfTranslucentColorsInterpolatesAlpha() throws {
    let result = try theme(light: ##""accent": {"mix": ["#FF000000", "#0000FFFF", 0.5]}"##)
    #expect(result.resolved(.light)?[.accent].alpha == 0.5)
}

@Test func missingTokensComeFromTheDefaultTheme() throws {
    let result = try theme(light: ##""text": "#010203""##)
    #expect(hex(result, .text) == "#010203")
    #expect(hex(result, .background) == hex(Theme.note62, .background))
    #expect(hex(result, .syntaxCode) == hex(Theme.note62, .syntaxCode))
    // The dark appearance of the default theme is not used for a light-only theme.
    #expect(result.resolved(.dark) == nil)
    #expect(!result.supports(.dark))
}

@Test func darkOnlyThemeIsFilledFromTheDefaultDark() throws {
    let result = try Theme(json: themeJSON(appearances: "[\"dark\"]"))
    #expect(result.resolved(.dark) == Theme.note62.resolved(.dark))
    #expect(result.appearances == [.dark])
}

@Test func highlightBoldIsTakenFromTheThemeOrTheDefault() throws {
    #expect(Theme.note62.resolved(.light)?.highlightBold == true)
    let off = try theme(light: ##""highlight": {"bold": false}"##)
    #expect(off.resolved(.light)?.highlightBold == false)
    let inherited = try theme(light: ##""text": "#000000""##)
    #expect(inherited.resolved(.light)?.highlightBold == true)
}

// MARK: - Cycles

@Test func detectsDirectAndLongCycles() {
    let direct = issues(extra: ##""tokens": {"light": {"accent": "accent"}}"##)
    #expect(direct.contains { $0.path == "tokens.light.accent" && $0.message == "cyclic reference: accent → accent" })
    let long = issues(extra: ##""tokens": {"light": {"accent": "text", "text": "textMuted", "textMuted": "accent"}}"##)
    #expect(
        long.contains {
            $0.message.hasPrefix("cyclic reference:") && $0.message.contains("accent → text → textMuted → accent")
        })
}

@Test func detectsCyclesThroughMixAndAlpha() {
    let found = issues(
        extra:
            ##""tokens": {"light": {"chrome": {"mix": ["text", "#000000", 0.1]}, "text": {"alpha": ["chrome", 0.5]}}}"##
    )
    #expect(found.contains { $0.message.contains("chrome → text → chrome") })
}

@Test func cycleThroughTheDefaultThemeIsDetected() {
    // The default theme has heading → accent; pointing accent at heading closes a cycle.
    let found = issues(extra: ##""tokens": {"light": {"accent": "heading"}}"##)
    #expect(found.contains { $0.message.contains("accent → heading → accent") })
}

@Test func reportsEachCycleOnce() {
    let found = issues(extra: ##""tokens": {"light": {"accent": "text", "text": "accent", "heading": "accent"}}"##)
    #expect(found.filter { $0.message.hasPrefix("cyclic reference") }.count == 1)
}

@Test func referenceToAnUndefinedTokenOfADifferentAppearanceStaysInOwnAppearance() throws {
    // References are resolved in the same appearance: light heading follows light accent.
    let result = try Theme(
        json: themeJSON(
            extra: ##""tokens": {"light": {"accent": "#111111"}, "dark": {"accent": "#EEEEEE"}}"##))
    #expect(result.resolved(.light)?[.heading].hex == "#111111")
    #expect(result.resolved(.dark)?[.heading].hex == "#EEEEEE")
}

@Test func theDefaultThemeMustBeComplete() {
    let json = Data(##"{"id": "base", "name": "Base", "version": "1", "appearances": ["light", "dark"]}"##.utf8)
    do {
        _ = try ThemeParser.parse(json, base: nil)
        Issue.record("expected an error")
    } catch {
        #expect(error.issues.contains { $0.path == "tokens.light.accent" && $0.message == "missing token" })
        #expect(error.issues.count == ThemeValidationError.maxIssues)
    }
}

@Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
func everyBuiltInThemeColorsTheSyntaxOfDiagrams(id: String, appearance: Appearance) throws {
    let theme = try #require(Theme.builtIn.first { $0.id == id })
    let tokens = try #require(theme.resolved(appearance))
    let colors = [ColorToken.syntaxKeyword, .syntaxOperator, .syntaxString, .syntaxNumber].map { tokens[$0] }
    // Four different colors, none of them the plain text.
    #expect(Set(colors.map(\.hex)).count == 4)
    #expect(!colors.contains(tokens[.text]))
}

@Test func aThemeWithoutTheDiagramTokensTakesTheDefaultOnes() throws {
    let result = try theme(light: ##""text": "#010203""##)
    for token in [ColorToken.syntaxKeyword, .syntaxOperator, .syntaxString, .syntaxNumber] {
        #expect(hex(result, token) == hex(Theme.note62, token), "\(token)")
    }
}

@Test func aThemeCanSetTheDiagramTokens() throws {
    let result = try theme(
        light: ##""accent": "#112233", "syntax": {"keyword": "accent", "operator": "#445566", "number": "#778899"}"##)
    #expect(hex(result, .syntaxKeyword) == "#112233")
    #expect(hex(result, .syntaxOperator) == "#445566")
    #expect(hex(result, .syntaxNumber) == "#778899")
    #expect(hex(result, .syntaxString) == hex(Theme.note62, .syntaxString))
}

@Test func theDiagramTokensHaveCSSNames() {
    #expect(ColorToken.syntaxKeyword.cssName == "--n62-syntax-keyword")
    #expect(ColorToken.syntaxOperator.cssName == "--n62-syntax-operator")
}
