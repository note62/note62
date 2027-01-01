import Foundation
import Testing

@testable import ThemeKit

// MARK: - Snapshots of the built-in themes

/// Compares `actual` with `Snapshots/<name>.css`. Run with `UPDATE_SNAPSHOTS=1` to rewrite the files.
private func expectSnapshot(_ actual: String, named name: String) throws {
    if ProcessInfo.processInfo.environment["UPDATE_SNAPSHOTS"] == "1" {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Snapshots/\(name).css")
        try actual.write(to: source, atomically: true, encoding: .utf8)
        return
    }
    let url = try #require(
        Bundle.module.url(forResource: name, withExtension: "css", subdirectory: "Snapshots"),
        "missing snapshot \(name)")
    let expected = try String(contentsOf: url, encoding: .utf8)
    #expect(actual == expected, "snapshot \(name) differs (UPDATE_SNAPSHOTS=1 rewrites it)")
}

@Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
func builtInThemeCSSMatchesSnapshot(id: String, appearance: Appearance) throws {
    let theme = try #require(Theme.builtIn.first { $0.id == id })
    let css = try #require(ThemeCSS.render(theme, appearance: appearance))
    try expectSnapshot(css, named: "\(id).\(appearance.rawValue)")
}

@Test func cssIsDeterministic() {
    let first = ThemeCSS.render(Theme.note62, appearance: .dark)
    for _ in 0..<5 { #expect(ThemeCSS.render(Theme.note62, appearance: .dark) == first) }
}

@Test func cssHasAVariableForEveryTokenInOrder() throws {
    let css = try #require(ThemeCSS.render(Theme.note62, appearance: .light))
    var lastIndex = css.startIndex
    for token in ColorToken.previewTokens {
        let range = try #require(css.range(of: "  \(token.cssName): "), "\(token)")
        #expect(range.lowerBound > lastIndex || token == .accent)
        lastIndex = range.lowerBound
    }
    #expect(css.hasPrefix(":root {\n  color-scheme: light;\n"))
    #expect(css.hasSuffix("}\n"))
}

@Test func cssNamesAreKebabCase() {
    #expect(ColorToken.textMuted.cssName == "--n62-text-muted")
    #expect(ColorToken.tagFG.cssName == "--n62-tag-fg")
    #expect(ColorToken.syntaxLinkTarget.cssName == "--n62-syntax-link-target")
    #expect(ColorToken.syntaxBlockId.cssName == "--n62-syntax-block-id")
    #expect(Set(ColorToken.allCases.map(\.cssName)).count == ColorToken.allCases.count)
}

@Test func cssForUnsupportedAppearanceIsNil() throws {
    let lightOnly = try Theme(json: themeJSON(appearances: "[\"light\"]"))
    #expect(ThemeCSS.render(lightOnly, appearance: .dark) == nil)
    #expect(ThemeCSS.render(lightOnly, appearance: .light) != nil)
}

@Test func cssAppliesAccentAndOptions() throws {
    let theme = try Theme(
        json: themeJSON(
            extra: """
                "options": [
                  {"id": "tintedChrome", "label": "T", "type": "toggle", "default": false},
                  {"id": "chromeAmount", "label": "C", "type": "slider", "min": 0, "max": 0.3, "default": 0.1},
                  {"id": "headingRule", "label": "H", "type": "toggle", "default": true}
                ]
                """))
    let css = try #require(
        ThemeCSS.render(
            theme, appearance: .light, accent: RGBA(hex: "#C2410C"),
            options: ["tintedChrome": .bool(false), "chromeAmount": .number(0.125), "headingRule": .string("bad")]))
    #expect(css.contains("  --n62-accent: #C2410C;\n"))
    #expect(css.contains("  --n62-opt-tinted-chrome: 0;\n"))
    #expect(css.contains("  --n62-opt-chrome-amount: 0.125;\n"))
    #expect(css.contains("  --n62-opt-heading-rule: 1;\n"))  // wrong type: the default
    #expect(!css.contains("dim-folders"))
}

@Test func builtInThemesKeepTheirFormerOptionValues() throws {
    // What the options of the built-in themes were by default before they became fixed by the themes.
    let expected: [String: [String]] = [
        "note62": ["tinted-chrome: 0", "chrome-amount: 0.1"],
        "paper": [],
        "high-contrast": [],
        "studio": ["callout-stripe: 1"],
        "ocean": [],
        "copenhagen": [],
        "rio": [],
        "boston": [],
        "marrakesh": [],
        "prague": [],
        "reykjavik": [],
    ]
    for theme in Theme.builtIn {
        for appearance in Appearance.allCases {
            let css = try #require(ThemeCSS.render(theme, appearance: appearance))
            let found = css.split(separator: "\n").filter { $0.contains("--n62-opt-") }
                .map { $0.replacingOccurrences(of: "  --n62-opt-", with: "").dropLast() }
            #expect(found.map(String.init) == expected[theme.id], "\(theme.id) \(appearance)")
        }
    }
}

