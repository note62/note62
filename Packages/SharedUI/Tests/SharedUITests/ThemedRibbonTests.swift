import CoreGraphics
import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// What a theme sets for the ribbon of the Mac (#1644): the measures, the top edge, the shapes and their colors.
@Suite struct ThemedRibbonTests {
    private func style(
        width: Double = 64, item: ThemeStyle.RibbonItem = .tile, from start: ThemeStyle.ToolbarStart = .rail
    ) -> ThemeStyle {
        var style = ThemeStyle.standard
        style.ribbon.width = width
        style.ribbon.item = item
        style.toolbarStart = start
        return style
    }

    // MARK: The five themes look as before

    @Test(arguments: Theme.ofSchemaOne.map(\.id), [false, true])
    func theBuiltInThemesKeepTheRibbonTheyHad(id: String, isFullScreen: Bool) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let labeled = RibbonMetrics(showsLabels: true, style: theme.style, isFullScreen: isFullScreen)
        #expect(labeled.width == 64 && labeled.windowMinWidth == 784)
        #expect(labeled.iconSize == 16.5 && labeled.labelSize == 10 && labeled.labelMinimumScale == 0.8)
        #expect(labeled.itemSize == CGSize(width: 60, height: 40))
        #expect(labeled.sidebarHeaderLeading == 6 && labeled.tabBarLeading == (isFullScreen ? 8 : 20))

        let icons = RibbonMetrics(showsLabels: false, style: theme.style, isFullScreen: isFullScreen)
        #expect(icons.width == 40 && icons.windowMinWidth == 760)
        #expect(icons.iconSize == 16.5 && icons.itemSize == CGSize(width: 30, height: 30))
        #expect(icons.sidebarHeaderLeading == 30 && icons.tabBarLeading == (isFullScreen ? 8 : 44))

        for metrics in [labeled, icons] { #expect(metrics.item == .tile && !metrics.runsToTop) }
    }

