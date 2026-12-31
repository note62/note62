import Foundation
import Testing

@testable import ThemeKit

// The tokens of schema 2 (docs/14, #1643): what they are when a theme does not set them, who may set them, and the
// contrast of their pairs.

private func theme(
    light tokens: String, schema: Int = 2, latest: Int = Theme.builtInSchemaVersion
) throws(ThemeValidationError) -> Theme {
    let extra = "\"schemaVersion\": \(schema), \"tokens\": {\"light\": {\(tokens)}}"
    return try ThemeParser.parse(
        themeJSON(appearances: "[\"light\"]", extra: extra), base: Theme.note62, latest: latest)
}

private func problems(light tokens: String, schema: Int, latest: Int = Theme.builtInSchemaVersion) -> [String] {
    do {
        _ = try theme(light: tokens, schema: schema, latest: latest)
        return []
    } catch {
        return error.issues.map(\.description)
    }
}

private func colors(light tokens: String) throws -> ResolvedTokens {
    try #require(try theme(light: tokens).resolved(.light))
}

private let clear = RGBA(red: 0, green: 0, blue: 0, alpha: 0)
private let schema2 = ColorToken.allCases.filter(\.isSchema2)

// MARK: - The five themes look as before

/// What the app draws in each place today, written down once more.
private func today(_ colors: ResolvedTokens, dark: Bool) -> [ColorToken: RGBA?] {
    let page = colors[.background].withAlpha(1)
    let accent = colors[.accent]
    let readsWhite = Contrast.ratio(.white, accent.composited(over: page)) >= 4.5
    return [
        .prominentBG: accent, .prominentFG: readsWhite ? .white : .black,
        .overdueBG: RGBA(hex: "#FFB4A8"), .overdueFG: RGBA(hex: "#8A1F14"),
        .stateDanger: RGBA(hex: dark ? "#F06A5C" : "#D94A38"),
        .stateDangerText: RGBA(hex: dark ? "#FF8A7A" : "#B2382A"),
        .stateSuccess: colors[.diffAddedFG], .stateWarning: RGBA(hex: dark ? "#F6C57E" : "#8A5200"),
        .railBGEnd: colors.gradientColors(of: .rail)?.bottom ?? colors[.railBG], .tabletRailActiveBG: clear,
        .treeSelectionStripe: accent, .sectionFG: colors[.sidebarMuted],
        .inspectorBGEnd: colors[.inspectorBG], .inspectorTabActiveBG: colors[.treeSelectionBG],
        .editorHeading: colors[.text], .tableHeadBG: colors[.chrome],
        .checkboxBorder: colors[.syntaxMarker], .checkboxDone: accent,
        .calendarTodayBG: accent, .calendarTodayFG: readsWhite ? .white : .black,
        .calendarEntryBG: colors[.text].withAlpha(0.06),
        .kanbanLaneBG: colors[.chrome], .cardBG: colors[.background], .cardBorder: colors[.border],
        .controlBG: colors[.text].withAlpha(0.08), .controlSelectedBG: colors[.background],
        .fieldBG: colors[.text].withAlpha(0.08), .fieldBorder: colors[.border], .dialogBG: colors[.background],
        .menuWindowBG: colors[.sidebarBG], .menuWindowBox: menuBox(colors),
        .bottomBarBG: colors[.chrome], .bottomBarIcon: colors[.textMuted], .bottomBarIconActive: colors[.dateFG],
        .bottomBarActiveBG: clear,
    ]
}

/// The box of the menu bar window as SharedUI computed it before it was a token.
private func menuBox(_ colors: ResolvedTokens) -> RGBA {
    let grounds = colors.backgrounds(of: .sidebar)
    let middle = grounds.dropFirst().reduce(grounds[0]) { $0.mixed(with: $1, amount: 0.5) }
    let page = colors[.background].withAlpha(1)
    var color = middle.mixed(with: page, amount: 0.75)
    for step in 1...10 where grounds.contains(where: { Contrast.ratio(color, $0) < 1.03 }) {
        color = page.mixed(with: colors[.text].withAlpha(1), amount: Double(step) * 0.015)
    }
    return color
}

@Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
func theNewTokensAreTheColorsOfToday(id: String, appearance: Appearance) throws {
    let theme = try #require(Theme.builtIn.first { $0.id == id })
    // With the accent of the user as well: the tokens follow it.
    for accent in [nil, RGBA(hex: "#FFD60A"), RGBA(hex: "#8E44AD")] {
        let colors = try #require(theme.resolved(appearance, accent: accent))
        let expected = today(colors, dark: appearance == .dark)
        #expect(Set(expected.keys) == Set(schema2), "a token has no expectation")
        for token in schema2 {
            #expect(!theme.defines(token, in: appearance))
            #expect(colors[token].hex == expected[token]??.hex, "\(token.rawValue)")
        }
    }
}

@Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
func theNewPairsReadInTheBuiltInThemes(id: String, appearance: Appearance) throws {
    let theme = try #require(Theme.builtIn.first { $0.id == id })
    let colors = try #require(theme.resolved(appearance))
    for result in colors.contrastReport(ContrastPair.schema2) {
        let pair = "\(result.pair.foreground.rawValue) on \(result.pair.background.rawValue)"
        #expect(result.passes, "\(pair): \(result.ratio)")
    }
}

@Test func theNewTokensAreOutsideThePreviewAndTheReportOfAnImport() {
    #expect(schema2.count == 35)
    #expect(schema2.allSatisfy { $0.isWindowPart })
    #expect(Set(ColorToken.previewTokens).isDisjoint(with: schema2))
    for pair in ContrastPair.standard {
        #expect(!pair.foreground.isSchema2 && !pair.background.isSchema2)
    }
    // Every new color that carries text or an icon is in a pair.
    let measured = Set(ContrastPair.schema2.flatMap { [$0.foreground, $0.background] })
    let decoration: Set<ColorToken> = [.railBGEnd, .inspectorBGEnd, .cardBorder, .fieldBorder]
    #expect(Set(schema2).subtracting(measured) == decoration)
}

// MARK: - Who may set them

@Test func aThemeOfSchemaTwoSetsEveryNewToken() throws {
    for token in schema2 {
        let parts = token.rawValue.split(separator: ".")
        let json = parts.reversed().reduce("\"#123456\"") { "{\"\($1)\": \($0)}" }
        let result = try theme(light: String(json.dropFirst().dropLast()))
        #expect(result.defines(token, in: .light))
        #expect(result.resolved(.light)?[token].hex == "#123456", "\(token.rawValue)")
    }
}

@Test func schemaOneIsToldToNameSchemaTwo() {
    #expect(
        problems(light: ##""prominent": {"bg": "#FFC98F"}"##, schema: 1)
            == ["tokens.light.prominent.bg: \"prominent.bg\" needs \"schemaVersion\": 2"])
    #expect(
        problems(light: ##""accent": {"mix": ["#FFFFFF", "card.bg", 0.5]}"##, schema: 1)
            == ["tokens.light.accent.mix[1]: \"card.bg\" needs \"schemaVersion\": 2"])
}

