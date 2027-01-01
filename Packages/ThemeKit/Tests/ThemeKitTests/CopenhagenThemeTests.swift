import Foundation
import Testing

@testable import ThemeKit

// The themes with a `style` (docs/14): Copenhagen (#1653), Rio (#1678) and the cities of #1701.

private let themes = [Theme.copenhagen, .rio, .boston, .marrakesh, .prague, .reykjavik]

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

@Test func rioHasTheShapesOfCopenhagenWithThickerIcons() {
    var expected = Theme.copenhagen.style
    expected.iconLines = .bold
    #expect(Theme.rio.style == expected)
    #expect(Theme.copenhagen.style.iconLines != .bold)
}

/// The active item of the ribbon from edge to edge sets Boston and Reykjavik apart (#1716); no other theme has it.
@Test func onlyBostonAndReykjavikHaveTheFullItemOfTheRibbon() {
    var expected = Theme.copenhagen.style
    expected.ribbon.item = .full
    #expect(Theme.boston.style == expected && Theme.reykjavik.style == expected)
    #expect(Theme.builtIn.filter { $0.style.ribbon.item == .full }.map(\.id) == ["boston", "reykjavik"])
}

/// The selected row of Reykjavik is yellow (#1716), the line of the active tab stays turquoise.
@Test func theSelectedRowOfReykjavikIsYellow() throws {
    let light = try #require(Theme.reykjavik.resolved(.light))
    #expect(light[.treeSelectionBG] == light[.prominentBG] && light[.treeSelectionFG] == light[.prominentFG])
    #expect(light[.tabActiveIndicator].hex == "#0B7F98")
    let dark = try #require(Theme.reykjavik.resolved(.dark))
    #expect(dark[.treeSelectionBG].hex == "#4F4E0E" && dark[.treeSelectionStripe] == dark[.prominentBG])
    #expect(dark[.tabActiveIndicator].hex == "#5FD0E3")
}

@Test func theNewCitiesHaveTheShapesOfCopenhagen() {
    for theme in [Theme.marrakesh, .prague] {
        #expect(theme.style == Theme.copenhagen.style, "\(theme.id)")
    }
}

/// Text at 4.5 : 1 and shapes at 3 : 1, by the colors of the theme alone. The window corrects an unreadable color when
/// it draws; a theme of the app must not need that.
@Test(arguments: themes.map(\.id), Appearance.allCases)
func theThemeIsReadableWithoutACorrection(id: String, appearance: Appearance) throws {
    let theme = try #require(themes.first { $0.id == id })
    let colors = try #require(theme.resolved(appearance))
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
        #expect(result.passes, "\(id) \(appearance) \(pair): \(result.ratio)")
    }
}

/// The head of a table and an entry of the calendar in the preview keep the colors of the theme; lanes and cards have the
/// colors of the frame and of the page. The muted text and the accent of light Copenhagen are a shade darker there, because
/// they have to read on the chips inside as well.
@Test(arguments: themes.map(\.id), Appearance.allCases)
func theSurfacesOfThePreviewKeepTheColorsOfTheTheme(id: String, appearance: Appearance) throws {
    let theme = try #require(themes.first { $0.id == id })
    let colors = try #require(theme.resolved(appearance))
    let rules = ThemeCSS.surfaceRules(theme, appearance: appearance).split(separator: "\n")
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

/// The accent of the user moves neither the yellow of the prominent things nor the pink of what is overdue.
@Test func theCarnivalOfRioDoesNotFollowTheAccentOfTheUser() throws {
    let own = try #require(Theme.rio.resolved(.light, accent: RGBA(hex: "#1D63D8")))
    #expect(own[.accent].hex == "#1D63D8")
    #expect(own[.prominentBG].hex == "#FFD166" && own[.railActiveBG].hex == "#FFD166")
    #expect(own[.overdueBG].hex == "#D6246E")
}

/// The accent of the user moves neither the tile of the prominent things nor what is overdue.
@Test func thePairsOfTheNewCitiesDoNotFollowTheAccentOfTheUser() throws {
    for theme in [Theme.boston, .marrakesh, .prague, .reykjavik] {
        for appearance in Appearance.allCases {
            let colors = try #require(theme.resolved(appearance))
            let own = try #require(theme.resolved(appearance, accent: RGBA(hex: "#8E44AD")))
            #expect(own[.accent] != colors[.accent])
            for token in [ColorToken.prominentBG, .prominentFG, .railActiveBG, .overdueBG, .treeSelectionStripe] {
                #expect(own[token] == colors[token], "\(theme.id) \(appearance) \(token.rawValue)")
            }
        }
    }
}
