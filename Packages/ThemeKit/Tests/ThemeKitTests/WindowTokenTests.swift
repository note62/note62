import Foundation
import Testing

@testable import ThemeKit

private func theme(light tokens: String) throws -> Theme {
    try Theme(json: themeJSON(appearances: "[\"light\"]", extra: "\"tokens\": {\"light\": {\(tokens)}}"))
}

private func hex(_ theme: Theme, _ token: ColorToken, fallbackChrome: RGBA? = nil) -> String? {
    theme.resolved(.light, fallbackChrome: fallbackChrome)?[token].hex
}

/// Whether a theme sets none of the window tokens (then it must look as the window did before them).
private func setsNoWindowToken(_ theme: Theme, _ appearance: Appearance) -> Bool {
    !ColorToken.allCases.contains { $0.isWindowPart && theme.defines($0, in: appearance) }
}

@Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
func aThemeWithoutWindowTokensKeepsTheLookOfTheWindowBeforeThem(id: String, appearance: Appearance) throws {
    let theme = try #require(Theme.builtIn.first { $0.id == id })
    guard setsNoWindowToken(theme, appearance) else { return }
    let colors = try #require(theme.resolved(appearance))
    let dark = appearance == .dark
    // What the window used before the tokens existed (docs/09, ThemePalette): chrome for the bars, text and muted
    // text, the `date` colors for the selected row, 6 % of the text for the hover, the diff colors fixed per
    // appearance.
    let expected: [ColorToken: RGBA?] = [
        .railBG: colors[.chrome], .railIcon: colors[.textMuted], .railIconActive: colors[.dateFG],
        .railActiveBG: colors[.dateBG],
        .toolbarBG: colors[.chrome], .toolbarFG: colors[.textMuted],
        .sidebarBG: colors[.chrome], .sidebarBGEnd: colors[.chrome], .sidebarFG: colors[.text],
        .sidebarMuted: colors[.textMuted],
        .treeFolder: colors[.text], .treeFile: colors[.text], .treeDimFolder: colors[.text].withAlpha(0.55),
        .treeIcon: colors[.textMuted], .treeSelectionBG: colors[.dateBG], .treeSelectionFG: colors[.dateFG],
        .hoverBG: colors[.text].withAlpha(0.06),
        .tabBarBG: colors[.chrome], .tabBarFG: colors[.textMuted],
        .tabActiveBG: colors[.background], .tabActiveFG: colors[.text],
        .tabActiveIndicator: RGBA(red: 0, green: 0, blue: 0, alpha: 0),
        .noteBarBG: colors[.background], .noteBarFG: colors[.textMuted], .noteBarIcon: colors[.textMuted],
        .inspectorBG: colors[.chrome].withAlpha(0.5), .inspectorFG: colors[.text],
        .inspectorTabIcon: colors[.textMuted],
        .inspectorTabIconActive: colors[.dateFG],
        .agentUserBG: colors[.text], .agentUserFG: colors[.background], .agentComposerBG: colors[.background],
        .agentComposerBorder: colors[.border],
        .statusBarBG: colors[.chrome], .statusBarFG: colors[.textMuted], .statusBarIcon: colors[.textMuted],
        .divider: colors[.border],
        .diffAddedBG: RGBA(hex: dark ? "#1B3A28" : "#E9F7EE"), .diffAddedFG: RGBA(hex: dark ? "#7DD99E" : "#1E6B3A"),
        .diffRemovedBG: RGBA(hex: dark ? "#452323" : "#FDECEC"),
        .diffRemovedFG: RGBA(hex: dark ? "#FFA1A1" : "#9B1C1C"),
    ]
    // The tokens of schema 2 have a test of their own (SchemaTwoTokenTests).
    let windowTokens = ColorToken.allCases.filter { $0.isWindowPart && !$0.isSchema2 }
    #expect(Set(expected.keys) == Set(windowTokens), "a window token has no expectation")
    for token in windowTokens {
        #expect(colors[token].hex == expected[token]??.hex, "\(id) \(appearance) \(token.rawValue)")
    }
}