/// An imported theme gets the messages it got before the tokens existed.
@Test func anImportedThemeDoesNotKnowTheNewTokens() {
    func imported(_ tokens: String) -> [String] {
        problems(light: tokens, schema: 1, latest: Theme.supportedSchemaVersion)
    }
    #expect(imported(##""prominent": {"bg": "#FFC98F"}"##) == ["tokens.light.prominent: unknown token"])
    #expect(imported(#""prominent": {}"#) == ["tokens.light.prominent: unknown token"])
    #expect(imported(##""rail": {"bgEnd": "#FFC98F"}"##) == ["tokens.light.rail.bgEnd: unknown token"])
    let reference = "(expected #RRGGBB or the name of a token)"
    #expect(
        imported(#""accent": "card.bg""#) == ["tokens.light.accent: unknown reference \"card.bg\" \(reference)"])
    #expect(imported(#""accent": "card""#) == ["tokens.light.accent: unknown reference \"card\" \(reference)"])
}

// MARK: - What follows what

@Test func theLabelOfAProminentButtonFollowsItsFill() throws {
    #expect(try colors(light: ##""prominent": {"bg": "#FFC98F"}"##)[.prominentFG] == .black)
    #expect(try colors(light: ##""prominent": {"bg": "#014E48"}"##)[.prominentFG] == .white)
    // A translucent fill is measured as it is drawn.
    let faint = ##""background": "#FFFFFF", "prominent": {"bg": "#00000010"}"##
    #expect(try colors(light: faint)[.prominentFG] == .black)
    let own = ##""prominent": {"bg": "#FFC98F", "fg": "#12302D"}"##
    #expect(try colors(light: own)[.prominentFG].hex == "#12302D")
}

@Test func theComputedFallbacksTakePartInTheSearchForCycles() {
    let label = #""prominent": {"bg": "prominent.fg"}"#
    #expect(problems(light: label, schema: 2).contains { $0.contains("cyclic reference") })
    let box = #""text": "menuWindow.box""#
    #expect(problems(light: box, schema: 2).contains { $0.contains("cyclic reference") })
}

@Test func theRailAndTheInspectorMayHaveAGradientOfTheirOwn() throws {
    let rail = try colors(light: ##""rail": {"bg": "#014E48", "bgEnd": "#01302C"}"##)
    #expect(rail.gradientAreas == [.rail])
    #expect(rail.gradientColors(of: .rail)?.top.hex == "#014E48")
    #expect(rail.gradientColors(of: .rail)?.bottom.hex == "#01302C")
    #expect(rail.backgrounds(of: .rail).count == 3)
    #expect(rail.gradientColors(of: .sidebar) == nil)
    let inspector = try colors(light: ##""inspector": {"bg": "#EAFCF9", "bgEnd": "#FFFFFF"}"##)
    #expect(inspector.gradientAreas == [.inspector])
    #expect(inspector.gradientColors(of: .inspector)?.bottom.hex == "#FFFFFF")
}

@Test func aRailInTheGradientOfTheSidebarEndsWithIt() throws {
    let shared = try colors(light: ##""sidebar": {"bg": "#D5EFF7", "bgEnd": "#A0C8D8"}"##)
    #expect(shared.gradientAreas == [.sidebar, .rail, .toolbar])
    #expect(shared[.railBGEnd].hex == "#A0C8D8")
    #expect(shared.gradientColors(of: .rail)?.bottom.hex == "#A0C8D8")
    // A rail with its own color is out of the gradient, and has none.
    let own = try colors(light: ##""sidebar": {"bgEnd": "#A0C8D8"}, "rail": {"bg": "#014E48"}"##)
    #expect(own[.railBGEnd].hex == "#014E48")
    #expect(own.gradientColors(of: .rail) == nil)
}

@Test func aPairMayLieOnAnotherToken() throws {
    let bar = try colors(
        light: ##""background": "#FFFFFF", "bottomBar": {"bg": "#000000", "iconActive": "#FFFFFF"}"##)
    let pair = try #require(ContrastPair.schema2.first { $0.foreground == .bottomBarIconActive })
    #expect(bar.effectiveBackground(of: pair) == .black)
    #expect(bar.contrast(of: pair).ratio > 20)
}

/// What a theme sets of the states and the chips reaches the preview; a theme that sets none has no such variable (the
/// snapshots of the built-in themes).
@Test func theCSSHasTheStatesAndTheChipsOfTheTheme() throws {
    let set = try theme(
        light: ##""state": {"dangerText": "#A82C1B"}, "overdue": {"bg": "#FFC98F", "fg": "#12302D"}"##)
    let css = try #require(ThemeCSS.render(set, appearance: .light))
    #expect(css.contains("  --n62-danger: #A82C1B;\n"))
    #expect(css.contains("  --n62-overdue-bg: #FFC98F;\n  --n62-overdue-fg: #12302D;\n"))
    #expect(!css.contains("--n62-chip-radius"))
    let capsules = try ThemeParser.parse(
        themeJSON(extra: #""schemaVersion": 2, "style": {"chips": "capsule"}"#), base: Theme.note62,
        latest: Theme.builtInSchemaVersion)
    #expect(try #require(ThemeCSS.render(capsules, appearance: .dark)).contains("  --n62-chip-radius: 999px;\n"))
}

/// The colors of the buttons made from the tokens alone (the popups of the editor).
@Test func theTokensKnowWhatTheThemeSets() throws {
    #expect(schema2.allSatisfy { Theme.note62.resolved(.light)?.sets($0) == false })
    let set = try theme(light: ##""prominent": {"bg": "#FFC98F"}"##)
    #expect(set.resolved(.light)?.sets(.prominentBG) == true && set.resolved(.light)?.sets(.prominentFG) == false)
    #expect(set.resolved(.light, accent: .black)?.sets(.prominentBG) == true)
    #expect(ColorToken.stateDanger.fixedColor(for: .dark)?.hex == "#F06A5C")
    #expect(ColorToken.stateSuccess.fixedColor(for: .dark) == nil)
}

/// The buttons made from the tokens alone get the same protection as the ones made from the palette of the window.
@Test func theButtonsOfTheTokensAreReadable() throws {
    func tokens(_ light: String) throws -> ResolvedTokens { try #require(try theme(light: light).resolved(.light)) }
    let pale = try tokens(##""prominent": {"bg": "#FFC98F", "fg": "#FFFFFF"}"##)
    #expect(AppButtonColors.prominentLabel(pale) == .black)
    let good = try tokens(##""prominent": {"bg": "#FFC98F", "fg": "#12302D"}"##)
    #expect(AppButtonColors.prominentLabel(good).hex == "#12302D")
    // A translucent fill is measured as it is drawn on the page.
    let translucent = try tokens(##""background": "#FFFFFF", "prominent": {"bg": "#00000020", "fg": "#FFFFFF"}"##)
    #expect(AppButtonColors.prominentLabel(translucent) == .black)
    for theme in Theme.ofSchemaOne {
        for appearance in Appearance.allCases {
            #expect(AppButtonColors.prominentLabel(try #require(theme.resolved(appearance))) == .white)
        }
    }
    let dark = try tokens(##""text": "#111111", "control": {"bg": "#222222"}"##)
    #expect(AppButtonColors.softFill(dark) == dark[.text].withAlpha(0.08))
    let light = try tokens(##""text": "#111111", "control": {"bg": "#EEEEEE"}"##)
    #expect(AppButtonColors.softFill(light).hex == "#EEEEEE")
}

/// The tables, the check boxes, the boards and the calendars of a note get only what the theme sets.
@Test func theCSSHasTheSurfacesOfTheTheme() throws {
    let none = try #require(ThemeCSS.render(.note62, appearance: .light))
    for name in ["table-head", "checkbox", "kanban", "card-", "calendar"] { #expect(!none.contains("--n62-\(name)")) }
    let set = try theme(
        light: ##""table": {"headBg": "#EEF5F4"}, "checkbox": {"done": "#075E57"}, "calendar": {"todayBg": "#FFC98F"}"##
    )
    let css = try #require(ThemeCSS.render(set, appearance: .light))
    #expect(css.contains("  --n62-table-head-bg: #EEF5F4;\n") && css.contains("  --n62-checkbox-done: #075E57;\n"))
    #expect(!css.contains("--n62-checkbox-border") && !css.contains("--n62-kanban"))
    // The number of today comes with its fill.
    #expect(css.contains("  --n62-calendar-today-bg: #FFC98F;\n  --n62-calendar-today-fg: #000000;\n"))
}

/// The texts, the chips and the check boxes on a surface the theme colors read on it, also in the preview: a dark card in a
/// light theme, a card of the page on a dark lane, a pale fill of a finished check box.
@Test func theTextsOfThePreviewReadOnTheSurfacesOfTheTheme() throws {
    for theme in Theme.ofSchemaOne {
        for look in Appearance.allCases { #expect(ThemeCSS.surfaceRules(theme, appearance: look).isEmpty) }
    }
    func css(_ tokens: String) throws -> String {
        let page = ##""background": "#FFFFFF", "text": "#1F2329", "##
        return ThemeCSS.surfaceRules(try theme(light: page + tokens), appearance: .light)
    }
    func color(_ name: String, in element: String, _ css: String) throws -> RGBA {
        let rule = try #require(css.split(separator: "\n").first { $0.hasPrefix("\(element) {") })
        let value = try #require(rule.components(separatedBy: "--n62-\(name): ").dropFirst().first)
        return try #require(RGBA(hex: String(value.prefix { $0 != ";" })))
    }
    let dark = try css(
        ##""table": {"headBg": "#101010"}, "kanban": {"laneBg": "#12302D"}, "card": {"bg": "#202020"}, "##
            + ##""calendar": {"entryBg": "#3A1010"}, "checkbox": {"border": "#303030"}"##)
    for (element, hex) in [
        ("th", "#101010"), (".view-lane", "#12302D"), (".view-card", "#202020"), (".view-entry", "#3A1010"),
    ] {
        let ground = try #require(RGBA(hex: hex))
        let chip = try color("chrome", in: element, dark)
        for name in ["text", "text-muted", "accent", "danger", "chip-priority"] {
            let text = try color(name, in: element, dark)
            #expect(Contrast.ratio(text, ground) >= 4.5 && Contrast.ratio(text, chip) >= 4.5, "\(element) \(name)")
        }
        #expect(Contrast.ratio(try color("checkbox-border", in: element, dark), ground) >= 2.4, "\(element)")
    }
    // Only the lane is colored: the card on it has the colors of the page.
    let lane = try css(##""kanban": {"laneBg": "#12302D"}"##)
    #expect(try color("text", in: ".view-card", lane).hex == "#1F2329")
    #expect(!lane.contains("th {") && !lane.contains(".view-entry {"))
    // The finished check box in a dark card: its fill is the accent as the card has it.
    let card = try css(##""accent": "#075E57", "card": {"bg": "#202020"}"##)
    let fill = try color("accent", in: ".view-card", card)
    #expect(Contrast.ratio(try color("checkbox-mark", in: ".view-card", card), fill) >= 4.5)
    // The mark and the number of today on pale fills.
    let paleTheme = try theme(
        light:
            ##""background": "#FFFFFF", "checkbox": {"done": "#FFE0B0"}, "calendar": {"todayBg": "#FFC98F", "todayFg": "#FFFFFF"}"##
    )
    let pale = try #require(ThemeCSS.render(paleTheme, appearance: .light))
    #expect(
        pale.contains("  --n62-checkbox-mark: #000000;\n") && pale.contains("  --n62-calendar-today-fg: #000000;\n"))
}

/// The look of callouts: `style.callout`, unless the theme has the option for it.
@Test func theCalloutOfTheStyleGivesWayToTheOption() throws {
    let stripe = #""schemaVersion": 2, "style": {"callout": "stripe"}"#
    func css(_ extra: String) throws -> String {
        let theme = try ThemeParser.parse(
            themeJSON(extra: extra), base: Theme.note62, latest: Theme.builtInSchemaVersion)
        return try #require(ThemeCSS.render(theme, appearance: .light))
    }
    #expect(try css(stripe).contains("  --n62-opt-callout-stripe: 1;\n"))
    let option = #", "options": [{"id": "calloutStripe", "type": "toggle", "label": "Stripe", "default": false}]"#
    let chosen = try css(stripe + option)
    #expect(chosen.contains("  --n62-opt-callout-stripe: 0;\n") && !chosen.contains("callout-stripe: 1"))
    #expect(try !css(#""schemaVersion": 2"#).contains("callout-stripe"))
}
