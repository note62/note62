import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The gradients of the ribbon and of the right panel (`rail.bgEnd`, `inspector.bgEnd`) and the color of the window of
/// the menu bar (`menuWindow.bg`), #1652.
@Suite struct ThemePartGradientTests {
    /// A theme of the app (schema 2) with these tokens.
    private func active(_ tokens: String, style: String = "") throws -> ActiveTheme {
        let json =
            ##"{"id": "test", "name": "Test", "version": "1.0.0", "schemaVersion": 2, "appearances": ["light"], "##
            + "\"tokens\": {\"light\": {\(tokens)}}, \"style\": {\(style)}}"
        let theme = try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
        return ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:])
    }

    private func color(_ hex: String) throws -> RGBA { try #require(RGBA(hex: hex)) }

    // MARK: The ribbon and the right panel

    @Test func eachPartPaintsItsOwnGradient() throws {
        let frame = ThemePalette(
            try active(
                ##""rail": {"bg": "#014E48", "bgEnd": "#01302C"}, "inspector": {"bg": "#FFFFFF", "bgEnd": "#E0E8F0"}"##)
        )
        for (area, top, bottom) in [
            (ThemePalette.Area.rail, "#014E48", "#01302C"), (.inspector, "#FFFFFF", "#E0E8F0"),
        ] {
            let part = frame.scoped(to: area)
            #expect(part.paintsGradient && frame.hasGradient(in: area))
            #expect(
                part.fill(of: area, inside: frame)
                    == .gradient(top: try color(top).color, bottom: try color(bottom).color))
        }
        #expect(!frame.hasSidebarGradient && !frame.hasGradient(in: .sidebar))
        #expect(!frame.scoped(to: .sidebar).paintsGradient)
    }

    @Test(arguments: [
        ("#FFFFFF", "#777777"), ("#777777", "#FFFFFF"), ("#014E48", "#2A6F68"), ("#101010", "#606060"),
        ("", "#E0E8F0"), ("", "#999999"),
    ])
    func everyColorReadsAlongTheWholeGradient(top: String, bottom: String) throws {
        // Without a top only the end is set: that alone makes the part a colored one.
        let start = top.isEmpty ? "" : "\"bg\": \"\(top)\", "
        let tokens = start + "\"bgEnd\": \"\(bottom)\""
        let frame = ThemePalette(try active("\"rail\": {\(tokens)}, \"inspector\": {\(tokens)}"))
        for area: ThemePalette.Area in [.rail, .inspector] {
            let part = frame.scoped(to: area)
            #expect(frame.isColored(area))
            let grounds = frame.resolved.backgrounds(of: try #require(area.windowArea))
            #expect(grounds.count == 3)
            for entry in ThemePalette.tileSet(for: area) {
                let ratio = ThemePalette.worstRatio(part.members[keyPath: entry.path], on: grounds)
                #expect(ratio >= entry.minimum, "\(area) \(entry.path) on \(tokens): \(ratio)")
            }
            #expect(ThemePalette.worstRatio(part.members.text, on: grounds) >= Contrast.aaNormalText)
            #expect(ThemePalette.worstRatio(part.members.dangerText, on: grounds) >= Contrast.aaNormalText)
        }
    }

    /// The bar at the top goes on in the gradient of the sidebar, never in another one of the ribbon.
    @Test func theTopBarOverARibbonWithItsOwnGradientIsTheTopOfTheSidebar() throws {
        let frame = ThemePalette(
            try active(
                ##""sidebar": {"bg": "#D8F1F4", "bgEnd": "#CBDDF7"}, "rail": {"bg": "#014E48", "bgEnd": "#01302C"}"##))
        let bar = frame.scoped(to: .toolbar)
        #expect(bar.fill(of: .toolbar, inside: frame.scoped(to: .rail)) == .solid(try color("#D8F1F4").color))
        #expect(bar.fill(of: .toolbar, inside: frame.scoped(to: .sidebar)) == .clear)
    }

    /// The color of the window replaces the one of the sidebar and nothing else of the theme.
    @Test func theMenuBarWindowKeepsTheOtherTokensAndTheStyle() throws {
        let tokens =
            ##""background": "#FFFFFF", "control": {"bg": "#E3F1EF"}, "state": {"success": "#0B5A3C"}, "##
            + ##""overdue": {"bg": "#FFC98F", "fg": "#12302D"}"##
        let style = #""chips": "capsule", "newButton": "filled""#
        let (control, success) = (try color("#E3F1EF").color, try color("#0B5A3C").color)
        let plain = MenuWindowPalettes(try active(tokens, style: style))
        let colored = MenuWindowPalettes(try active(tokens + ##", "menuWindow": {"bg": "#F2FAF9"}"##, style: style))
        for (before, after) in [(plain.window, colored.window), (plain.box, colored.box)] {
            #expect(after.style == before.style && after.resolved.style == before.resolved.style)
            #expect(after.softButton == before.softButton && after.softButton == control)
            #expect(after.stateColors.success == success)
            #expect(after.overdueChip == before.overdueChip && after.overdueChip != nil)
        }
    }

    /// The stripe of the selected heading of the outline lies on the gradient of the right panel, not of the left one.
    @Test(arguments: ["", ##", "bgEnd": "#E8F4F2""##])
    func theStripeOfASelectedRowShowsOnTheGradientOfItsOwnPart(sidebarEnd: String) throws {
        let frame = ThemePalette(
            try active(
                ##""sidebar": {"bg": "#FFFFFF"\##(sidebarEnd)}, "inspector": {"bg": "#101010", "bgEnd": "#303030"}, "##
                    + ##""tree": {"selection": {"bg": "#00000000", "fg": "#FFFFFF", "stripe": "#000000"}}"##,
                style: #""selection": "stripe""#))
        let outline = frame.scoped(to: .inspector)
        #expect(outline.grounds == frame.resolved.backgrounds(of: .inspector))
        #expect(
            ThemePalette.worstRatio(outline.selectionStripeRGBA, on: outline.grounds) >= Contrast.aaLargeText)
        // The left panel keeps the stripe of the theme, which shows there.
        #expect(frame.scoped(to: .sidebar).selectionStripeRGBA == (try color("#000000")))
        #expect(outline.scoped(to: .page).grounds == [frame.scoped(to: .page).base])
    }

    /// Without `rail.bg` the ribbon starts at the color of the sidebar, but it is still another gradient.
    @Test func aRibbonThatOnlyEndsElsewhereIsNotTheGradientOfTheSidebar() throws {
        let frame = ThemePalette(
            try active(
                ##""sidebar": {"bg": "#D8F1F4", "bgEnd": "#CBDDF7"}, "rail": {"bgEnd": "#5FA8A0"}"##))
        let bar = frame.scoped(to: .toolbar)
        let rail = frame.scoped(to: .rail)
        #expect(rail.base == frame.scoped(to: .sidebar).base)
        #expect(bar.fill(of: .toolbar, inside: rail) == .solid(try color("#D8F1F4").color))
        #expect(bar.fill(of: .toolbar, inside: frame.scoped(to: .sidebar)) == .clear)
    }

    /// The rail of the iPad draws its active item without a tile: the color for the tile would vanish on the gradient.
    @Test func theActiveItemOfTheRailOfTheIPadReadsOnItsOwnGradient() throws {
        let frame = ThemePalette(
            try active(
                ##""rail": {"bg": "#014E48", "bgEnd": "#01302C", "activeBg": "#FFFFFF", "iconActive": "#000000"}"##))
        let rail = frame.scoped(to: .rail)
        #expect(rail.tabletRail(columnShown: true).lit == rail.ribbonLit)
        let grounds = frame.resolved.backgrounds(of: .rail)
        #expect(ThemePalette.worstRatio(rail.ribbonLitRGBA, on: grounds) >= Contrast.aaLargeText)
    }

    @Test func theFiveThemesHaveNoNewGradient() {
        for theme in Theme.builtIn {
            for appearance in Appearance.allCases where theme.supports(appearance) {
                let frame = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
                #expect(!frame.hasGradient(in: .inspector), "\(theme.id)")
                #expect(frame.hasGradient(in: .rail) == frame.hasSidebarGradient, "\(theme.id)")
            }
        }
    }

    // MARK: The window of the menu bar

    @Test func theWindowOfTheMenuBarHasTheColorOfTheTheme() throws {
        let palettes = MenuWindowPalettes(
            try active(
                ##""sidebar": {"bg": "#D8F1F4", "bgEnd": "#CBDDF7", "fg": "#101010"}, "menuWindow": {"bg": "#014E48"}"##
            ))
        let ground = try color("#014E48")
        #expect(palettes.fill == .solid(ground.color))
        #expect(!palettes.window.paintsGradient)
        #expect(palettes.window.base == ground)
        let window = palettes.window
        #expect(Contrast.ratio(window.members.text, ground) >= Contrast.aaNormalText)
        #expect(Contrast.ratio(window.members.muted, ground) >= Contrast.aaLargeText)
        #expect(Contrast.ratio(window.members.faint, ground) >= 1.5)
        #expect(Contrast.ratio(window.members.dangerText, ground) >= Contrast.aaNormalText)
        #expect(Contrast.ratio(window.menuWindowHeadingRGBA, ground) >= Contrast.aaNormalText)
        // The box follows the window, not the sidebar.
        #expect(Contrast.ratio(palettes.boxRGBA, ground) >= MenuWindowPalettes.boxMinimum)
        #expect(Contrast.ratio(palettes.box.members.text, palettes.boxRGBA) >= Contrast.aaNormalText)
    }

    @Test func theLeftPanelDoesNotTakeTheColorOfTheWindowOfTheMenuBar() throws {
        let plain = ThemePalette(try active(##""sidebar": {"bg": "#D8F1F4"}"##)).scoped(to: .sidebar)
        let other = ThemePalette(try active(##""sidebar": {"bg": "#D8F1F4"}, "menuWindow": {"bg": "#014E48"}"##))
        #expect(other.scoped(to: .sidebar).base == plain.base)
        #expect(other.scoped(to: .sidebar).members.text == plain.members.text)
    }

    @Test func theBoxOfTheThemeIsKept() throws {
        let palettes = MenuWindowPalettes(
            try active(##""menuWindow": {"bg": "#014E48", "box": "#FFF4E0"}"##))
        #expect(palettes.boxRGBA == (try color("#FFF4E0")))
    }

    /// A window of the color of the page: the box still stands out.
    @Test func theBoxOfAWindowInTheColorOfThePageStandsOut() throws {
        let palettes = MenuWindowPalettes(
            try active(##""background": "#FFFFFF", "sidebar": {"bg": "#014E48"}, "menuWindow": {"bg": "#FFFFFF"}"##))
        #expect(Contrast.ratio(palettes.boxRGBA, try color("#FFFFFF")) >= MenuWindowPalettes.boxMinimum)
    }
}