@Test func aUserThemeChoosesTheCalloutLookByTheOptionCalloutStripe() throws {
    let theme = try Theme(
        json: themeJSON(
            extra: """
                "options": [{"id": "calloutStripe", "label": "S", "type": "toggle", "default": true}]
                """))
    let stripe = try #require(ThemeCSS.render(theme, appearance: .light))
    #expect(stripe.contains("  --n62-opt-callout-stripe: 1;\n"))
    let frame = try #require(ThemeCSS.render(theme, appearance: .dark, options: ["calloutStripe": .bool(false)]))
    #expect(frame.contains("  --n62-opt-callout-stripe: 0;\n"))
}

@Test func aUserThemeNamedLikeABuiltInOneFixesNothing() throws {
    let css = try #require(ThemeCSS.render(try Theme(json: themeJSON(id: "paper")), appearance: .light))
    #expect(!css.contains("--n62-opt-"))
}

@Test func translucentColorsUseRgba() throws {
    let css = try #require(ThemeCSS.render(Theme.note62, appearance: .light))
    #expect(css.contains("  --n62-selection: rgba(31, 111, 235, 0.25);\n"))
}

@Test func selectorIsSanitized() throws {
    let custom = try #require(ThemeCSS.render(Theme.note62, appearance: .light, selector: "[data-n62=\"x\"] .a"))
    #expect(custom.hasPrefix("[data-n62=\"x\"] .a {\n"))
    for bad in ["", "a { b: c }", "a; b", "a</style>", "a\nb", "/* x */", "a\\b"] {
        let css = try #require(ThemeCSS.render(Theme.note62, appearance: .light, selector: bad))
        #expect(css.hasPrefix(":root {\n"), "\(bad)")
    }
}

// MARK: - Formatting and escaping

@Test func numbersAreFormattedWithoutLocale() {
    #expect(ThemeCSS.formatNumber(0.15) == "0.15")
    #expect(ThemeCSS.formatNumber(700) == "700")
    #expect(ThemeCSS.formatNumber(-0.5) == "-0.5")
    #expect(ThemeCSS.formatNumber(1.0 / 3.0) == "0.3333")
    #expect(ThemeCSS.formatNumber(0.00004) == "0")
    #expect(ThemeCSS.formatNumber(-0.00004) == "0")
    #expect(ThemeCSS.formatNumber(0.0001) == "0.0001")
    #expect(ThemeCSS.formatNumber(12.5) == "12.5")
    #expect(ThemeCSS.formatNumber(.nan) == "0")
    #expect(ThemeCSS.formatNumber(.infinity) == "0")
    #expect(ThemeCSS.formatNumber(1e300) == "1000000000000")
}

@Test func stringsAreEscaped() {
    #expect(ThemeCSS.quotedString("Inter") == "\"Inter\"")
    #expect(ThemeCSS.quotedString("a\"b\\c") == "\"a\\\"b\\\\c\"")
    #expect(ThemeCSS.quotedString("</style><script>") == "\"\\3c /style\\3e \\3c script\\3e \"")
    #expect(ThemeCSS.quotedString("a\nb") == "\"a\\a b\"")
    #expect(ThemeCSS.quotedString("Štěpánek") == "\"Štěpánek\"")
    #expect(ThemeCSS.quotedString("a;}b{") == "\"a;}b{\"")
}

@Test func fontsAreEmittedAsSafeStacks() throws {
    let theme = try Theme(
        json: themeJSON(
            extra: ##""fonts": {"ui": "Evil\"; } body { x: y", "editor": "JetBrains Mono", "preview": "system-serif"}"##
        ))
    let css = try #require(ThemeCSS.render(theme, appearance: .light))
    #expect(css.contains("  --n62-font-ui: \"Evil\\\"; } body { x: y\", sans-serif;\n"))
    #expect(css.contains("  --n62-font-editor: \"JetBrains Mono\", monospace;\n"))
    #expect(css.contains("  --n62-font-preview: ui-serif, \"New York\", Georgia, serif;\n"))
}

@Test func selectOptionValuesAreEscaped() throws {
    let theme = try Theme(
        json: themeJSON(
            extra:
                ##""options": [{"id": "mode", "label": "M", "type": "select", "choices": [{"id": "a", "label": "A"}], "default": "a"}]"##
        ))
    let css = try #require(ThemeCSS.render(theme, appearance: .light))
    #expect(css.contains("  --n62-opt-mode: \"a\";\n"))
}
