import Foundation
import Testing

@testable import ThemeKit

/// A theme of the app (schema 2 allowed) with this `style`.
private func parse(
    style: String, schema: Int = 2, latest: Int = Theme.builtInSchemaVersion
) throws(ThemeValidationError) -> Theme {
    let extra = "\"schemaVersion\": \(schema), \"style\": \(style)"
    return try ThemeParser.parse(themeJSON(extra: extra), base: .note62, latest: latest)
}

private func issues(style: String, schema: Int = 2, latest: Int = Theme.builtInSchemaVersion) -> [String] {
    do {
        _ = try parse(style: style, schema: schema, latest: latest)
        return []
    } catch {
        return error.issues.map(\.description)
    }
}

// MARK: - Without a style

/// The look before themes had a `style`: the numbers and words are written out, so that a changed default fails.
@Test func theStandardStyleIsTheLookBeforeStyles() {
    let style = ThemeStyle.standard
    #expect(style.ribbon.width == 64)
    #expect(style.ribbon.labelSize == 10)
    #expect(style.ribbon.iconSize == 16.5)
    #expect(style.ribbon.item == .tile)
    #expect(style.toolbarStart == .rail)
    #expect(style.statusBar == .full)
    #expect(style.selection == .tile)
    #expect(style.tab == .sheet)
    #expect(style.corners == .standard)
    #expect(style.lines == .hairline)
    #expect(style.button == .outline)
    #expect(style.newButton == .plain)
    #expect(style.chips == .rounded)
    #expect(style.callout == .frame)
    #expect(style.iconLines == .standard)
    #expect(style.rowHeight == 24)
}

@Test func theFiveThemesOfTheFirstSchemaHaveTheStandardStyle() {
    for theme in [Theme.note62, .paper, .highContrast, .studio, .ocean] {
        #expect(theme.style == .standard, "\(theme.id)")
    }
}

@Test func aThemeWithoutStyleOrWithAnEmptyOneHasTheStandardStyle() throws {
    #expect(try Theme(json: themeJSON()).style == .standard)
    #expect(try parse(style: "{}").style == .standard)
    #expect(try parse(style: ##"{"ribbon": {}, "toolbar": {}}"##).style == .standard)
}

