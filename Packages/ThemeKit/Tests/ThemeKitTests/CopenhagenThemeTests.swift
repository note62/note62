import Foundation
import Testing

@testable import ThemeKit

// Copenhagen, the first theme with a `style` (docs/14, #1653).

private func colors(_ appearance: Appearance) throws -> ResolvedTokens {
    try #require(Theme.copenhagen.resolved(appearance))
}

@Test func copenhagenSetsItsShapes() {
    var expected = ThemeStyle.standard
    expected.ribbon.width = 90
    expected.ribbon.labelSize = 11
    expected.ribbon.iconSize = 18
    expected.toolbarStart = .sidebar
    expected.statusBar = .panels
    expected.selection = .stripe
    expected.newButton = .filled
    #expect(Theme.copenhagen.style == expected)
}

/// Text at 4.5 : 1 and shapes at 3 : 1, by the colors of the theme alone. The window corrects an unreadable color when
/// it draws; a theme of the app must not need that.
@Test(arguments: Appearance.allCases)
func copenhagenIsReadableWithoutACorrection(appearance: Appearance) throws {
    let colors = try colors(appearance)
    let text: [ContrastPair] = [
        ContrastPair(.railIcon, on: .railBG, in: .rail), ContrastPair(.railIconActive, on: .railActiveBG, in: .rail),
        ContrastPair(.railIconActive, on: .tabletRailActiveBG, in: .rail),
        ContrastPair(.sidebarFG, on: .sidebarBG, in: .sidebar), ContrastPair(.sectionFG, on: .sidebarBG, in: .sidebar),
        ContrastPair(.sidebarMuted, on: .sidebarBG, in: .sidebar),
        ContrastPair(.treeIcon, on: .sidebarBG, in: .sidebar),
        ContrastPair(.stateDangerText, on: .sidebarBG, in: .sidebar),
        ContrastPair(.treeSelectionFG, on: .treeSelectionBG, in: .sidebar),
        ContrastPair(.toolbarFG, on: .toolbarBG, in: .toolbar), ContrastPair(.accent, on: .toolbarBG, in: .toolbar),
        ContrastPair(.tabBarFG, on: .tabBarBG, in: .tabBar),
        ContrastPair(.tabActiveFG, on: .tabActiveBG, in: .activeTab),
        ContrastPair(.noteBarFG, on: .noteBarBG, in: .noteBar),
        ContrastPair(.noteBarIcon, on: .noteBarBG, in: .noteBar),
        ContrastPair(.text, on: .background), ContrastPair(.textMuted, on: .background),
        ContrastPair(.accent, on: .background), ContrastPair(.syntaxLink, on: .background),
        ContrastPair(.syntaxPriority, on: .background), ContrastPair(.stateDangerText, on: .background),
        ContrastPair(.text, on: .tableHeadBG), ContrastPair(.text, on: .controlSelectedBG),
        ContrastPair(.textMuted, on: .controlBG), ContrastPair(.dateFG, on: .dateBG), ContrastPair(.tagFG, on: .tagBG),
        ContrastPair(.prominentFG, on: .prominentBG), ContrastPair(.overdueFG, on: .overdueBG),
        ContrastPair(.calendarTodayFG, on: .calendarTodayBG), ContrastPair(.textMuted, on: .calendarEntryBG),
        ContrastPair(.accent, on: .calendarEntryBG), ContrastPair(.accent, on: .tableHeadBG),
        ContrastPair(.inspectorFG, on: .inspectorBG, in: .inspector),
        ContrastPair(.accent, on: .inspectorBG, in: .inspector),
        ContrastPair(.inspectorTabIcon, on: .inspectorBG, in: .inspector),
        ContrastPair(.inspectorTabIconActive, on: .inspectorTabActiveBG, in: .inspector),
        ContrastPair(.text, on: .agentComposerBG), ContrastPair(.textMuted, on: .agentComposerBG),
        ContrastPair(.statusBarFG, on: .statusBarBG, in: .statusBar),
        ContrastPair(.bottomBarIcon, on: .bottomBarBG),
        ContrastPair(.bottomBarIconActive, on: .bottomBarActiveBG, over: .bottomBarBG),
    ]
    let shapes: [ContrastPair] = [
        ContrastPair(.checkboxBorder, on: .background, minimum: 3),
        ContrastPair(.treeSelectionStripe, on: .treeSelectionBG, in: .sidebar, minimum: 3),
        ContrastPair(.tabActiveIndicator, on: .tabBarBG, in: .tabBar, minimum: 3),
        ContrastPair(.railActiveBG, on: .railBG, in: .rail, minimum: 3),
    ]
    for result in colors.contrastReport(text + shapes + ContrastPair.standard + ContrastPair.schema2) {
        let pair = "\(result.pair.foreground.rawValue) on \(result.pair.background.rawValue)"
        #expect(result.passes, "\(appearance) \(pair): \(result.ratio)")
    }
}

/// The head of a table and an entry of the calendar in the preview keep the colors of the theme; lanes and cards have the
/// colors of the frame and of the page. The muted text and the accent of the light look are a shade darker there, because
/// they have to read on the chips inside as well.
@Test(arguments: Appearance.allCases)
func theSurfacesOfThePreviewKeepTheColorsOfCopenhagen(appearance: Appearance) throws {
    let colors = try colors(appearance)
    let rules = ThemeCSS.surfaceRules(.copenhagen, appearance: appearance).split(separator: "\n")
    #expect(rules.map { $0.prefix { $0 != " " } } == ["th", ".view-entry"])
    for rule in rules {
        for (name, token) in [
            ("text", ColorToken.text), ("danger", .stateDangerText), ("chip-priority", .syntaxPriority),
            ("checkbox-border", .checkboxBorder),
        ] {
            #expect(rule.contains("--n62-\(name): \(colors[token].css);"), "\(name) in \(rule)")
        }
    }
}

/// The accent of the user moves what is green, never the orange of the prominent things.
@Test func theOrangeOfCopenhagenDoesNotFollowTheAccentOfTheUser() throws {
    let own = try #require(Theme.copenhagen.resolved(.light, accent: RGBA(hex: "#8E44AD")))
    #expect(own[.accent].hex == "#8E44AD")
    for token in [ColorToken.prominentBG, .overdueBG, .railActiveBG] { #expect(own[token].hex == "#FFC98F") }
}
