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
            try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion), appearance)
    }

    private func ratio(_ color: RGBA, _ background: RGBA) -> Double {
        ThemePalette.worstRatio(color, on: [background])
    }

    private let dark =
        ##""bottomBar": {"bg": "#014E48", "icon": "#DDF6F2", "iconActive": "#12302D", "activeBg": "#FFC98F"}"##

    // MARK: The five themes look as before

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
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
    }

    @Test(arguments: ["stripe", "plain"])
    func withoutATileTheActivePlaceReadsOnTheBar(item: String) throws {
        let bar = try palette(dark, item: item).bottomBar
        #expect(bar.tile == nil)
        #expect(bar.active == RGBA(hex: "#FFC98F")?.color)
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
    }
}