    /// The active item holds on the ribbon as well as on its tile, so a lit item has the color it always had. The tile
    /// also keeps the muted text and the marks readable, as every tile had to before the pair of the ribbon was let
    /// off it: the pair of these themes is chosen by either rule.
    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func aLitItemOfABuiltInThemeHasTheColorOfTheActiveOne(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        for accent in [nil, RGBA(hex: "#C2185B")] {
            let rail = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: [:]))
                .scoped(to: .rail)
            #expect(rail.ribbonLit == rail.accentText)
            let tile = rail.members.selectionTile.composited(over: rail.base)
            for entry in ThemePalette.selectionSet {
                let color = rail.members[keyPath: entry.path]
                let onRibbon = WindowPartPaletteTests.drawnRatio(color, rail.base)
                guard onRibbon >= entry.minimum else { continue }
                let needed = min(entry.minimum, onRibbon * ThemePalette.tileKeeps)
                #expect(WindowPartPaletteTests.drawnRatio(color, tile) >= needed, "\(entry.path)")
            }
        }
    }

    // MARK: The measures

    @Test func aWideRibbonHoldsTheTrafficLights() {
        let ribbon = RibbonMetrics(showsLabels: true, style: style(width: 90))
        #expect(ribbon.width == 90)
        #expect(ribbon.sidebarHeaderLeading == 0)
        #expect(ribbon.tabBarLeading == 8)
        #expect(ribbon.windowMinWidth == 810)
        #expect(ribbon.itemSize == CGSize(width: 80, height: 40))
        // The same margin on both sides of the three buttons, 14 pt wide each.
        let end = SettingsWindowLayout.buttonsLeading + 2 * SettingsWindowLayout.buttonsPitch + 14
        #expect(RibbonMetrics.trafficLightsWidth == end + SettingsWindowLayout.buttonsLeading)
    }

    @Test func theWidestRibbonWidensTheWindow() {
        let ribbon = RibbonMetrics(showsLabels: true, style: style(width: 120))
        #expect(ribbon.windowMinWidth == 840)
        #expect(ribbon.sidebarHeaderLeading == 0 && ribbon.tabBarLeading == 8)
    }

    /// Without labels the ribbon is the same in every theme.
    @Test func withoutLabelsTheMeasuresOfTheThemeDoNotHold() {
        var wide = style(width: 120)
        wide.ribbon.iconSize = 20
        wide.ribbon.labelSize = 12
        let ribbon = RibbonMetrics(showsLabels: false, style: wide)
        #expect(ribbon.width == 40 && ribbon.windowMinWidth == 760)
        #expect(ribbon.iconSize == 16.5 && ribbon.itemSize == CGSize(width: 30, height: 30))
    }

    @Test func anItemGrowsWithItsIconAndLabel() {
        var large = style(width: 90)
        large.ribbon.iconSize = 18
        large.ribbon.labelSize = 11
        #expect(RibbonMetrics(showsLabels: true, style: large).itemSize == CGSize(width: 80, height: 42))
        large.ribbon.iconSize = 20
        large.ribbon.labelSize = 12
        let largest = RibbonMetrics(showsLabels: true, style: large)
        #expect(largest.itemSize.height == 45)
        // A long label shrinks to the size it shrinks to today.
        #expect(abs(largest.labelSize * largest.labelMinimumScale - 8) < 0.001)
    }

    // MARK: The top edge

    @Test(arguments: [
        // width, labels, full screen, the ribbon reaches the top
        (90.0, true, false, true), (120, true, false, true), (89, true, false, false), (64, true, false, false),
        (90, false, false, false),
        // Full screen has no traffic lights.
        (64, true, true, true), (90, false, true, true),
    ])
    func theRibbonRunsToTheTopWhenTheTrafficLightsFit(
        width: Double, labels: Bool, isFullScreen: Bool, expected: Bool
    ) {
        let beside = style(width: width, from: .sidebar)
        #expect(RibbonMetrics(showsLabels: labels, style: beside, isFullScreen: isFullScreen).runsToTop == expected)
        let over = style(width: width, from: .rail)
        #expect(!RibbonMetrics(showsLabels: labels, style: over, isFullScreen: isFullScreen).runsToTop)
    }

    // MARK: The shapes

    @Test func aColorAloneNeverMarksTheActiveItem() {
        #expect(RibbonMetrics(showsLabels: true, style: style(item: .plain)).item == .plain)
        #expect(RibbonMetrics(showsLabels: false, style: style(item: .plain)).item == .tile)
        for labels in [true, false] {
            #expect(RibbonMetrics(showsLabels: labels, style: style(item: .stripe)).item == .stripe)
            #expect(RibbonMetrics(showsLabels: labels, style: style(item: .full)).item == .full)
        }
    }

    private func rail(_ tokens: String) throws -> ThemePalette {
        let json = """
            {"id": "ribbon", "name": "Ribbon", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"rail": {\(tokens)}}}}
            """
        let theme = try Theme(json: Data(json.utf8))
        return ThemePalette(ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:])).scoped(to: .rail)
    }

    /// Dark text on a light tile over a dark ribbon: the pair of the theme stays, and what is drawn without the tile
    /// takes the color of the tile.
    @Test func aTileThatStandsOutKeepsItsOwnText() throws {
        let rail = try rail(
            ##""bg": "#014E48", "icon": "#DDF6F2", "iconActive": "#12302D", "activeBg": "#FFC98F""##)
        let tile = try #require(RGBA(hex: "#FFC98F"))
        #expect(rail.members.selectionTile == tile)
        #expect(rail.members.accentText == RGBA(hex: "#12302D"))
        #expect(rail.ribbonLitRGBA == tile)
        #expect(rail.ribbonStripeRGBA == tile)
    }

    /// The rail of the iPad draws no tile without `tabletRail.activeBg`: over the gradient of the sidebar, where it has the palette of the part, the
    /// text of the tile would be dark on dark. A theme that colors nothing there keeps the general palette.
    @Test func theRailOfTheTabletReadsWithoutATile() throws {
        let json = ##"""
            {"id": "ribbon", "name": "Ribbon", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"sidebar": {"bg": "#DFFAF6", "bgEnd": "#A0C8D8"},
               "rail": {"bg": "#014E48", "icon": "#DDF6F2", "iconActive": "#12302D", "activeBg": "#FFC98F"}}}}
            """##
        let theme = try Theme(json: Data(json.utf8))
        let window = ThemePalette(ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:]))
        let rail = window.scoped(to: .rail)
        #expect(WindowPartPaletteTests.drawnRatio(rail.members.accentText, rail.base) < 3, "the premise")
        #expect(rail.tabletRail(columnShown: true).lit == RGBA(hex: "#FFC98F")?.color)
        #expect(
            rail.tabletRail(columnShown: true).active == rail.tabletRail(columnShown: true).lit
                && rail.tabletRail(columnShown: true).tile == nil)
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Apps/Note62-iOS/TabletRail.swift"), encoding: .utf8)
        #expect(source.contains("palette.tabletRail") && !source.contains("accentText"))
        #expect(ThemePalette.fallback.tabletRail(columnShown: true).lit == ThemePalette.fallback.accentText)
    }

    /// A pair that does not read on its own tile is still replaced, and every mark holds on the ribbon.
    @Test(arguments: ["#000000", "#FFFFFF", "#808080"], ["#000000", "#FFFFFF", "#808080"])
    func everyMarkReadsWhateverTheThemeSets(background: String, tile: String) throws {
        for text in ["#000000", "#FFFFFF", "#808080"] {
            let rail = try rail(
                ##""bg": "\##(background)", "iconActive": "\##(text)", "activeBg": "\##(tile)""##)
            let painted = rail.members.selectionTile.composited(over: rail.base)
            #expect(WindowPartPaletteTests.drawnRatio(rail.members.accentText, painted) >= 3)
            #expect(WindowPartPaletteTests.drawnRatio(rail.ribbonLitRGBA, rail.base) >= 3)
            #expect(WindowPartPaletteTests.drawnRatio(rail.ribbonStripeRGBA, rail.base) >= 3)
        }
    }
}