@Test func theDefaultThemeLightWindowTokensAreFixed() throws {
    // The literal values of the default theme (a snapshot): a change of a fallback shows here.
    let colors = try #require(Theme.note62.resolved(.light))
    #expect(colors[.sidebarBG].hex == "#F6F7F9")
    #expect(colors[.sidebarFG].hex == "#1F2329")
    #expect(colors[.treeSelectionBG].hex == "#E8F0FE")
    #expect(colors[.treeSelectionFG].hex == "#1A5BC4")
    #expect(colors[.statusBarBG].hex == "#F6F7F9")
    #expect(colors[.statusBarFG].hex == "#5B6270")
    #expect(colors[.divider].hex == "#E4E7EC")
    #expect(colors[.hoverBG].hex == "#1F23290F")
    #expect(colors[.tabActiveBG].hex == "#FFFFFF")
    #expect(colors[.diffAddedBG].hex == "#E9F7EE")
}

@Test func theWindowTokensAreTheLastOnesOfTheEnum() {
    // `isWindowPart` is a list: a token added after `railBG` must be added to it, a token before must not be.
    let cases = ColorToken.allCases
    let start = cases.firstIndex(of: .railBG) ?? 0
    for (index, token) in cases.enumerated() { #expect(token.isWindowPart == (index >= start), "\(token.rawValue)") }
}

@Test func windowTokensAreNotInThePreviewCSS() throws {
    let css = try #require(ThemeCSS.render(Theme.note62, appearance: .light))
    for token in ColorToken.allCases where token.isWindowPart { #expect(!css.contains(token.cssName + ":")) }
    #expect(Theme.note62.resolved(.light)?.all.count == ColorToken.previewTokens.count)
}

@Test func theFallbackFollowsTheGeneralTokensOfAUserTheme() throws {
    let result = try theme(light: ##""chrome": "#112233", "text": "#445566", "textMuted": "#778899""##)
    #expect(hex(result, .sidebarBG) == "#112233")
    #expect(hex(result, .statusBarBG) == "#112233")
    #expect(hex(result, .sidebarFG) == "#445566")
    // The chain: the tree takes the sidebar, which takes the general token.
    #expect(hex(result, .treeFolder) == "#445566")
    #expect(hex(result, .treeIcon) == "#778899")
    #expect(!result.defines(.sidebarBG, in: .light))
}

/// The top bar over the rail and the sidebar (issue #920): its own color when the theme sets one, else the sidebar's,
/// so that it is one color even when the rail has another.
@Test func theToolbarTakesItsOwnColorOrTheSidebarsNeverTheRails() throws {
    let plain = try theme(light: ##""rail": {"bg": "#7030A0"}, "sidebar": {"bg": "#F8C8DC", "muted": "#553344"}"##)
    #expect(hex(plain, .toolbarBG) == "#F8C8DC")
    #expect(hex(plain, .toolbarFG) == "#553344")
    #expect(hex(plain, .railBG) == "#7030A0")
    #expect(!plain.defines(.toolbarBG, in: .light))
    let own = try theme(
        light:
            ##""rail": {"bg": "#7030A0"}, "sidebar": {"bg": "#F8C8DC"}, "toolbar": {"bg": "#202020", "fg": "#EEEEEE"}"##
    )
    #expect(hex(own, .toolbarBG) == "#202020")
    #expect(hex(own, .toolbarFG) == "#EEEEEE")
    #expect(hex(own, .sidebarBG) == "#F8C8DC")
    #expect(own.defines(.toolbarBG, in: .light) && own.defines(.toolbarFG, in: .light))
    #expect(ColorToken.toolbarBG.isWindowPart && ColorToken.toolbarFG.isWindowPart)
    #expect(try #require(Theme.note62.resolved(.light))[.toolbarBG].hex == "#F6F7F9")
}

@Test func theToolbarPairIsCheckedInItsOwnArea() throws {
    let pair = try #require(ContrastPair.windowParts.first { $0.foreground == .toolbarFG })
    #expect(pair.background == .toolbarBG && pair.area == .toolbar)
    #expect(WindowArea.toolbar.backgroundToken == .toolbarBG)
    let result = try theme(light: ##""toolbar": {"bg": "#FFFFFF", "fg": "#EEEEEE"}"##)
    let colors = try #require(result.resolved(.light))
    #expect(!colors.contrast(of: pair).passes)
    #expect(colors.contrastReport().filter { !$0.passes }.map(\.pair.foreground).contains(.toolbarFG))
}

@Test func aSpecificTokenWinsAndItsDependentsFollow() throws {
    let result = try theme(light: ##""sidebar": {"fg": "#102030"}, "tree": {"file": "#AABBCC"}"##)
    #expect(hex(result, .sidebarFG) == "#102030")
    #expect(hex(result, .treeFolder) == "#102030")
    #expect(hex(result, .treeFile) == "#AABBCC")
    #expect(result.defines(.treeFile, in: .light))
    #expect(!result.defines(.treeFolder, in: .light))
}

@Test func nestedKeysReferencesAndTheAccentWork() throws {
    let result = try theme(
        light: ##"""
            "accent": "#1F6FEB",
            "tree": {"selection": {"bg": "accent", "fg": "#FFFFFF"}},
            "statusBar": {"bg": "#1F3A63", "fg": "tree.selection.fg"},
            "tab": {"active": {"indicator": "accent"}}
            """##)
    #expect(hex(result, .treeSelectionBG) == "#1F6FEB")
    #expect(hex(result, .statusBarFG) == "#FFFFFF")
    // The selected icon of the rail follows the selected row.
    #expect(hex(result, .railActiveBG) == "#1F6FEB")
    #expect(hex(result, .tabActiveIndicator) == "#1F6FEB")
    let accent = RGBA(hex: "#FF0000")
    #expect(result.resolved(.light, accent: accent)?[.treeSelectionBG].hex == "#FF0000")
}

@Test func theTintedChromeShowsThroughTheFallbacksOnly() throws {
    let result = try theme(light: ##""chrome": "#112233", "statusBar": {"bg": "#000000"}"##)
    let tint = try #require(RGBA(hex: "#203040"))
    #expect(hex(result, .sidebarBG, fallbackChrome: tint) == "#203040")
    #expect(hex(result, .railBG, fallbackChrome: tint) == "#203040")
    #expect(hex(result, .inspectorBG, fallbackChrome: tint) == "#20304080")
    // A token the theme sets itself is not tinted, and the general `chrome` token stays as it is.
    #expect(hex(result, .statusBarBG, fallbackChrome: tint) == "#000000")
    #expect(hex(result, .chrome, fallbackChrome: tint) == "#112233")
}

@Test func unknownWindowKeysAndGroupsAreErrors() {
    let found = issues(
        extra:
            ##"""
            "tokens": {"light": {"tree": {"selection": {"bgg": "#FFFFFF"}, "nope": "#000000"},
                                 "rail": "#000000", "statusBar": {"bg": "tree.selection"}}}
            """##
    )
    #expect(found.contains { $0.path == "tokens.light.tree.selection.bgg" && $0.message.contains("unknown token") })
    #expect(found.contains { $0.path == "tokens.light.tree.nope" && $0.message.contains("unknown token") })
    #expect(found.contains { $0.path == "tokens.light.rail" && $0.message.contains("object") })
    #expect(found.contains { $0.path == "tokens.light.statusBar.bg" && $0.message.contains("group") })
}

@Test func windowTokensCanFormACycleAndItIsReported() {
    let found = issues(
        extra: ##""tokens": {"light": {"sidebar": {"bg": "tree.file"}, "tree": {"file": "sidebar.bg"}}}"##)
    #expect(found.contains { $0.message.contains("cyclic reference") })
}

@Test func contrastOfTheWindowPairsIsCheckedForTheBuiltInThemes() throws {
    for theme in Theme.builtIn {
        for appearance in theme.appearances {
            let colors = try #require(theme.resolved(appearance))
            for result in colors.contrastReport(ContrastPair.windowParts) {
                #expect(
                    result.passes,
                    "\(theme.id) \(appearance) \(result.pair.foreground.rawValue) on \(result.pair.background.rawValue): \(result.ratio)"
                )
            }
        }
    }
}

@Test func theExampleOfTheDocumentationLoads() throws {
    let json = ##"""
        {
          "id": "blue-status", "name": "Blue status", "version": "1.0.0", "appearances": ["light"],
          "tokens": {
            "light": {
              "statusBar": { "bg": "#D6E4F7", "fg": "#1F3A63" },
              "tree": { "selection": { "bg": "#D1D7E3", "fg": "#2452B8" } }
            }
          }
        }
        """##
    let result = try Theme(json: Data(json.utf8))
    #expect(hex(result, .statusBarBG) == "#D6E4F7")
    #expect(hex(result, .sidebarBG) == Theme.note62.resolved(.light)?[.chrome].hex)
}

@Test func aTranslucentSelectionIsMeasuredOverTheAreaItLiesOn() throws {
    // A white 30 % selection with white text: over the white page it would vanish, over the black sidebar it is a
    // gray tile with readable text.
    let result = try theme(
        light: ##"""
            "background": "#FFFFFF",
            "sidebar": {"bg": "#000000"},
            "tree": {"selection": {"bg": {"alpha": ["#FFFFFF", 0.3]}, "fg": "#FFFFFF"}}
            """##)
    let colors = try #require(result.resolved(.light))
    let onSidebar = ContrastPair(.treeSelectionFG, on: .treeSelectionBG, in: .sidebar)
    let onPage = ContrastPair(.treeSelectionFG, on: .treeSelectionBG)
    #expect(colors.contrast(of: onSidebar).ratio > 4.5)
    #expect(colors.contrast(of: onPage).ratio < 1.5)
    func area(of foreground: ColorToken) -> WindowArea? {
        ContrastPair.windowParts.first { $0.foreground == foreground }?.area
    }
    #expect(area(of: .treeSelectionFG) == .sidebar)
    #expect(area(of: .inspectorTabIconActive) == .inspector)
    #expect(area(of: .railIconActive) == .rail)
}

/// The active tab is drawn in the bar of the tabs, not on the page: a transparent tab with black text on a black bar
/// is 1 : 1 (over the white page it would have been reported as 21 : 1).
@Test func theActiveTabIsMeasuredOverTheBarOfTheTabs() throws {
    let result = try theme(
        light:
            ##""background": "#FFFFFF", "tabBar": {"bg": "#000000"}, "tab": {"active": {"bg": "#00000000", "fg": "#000000"}}"##
    )
    let colors = try #require(result.resolved(.light))
    let pair = try #require(ContrastPair.windowParts.first { $0.foreground == .tabActiveFG })
    #expect(colors.effectiveBackground(of: pair) == RGBA(red: 0, green: 0, blue: 0))
    #expect(colors.contrast(of: pair).ratio < 1.5)
    #expect(!colors.contrastReport().filter { $0.pair.foreground == .tabActiveFG }.allSatisfy { $0.passes })
}

/// Every part declares its parent once: the active tab lies in the bar of the tabs, the rest on the window.
@Test func theHierarchyOfThePartsIsDeclaredOnce() {
    #expect(WindowArea.activeTab.parent == .tabBar)
    for area in WindowArea.allCases where area != .activeTab { #expect(area.parent == nil, "\(area)") }
    // Every pair of a part of the window names its part: nothing is measured over the page by default.
    // The diff lies on the cards of the page, the rest of the agent panel in the inspector.
    let pagePairs: Set<ColorToken> = [.diffAddedFG, .diffRemovedFG]
    for pair in ContrastPair.windowParts where pair.area == nil {
        #expect(pagePairs.contains(pair.foreground), "\(pair.foreground) has no part")
    }
}

/// The bubble of the user of the agent panel lies in the inspector: a transparent bubble over a black panel with black
/// text is 1 : 1 (over the white page it would have been 21 : 1). Every pair of the panel names the inspector.
@Test func theBubbleOfTheUserIsMeasuredOverTheInspector() throws {
    let result = try theme(
        light:
            ##""background": "#FFFFFF", "inspector": {"bg": "#000000"}, "agent": {"userBg": "#00000000", "userFg": "#000000"}"##
    )
    let colors = try #require(result.resolved(.light))
    let pair = try #require(ContrastPair.windowParts.first { $0.foreground == .agentUserFG })
    #expect(pair.area == .inspector)
    #expect(colors.effectiveBackground(of: pair) == RGBA(red: 0, green: 0, blue: 0))
    #expect(colors.contrast(of: pair).ratio < 1.5)
    // Everything the panel draws on a background of its own is in the inspector; the diff is on the cards of the page.
    for pair in ContrastPair.windowParts
    where [.agentUserFG, .inspectorFG, .inspectorTabIcon].contains(pair.foreground) {
        #expect(pair.area == .inspector, "\(pair.foreground)")
    }
}

@Test(arguments: Appearance.allCases)
func theModernThemeHasAGrayFrameABrightPageAndABlueStatusBar(appearance: Appearance) throws {
    let colors = try #require(Theme.studio.resolved(appearance))
    let dark = appearance == .dark
    // The values read from the screenshots of the owner (issue #641).
    #expect(colors[.chrome].hex == (dark ? "#3E3E3E" : "#E4E4E4"))
    #expect(colors[.background].hex == (dark ? "#252525" : "#FFFFFF"))
    #expect(colors[.text].hex == (dark ? "#E1E1E1" : "#2D2D2D"))
    #expect(colors[.hoverBG].hex == (dark ? "#4E4E4E" : "#D8D8D8"))
    #expect(colors[.railActiveBG].hex == colors[.hoverBG].hex)
    #expect(colors[.treeSelectionBG].hex == (dark ? "#434D5F" : "#D1D7E3"))
    #expect(colors[.treeDimFolder].hex == (dark ? "#7D7D7D" : "#ACACAC"))
    #expect(colors[.statusBarBG].hex == (dark ? "#364964" : "#2F5DA8"))
    #expect(colors[.statusBarFG].hex == "#FFFFFF")
    // The frame is one gray: the rail, the sidebar, the tabs and the panel on the right; the page is the card.
    for token in [ColorToken.railBG, .sidebarBG, .tabBarBG, .inspectorBG] { #expect(colors[token] == colors[.chrome]) }
    for token in [ColorToken.tabActiveBG, .noteBarBG, .agentComposerBG] {
        #expect(colors[token] == colors[.background])
    }
}

@Test(arguments: Appearance.allCases)
func theModernThemeHasAccentTreeIconsTabLineAndStatusBar(appearance: Appearance) throws {
    let colors = try #require(Theme.studio.resolved(appearance))
    #expect(colors[.tabActiveIndicator] == colors[.accent])
    #expect(colors[.treeIcon] == colors[.accent])
    #expect(colors[.tabActiveBG] == colors[.background])
    if appearance == .light {
        #expect(colors[.statusBarBG] == colors[.accent])
    } else {
        // A darker shade of the same blue, so the bar does not glare at night.
        #expect(Contrast.ratio(colors[.statusBarBG], .black) < Contrast.ratio(colors[.accent], .black))
    }
    // The other built-in themes keep the transparent default; Lisbon and the themes of schema 2 draw the stripe too.
    for theme in Theme.builtIn where theme.schemaVersion == 1 && !["studio", "ocean"].contains(theme.id) {
        #expect(try #require(theme.resolved(appearance))[.tabActiveIndicator].alpha == 0, "\(theme.id)")
    }
}

@Test(arguments: Appearance.allCases)
func theModernThemeKeepsTheContrastOfTheStatusBarAndTheCard(appearance: Appearance) throws {
    let colors = try #require(Theme.studio.resolved(appearance))
    for pair in [
        ContrastPair(.statusBarFG, on: .statusBarBG), ContrastPair(.statusBarIcon, on: .statusBarBG),
        ContrastPair(.text, on: .background), ContrastPair(.noteBarFG, on: .noteBarBG),
    ] {
        #expect(colors.contrast(of: pair).passes, "\(appearance) \(pair.foreground.rawValue)")
    }
}

@Test(arguments: Appearance.allCases)
func theBadgesOnTheModernStatusBarAreReadable(appearance: Appearance) throws {
    // The indexing badge and the syncing button on the bar: its text at 12 % over its background (ThemePalette).
    let colors = try #require(Theme.studio.resolved(appearance))
    let chip = colors[.statusBarFG].withAlpha(0.12).composited(over: colors[.statusBarBG])
    #expect(Contrast.ratio(colors[.statusBarFG], chip) >= Contrast.aaNormalText, "\(appearance)")
}

@Test func aLowContrastWindowPairIsReported() throws {
    let result = try theme(light: ##""statusBar": {"bg": "#FFFFFF", "fg": "#EEEEEE"}"##)
    let colors = try #require(result.resolved(.light))
    let failing = colors.contrastReport().filter { !$0.passes }.map(\.pair.foreground)
    #expect(failing.contains(.statusBarFG))
}

/// `statusBar.border` is gone (#944): the line over the status bar is the divider. A custom theme that still sets it
/// loads without an issue and the value is ignored.
@Test func theRetiredStatusBarBorderIsIgnored() throws {
    let result = try theme(light: ##""statusBar": {"bg": "#D6E4F7", "border": "#FF0000"}"##)
    let colors = try #require(result.resolved(.light))
    #expect(colors[.statusBarBG].hex == "#D6E4F7")
    #expect(colors[.divider] == colors[.border])
    #expect(!ColorToken.allCases.contains { $0.rawValue == "statusBar.border" })
}

// MARK: - Berlin: the dark status bar follows the accent (#1071)

private let modernDarkAccents = ["#81A9E2", "#2E9E5B", "#E07A1F", "#FFD60A", "#F4A6C8"]

/// The dark status bar of Berlin is the user's accent mixed 45 % with black, not a fixed blue.
@Test(arguments: modernDarkAccents)
func modernDarkStatusBarFollowsTheUserAccent(accentHex: String) throws {
    let accent = try #require(RGBA(hex: accentHex))
    let studio = try #require(Theme.builtIn.first { $0.id == "studio" })
    let colors = try #require(studio.resolved(.dark, accent: accent))
    #expect(colors[.statusBarBG].hex == accent.mixed(with: .black, amount: 0.45).hex)
    #expect(colors[.statusBarFG].hex == "#FFFFFF")
}

/// White text on that bar reaches AA for the theme accent and for light and saturated user accents.
@Test(arguments: modernDarkAccents)
func modernDarkStatusBarKeepsWhiteTextReadable(accentHex: String) throws {
    let accent = try #require(RGBA(hex: accentHex))
    let studio = try #require(Theme.builtIn.first { $0.id == "studio" })
    let colors = try #require(studio.resolved(.dark, accent: accent))
    let ratio = Contrast.ratio(colors[.statusBarFG], colors[.statusBarBG])
    #expect(ratio >= Contrast.aaNormalText, "\(accentHex): \(ratio)")
}