@Test func theStyleDoesNotTouchTheColors() throws {
    let theme = try parse(style: ##"{"statusBar": "panels", "corners": "round"}"##)
    for appearance in Appearance.allCases {
        let tokens = try #require(theme.resolved(appearance))
        let plain = try #require(Theme.note62.resolved(appearance))
        #expect(ColorToken.allCases.allSatisfy { tokens[$0] == plain[$0] })
        #expect(tokens.gradientAreas == plain.gradientAreas && tokens.highlightBold == plain.highlightBold)
        #expect(tokens.style == theme.style)
    }
}

// MARK: - Values

@Test func readsEveryKey() throws {
    let style = try parse(
        style: ##"""
            {
              "ribbon": { "width": 90, "labelSize": 11, "iconSize": 18, "item": "stripe" },
              "toolbar": { "from": "sidebar" }, "statusBar": "besideRibbon", "selection": "full", "tab": "pill",
              "corners": "small", "lines": "strong", "button": "soft", "newButton": "filled", "chips": "capsule",
              "callout": "stripe", "iconLines": "thin", "rowHeight": 26
            }
            """##
    ).style
    var expected = ThemeStyle()
    expected.ribbon.width = 90
    expected.ribbon.labelSize = 11
    expected.ribbon.iconSize = 18
    expected.ribbon.item = .stripe
    expected.toolbarStart = .sidebar
    expected.statusBar = .besideRibbon
    expected.selection = .full
    expected.tab = .pill
    expected.corners = .small
    expected.lines = .strong
    expected.button = .soft
    expected.newButton = .filled
    expected.chips = .capsule
    expected.callout = .stripe
    expected.iconLines = .thin
    expected.rowHeight = 26
    #expect(style == expected)
}

/// The words of `theme.json`: renaming a case would break the themes that use it.
@Test func acceptsEveryChoice() {
    let choices = [
        "statusBar": ["full", "besideRibbon", "panels"], "selection": ["tile", "stripe", "full"],
        "tab": ["sheet", "underline", "pill"], "corners": ["square", "small", "standard", "round"],
        "lines": ["none", "hairline", "strong"], "button": ["outline", "soft"], "newButton": ["plain", "filled"],
        "chips": ["rounded", "capsule"], "callout": ["frame", "stripe"],
        "iconLines": ["thin", "standard", "bold"],
    ]
    for (key, words) in choices {
        for word in words { #expect(issues(style: "{\"\(key)\": \"\(word)\"}").isEmpty, "\(key) \(word)") }
    }
    for word in ["tile", "stripe", "plain"] { #expect(issues(style: "{\"ribbon\": {\"item\": \"\(word)\"}}").isEmpty) }
    for word in ["rail", "sidebar"] { #expect(issues(style: "{\"toolbar\": {\"from\": \"\(word)\"}}").isEmpty) }
}

@Test func acceptsTheEndsOfTheRangesAndNothingBeyond() {
    let ranges = [
        ("width", 64.0, 120.0, "64 to 120"), ("labelSize", 10, 12, "10 to 12"), ("iconSize", 16.5, 20, "16.5 to 20"),
    ]
    for (key, low, high, text) in ranges {
        for value in [low, high] { #expect(issues(style: "{\"ribbon\": {\"\(key)\": \(value)}}").isEmpty) }
        for value in [low - 0.5, high + 0.5, 0, -1] {
            let found = issues(style: "{\"ribbon\": {\"\(key)\": \(value)}}")
            #expect(found.count == 1)
            #expect(found.first?.hasPrefix("style.ribbon.\(key): expected \(text), found") == true, "\(found)")
        }
    }
    #expect(issues(style: ##"{"rowHeight": 22}"##).isEmpty)
    #expect(issues(style: ##"{"rowHeight": 28}"##).isEmpty)
    #expect(issues(style: ##"{"rowHeight": 21}"##) == ["style.rowHeight: expected 22 to 28, found 21"])
    #expect(issues(style: ##"{"ribbon": {"width": 140}}"##) == ["style.ribbon.width: expected 64 to 120, found 140"])
}

@Test func reportsWrongTypesWordsAndKeysWithTheirPaths() {
    #expect(
        issues(style: ##"{"iconLines": 1.5}"##)
            == ["style.iconLines: expected one of thin, standard, bold, found a number"])
    #expect(issues(style: "3") == ["style: expected an object, found a number"])
    #expect(issues(style: ##"{"ribbon": 90}"##) == ["style.ribbon: expected an object, found a number"])
    #expect(
        issues(style: ##"{"ribbon": {"width": "90"}}"##)
            == ["style.ribbon.width: expected 64 to 120, found a string"])
    #expect(issues(style: ##"{"rowHeight": true}"##) == ["style.rowHeight: expected 22 to 28, found a boolean"])
    #expect(
        issues(style: ##"{"tab": "Pill"}"##)
            == [##"style.tab: expected one of sheet, underline, pill, found "Pill""##])
    #expect(issues(style: ##"{"lines": null}"##) == ["style.lines: expected one of none, hairline, strong, found null"])
    #expect(
        issues(style: ##"{"hidden": ["search"], "ribbon": {"order": 1}, "toolbar": {"height": 60}}"##)
            == ["style.hidden: unknown key", "style.ribbon.order: unknown key", "style.toolbar.height: unknown key"])
}

@Test func reportsEveryProblemOfAStyleAtOnce() {
    let found = issues(style: ##"{"ribbon": {"width": 1, "labelSize": 99}, "tab": "x", "rowHeight": 99}"##)
    #expect(found.count == 4)
}

// MARK: - Schema

@Test func aStyleNeedsTheSecondSchema() {
    #expect(issues(style: "{}", schema: 1) == [##"style: needs "schemaVersion": 2"##])
}

@Test func anImportedThemeStaysAtTheFirstSchema() {
    let latest = Theme.supportedSchemaVersion
    #expect(latest == 1)
    #expect(issues(style: "{}", schema: 1, latest: latest) == ["style: unknown key"])
    let newer = ["schemaVersion: this theme needs a newer Note62 (this version reads 1)"]
    #expect(issues(style: ##"{"ribbon": {"width": 90}}"##, schema: 2, latest: latest) == newer)
    #expect(throws: ThemeValidationError.self) {
        try Theme(json: themeJSON(extra: ##""schemaVersion": 2, "style": {}"##))
    }
}

/// Only the reason: not also the keys and the values this version does not know.
@Test func aNewerSchemaIsTheOnlyProblemReported() {
    for version in ["3", "2.5", "1e300"] {
        let json = themeJSON(id: "Not Valid", extra: "\"schemaVersion\": \(version), \"future\": 1, \"style\": 5")
        do {
            _ = try ThemeParser.parse(json, base: .note62, latest: 2)
            Issue.record("expected an error for \(version)")
        } catch {
            #expect(
                error.issues.map(\.description)
                    == ["schemaVersion: this theme needs a newer Note62 (this version reads 2)"], "\(version)")
        }
    }
}

@Test func aSchemaThatIsNoVersionIsAnErrorBesideTheOthers() {
    for version in ["0", "-1", "0.5", "1.5", "\"2\"", "null", "true"] {
        let json = themeJSON(id: "Not Valid", extra: "\"schemaVersion\": \(version)")
        do {
            _ = try ThemeParser.parse(json, base: .note62, latest: 2)
            Issue.record("expected an error for \(version)")
        } catch {
            #expect(error.issues.map(\.path) == ["schemaVersion", "id"], "\(version)")
        }
    }
}

// MARK: - Themes of the app

/// Translating the name of a built-in theme makes a copy of it: the copy must keep the style.
@Test func theCopyOfABuiltInThemeKeepsItsStyle() throws {
    let json = themeJSON(extra: ##""schemaVersion": 2, "style": {"statusBar": "panels"}"##)
    let source = try #require(String(bytes: json, encoding: .utf8))
    #expect(Theme.builtIn(source).style.statusBar == .panels)
}
