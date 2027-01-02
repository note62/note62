import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The bars of the iPhone and the iPad (#1651): the bottom bar with `bottomBar.*` and the color scheme of the bars.
@Suite struct MobileBarTests {
    private func palette(
        _ theme: Theme, _ appearance: Appearance = .light, accent: RGBA? = nil, options: [String: OptionValue] = [:]
    ) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: options))
    }

    private func palette(
        _ tokens: String, item: String = "tile", _ appearance: Appearance = .light
    ) throws -> ThemePalette {
        let json =
            "{\"id\": \"test\", \"name\": \"Test\", \"version\": \"1.0.0\", \"schemaVersion\": 2, \"appearances\": "
            + "[\"\(appearance.rawValue)\"], \"style\": {\"ribbon\": {\"item\": \"\(item)\"}}, "
            + "\"tokens\": {\"\(appearance.rawValue)\": {\(tokens)}}}"
        return palette(
            try ThemeParser.parse(Data(json.utf8), base: .note62), appearance)
    }

    private func ratio(_ color: RGBA, _ background: RGBA) -> Double {
        ThemePalette.worstRatio(color, on: [background])
    }

    private let dark =
        ##""bottomBar": {"bg": "#014E48", "icon": "#DDF6F2", "iconActive": "#12302D", "activeBg": "#FFC98F"}"##

    // MARK: The five themes look as before

    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func theBuiltInThemesKeepTheirBars(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        guard theme.supports(appearance) else { return }
        for accent in [nil, RGBA(hex: "#D9480F")] {
            for options in [[:], ["tintedChrome": OptionValue.bool(true)]] {
                let palette = palette(theme, appearance, accent: accent, options: options)
                let bar = palette.bottomBar
                #expect(bar.palette == palette && bar.background == palette.chrome)
                #expect(bar.active == palette.accentText && bar.tile == nil && bar.failure == .red)
                #expect(palette.barColorScheme == palette.colorScheme, "\(id) \(appearance)")

                let rail = palette.tabletRail(columnShown: true)
                let part = palette.hasSidebarGradient ? palette.scoped(to: .rail) : palette
                #expect(rail.palette == part && rail.lit == part.accentText && rail.active == part.accentText)
                #expect(rail.tile == nil && rail.stripe == nil && !rail.startsBelowClock)
                #expect(
                    rail.fill
                        == (palette.hasSidebarGradient
                            ? part.fill(of: .rail, inside: palette) : .solid(palette.chrome)))
                // Behind the clock is the color of the rail: nothing shows that it is painted apart.
                #expect(rail.top == (palette.hasSidebarGradient ? nil : palette.chrome), "\(id) \(appearance)")
            }
        }
    }

    // MARK: The bottom bar

    @Test func aDarkBarInALightThemeHasItsOwnColors() throws {
        let bar = try palette(dark).bottomBar
        #expect(bar.background == RGBA(hex: "#014E48")?.color)
        #expect(bar.palette.muted == RGBA(hex: "#DDF6F2")?.color)
        #expect(bar.tile == RGBA(hex: "#FFC98F")?.color)
        // Dark on the light tile, although it does not read on the bar itself.
        #expect(bar.active == RGBA(hex: "#12302D")?.color)
        // The warnings of the status line.
        #expect(ratio(bar.palette.members.dangerText, bar.palette.base) >= 4.5)
        #expect(bar.failure == bar.palette.dangerText)
        // The dot of More is red on the bar and on the tile.
        for (dot, ground) in [(bar.dotRGBA, "#014E48"), (bar.activeDotRGBA, "#FFC98F")] {
            let dot = try #require(dot)
            #expect(ratio(dot, try #require(RGBA(hex: ground))) >= 3)
            #expect(dot.red > dot.green + 0.2 && dot.red > dot.blue + 0.2)
        }
    }

    @Test(arguments: ["stripe", "plain"])
    func withoutATileTheActivePlaceReadsOnTheBar(item: String) throws {
        let bar = try palette(dark, item: item).bottomBar
        #expect(bar.tile == nil)
        #expect(bar.active == RGBA(hex: "#FFC98F")?.color)
        #expect(bar.activeDot == bar.dot)
    }

    @Test func colorsThatDoNotReadAreReplaced() throws {
        let bar = try palette(##""bottomBar": {"bg": "#202020", "icon": "#303030", "iconActive": "#252525"}"##)
            .bottomBar
        #expect(bar.tile == nil)
        #expect(ratio(bar.palette.members.muted, bar.palette.base) >= 4.5)
        #expect(ratio(bar.activeRGBA, bar.palette.base) >= 4.5)
        let tile = try palette(##""bottomBar": {"activeBg": "#FFC98F", "iconActive": "#FFE0C0"}"##).bottomBar
        #expect(ratio(tile.activeRGBA, try #require(RGBA(hex: "#FFC98F"))) >= 4.5)
    }

    /// Without colors of its own for the bar, the warnings of the status line are the ones of the window (#1665).
    @Test func theWarningsFollowTheStateColorsOfTheTheme() throws {
        let palette = try palette(##""state": {"danger": "#A01020", "dangerText": "#A01020"}"##)
        #expect(palette.bottomBar.failure == RGBA(hex: "#A01020")?.color)
        #expect(palette.bottomBar.failure == palette.stateColors.danger)
    }

    /// Sheets opened from the bar have the page of the theme.
    @Test func thePageInsideTheBarIsThePageOfTheTheme() throws {
        let palette = try palette(dark)
        #expect(palette.bottomBar.palette.scoped(to: .page) == palette)
    }

    // MARK: The rail of the iPad

    private let darkRail =
        ##""rail": {"bg": "#014E48", "icon": "#DDF6F2", "iconActive": "#12302D", "activeBg": "#FFC98F"}, "##
        + ##""toolbar": {"bg": "#DFFAF6"}"##

    @Test func aRailWithItsOwnColorStartsBelowTheClock() throws {
        let palette = try palette(darkRail + ##", "tabletRail": {"activeBg": "#FFC98F"}"##)
        let rail = palette.tabletRail(columnShown: true)
        #expect(rail.startsBelowClock)
        #expect(rail.fill == .solid(try #require(RGBA(hex: "#014E48")).color))
        #expect(rail.top == RGBA(hex: "#DFFAF6")?.color)
        // The clock is drawn for the bar, which is behind it.
        #expect(palette.barColorScheme == .light)
        #expect(rail.palette.muted == RGBA(hex: "#DDF6F2")?.color)
        #expect(rail.tile == RGBA(hex: "#FFC98F")?.color && rail.active == RGBA(hex: "#12302D")?.color)
        // Home and Today have no tile: the color of the tile reads on the rail, its dark text does not.
        #expect(rail.lit == RGBA(hex: "#FFC98F")?.color)
        // The view reads the colors on the palette the rail has.
        #expect(rail.palette.tabletRail(columnShown: true) == rail)
    }

    @Test func aRailWithItsOwnGradientStartsBelowTheClockToo() throws {
        let rail = try palette(##""rail": {"bg": "#014E48", "bgEnd": "#01201D", "icon": "#DDF6F2"}"##).tabletRail(
            columnShown: true)
        #expect(rail.startsBelowClock)
        guard case .gradient = rail.fill else {
            Issue.record("no gradient: \(rail.fill)")
            return
        }
    }

    private let gradient = ##""sidebar": {"bg": "#10302C", "bgEnd": "#081816"}, "toolbar": {"bg": "#F2F2F2"}"##

    /// The column beside the rail shows the gradient of the sidebar up to the top, not `toolbar.bg`.
    @Test func behindTheClockIsTheGradientOfTheColumn() throws {
        let palette = try palette(gradient + ##", "rail": {"bg": "#FFC98F"}"##, .dark)
        let rail = palette.tabletRail(columnShown: true)
        #expect(rail.startsBelowClock)
        #expect(rail.top == RGBA(hex: "#10302C")?.color)
        #expect(palette.scoped(to: .sidebar).barColorScheme == .dark)
        // Without the column the bar of the note is beside the rail.
        #expect(palette.tabletRail(columnShown: false).top == RGBA(hex: "#F2F2F2")?.color)
        #expect(palette.barColorScheme == .light)
    }

    /// A rail with the gradient of the sidebar goes on to the top as long as the same color is beside it.
    @Test func theGradientGoesOnToTheTopBesideTheSameColor() throws {
        let palette = try palette(gradient, .dark)
        let beside = palette.tabletRail(columnShown: true)
        #expect(beside.top == nil && !beside.startsBelowClock)
        let alone = palette.tabletRail(columnShown: false)
        #expect(alone.top == RGBA(hex: "#F2F2F2")?.color && alone.startsBelowClock)
        let plain = try self.palette(##""sidebar": {"bg": "#10302C", "bgEnd": "#081816"}"##, .dark)
        for shown in [true, false] {
            let rail = plain.tabletRail(columnShown: shown)
            #expect(rail.top == nil && !rail.startsBelowClock)
        }
    }

    @Test func theMarkOfTheActivePlaceIsTheOneOfTheRibbon() throws {
        let tile = ##", "tabletRail": {"activeBg": "#FFC98F"}"##
        let stripe = try palette(darkRail + tile, item: "stripe").tabletRail(columnShown: true)
        #expect(stripe.tile == nil && stripe.stripe == stripe.palette.ribbonStripe)
        #expect(stripe.active == stripe.palette.muted)
        let plain = try palette(darkRail + tile, item: "plain").tabletRail(columnShown: true)
        #expect(plain.tile == nil && plain.stripe == nil && plain.active == plain.lit)
        // `full` is a tile of another shape, which the bottom bar does not take over.
        let full = try palette(darkRail + tile, item: "full")
        let usual = try palette(darkRail + tile)
        for shown in [true, false] {
            #expect(full.tabletRail(columnShown: shown).tile == usual.tabletRail(columnShown: shown).tile)
            #expect(full.tabletRail(columnShown: shown).active == usual.tabletRail(columnShown: shown).active)
        }
        #expect(full.tabletRail(columnShown: true).tile != nil)
        #expect(try palette(dark, item: "full").bottomBar.tile == palette(dark).bottomBar.tile)
        #expect(try palette(dark, item: "full").bottomBar.active == palette(dark).bottomBar.active)
        // The tile of the Mac is not the one of the iPad.
        #expect(try palette(darkRail).tabletRail(columnShown: true).tile == nil)
        // Without colors for the rail.
        let frame = try palette("", item: "stripe")
        #expect(
            frame.tabletRail(columnShown: true).stripe == frame.accent
                && frame.tabletRail(columnShown: true).fill == .solid(frame.chrome))
    }

    @Test func aTileWithUnreadableTextGetsAnother() throws {
        let rail = try palette(##""tabletRail": {"activeBg": "#FFC98F"}, "rail": {"iconActive": "#FFE0C0"}"##)
            .tabletRail(columnShown: true)
        #expect(ratio(rail.activeRGBA, try #require(RGBA(hex: "#FFC98F"))) >= 4.5)
    }

    // MARK: The color scheme

    @Test func theColorSchemeFollowsTheColorOfTheBar() throws {
        let light = try palette(##""toolbar": {"bg": "#014E48"}"##)
        #expect(light.colorScheme == .light && light.barColorScheme == .dark)
        let dark = try palette(##""toolbar": {"bg": "#F2F2F2"}"##, .dark)
        #expect(dark.colorScheme == .dark && dark.barColorScheme == .light)
        // Over the gradient of the sidebar the bar shows its top.
        let gradient = try palette(##""sidebar": {"bg": "#014E48", "bgEnd": "#DDF6F2", "fg": "#FFFFFF"}"##)
        #expect(gradient.barColorScheme == .dark)
        #expect(gradient.scoped(to: .sidebar).barColorScheme == .dark)
    }

    /// A part with the gradient paints no bar over it, so a `toolbar.bg` of its own is not what lies behind the clock.
    @Test func overTheGradientTheSchemeIsTheOneOfItsTop() throws {
        let palette = try palette(
            ##""sidebar": {"bg": "#10302C", "bgEnd": "#081816"}, "toolbar": {"bg": "#F2F2F2"}"##, .dark)
        #expect(palette.barColorScheme == .light)
        #expect(palette.scoped(to: .sidebar).barColorScheme == .dark)
    }

    /// The date sheet of a task in the column paints its bar with `toolbar.bg`, not with the gradient behind the task.
    @Test func theBarOfTheDateSheetIsPaintedOverTheGradientToo() throws {
        let palette = try palette(
            ##""sidebar": {"bg": "#10302C", "bgEnd": "#081816", "fg": "#FFFFFF"}, "toolbar": {"bg": "#F2F2F2"}"##)
        for part in [palette, palette.scoped(to: .sidebar)] {
            #expect(part.paintedBarColorScheme == .light)
            #expect(part.scoped(to: .toolbar).base == RGBA(hex: "#F2F2F2"))
        }
        #expect(palette.scoped(to: .sidebar).barColorScheme == .dark)
    }

    /// No view sets the scheme of a bar by the appearance of the theme, and the bottom bar keeps its height.
    @Test func theAppUsesThem() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        func source(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("Apps/Note62-iOS/\(name).swift"), encoding: .utf8)
        }
        let bars = try source("FlatBars")
        #expect(bars.contains(".toolbarColorScheme(palette.barColorScheme"))
        #expect(!bars.contains(".toolbarColorScheme(palette.colorScheme"))
        #expect(bars.contains("scheme: paintedBarColorScheme"))
        #expect(try source("PlaceBar").contains("minHeight: 49"))
        #expect(try source("TabletRail").contains("minHeight: TabletRailMetrics.minItemHeight"))
        #expect(try source("TabletColumns").contains(".tabletRailBackground(columnShown: onScreen)"))
    }
}
