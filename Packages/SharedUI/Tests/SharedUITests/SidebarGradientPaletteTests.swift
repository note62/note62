import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

private func palette(_ theme: Theme, _ appearance: Appearance = .light) -> ThemePalette {
    ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
}

private func theme(_ tokens: String) throws -> Theme {
    let json =
        "{\"id\": \"test\", \"name\": \"Test\", \"version\": \"1.0.0\", \"appearances\": [\"light\"], "
        + "\"tokens\": {\"light\": {\(tokens)}}}"
    return try Theme(json: Data(json.utf8))
}

@MainActor @Suite struct SidebarGradientPaletteTests {
    @Test func withoutAGradientEveryPartIsPaintedAsBefore() {
        let frame = palette(.note62)
        for area: ThemePalette.Area in [.toolbar, .rail, .sidebar, .tabBar, .statusBar] {
            let scoped = frame.scoped(to: area)
            #expect(scoped.fill(of: area, inside: frame) == .solid(scoped.areaBackground))
            #expect(!scoped.paintsGradient)
        }
    }

    @Test func theRailAndTheSidebarPaintTheSameGradient() throws {
        let frame = palette(.ocean)
        let tokens = try #require(Theme.ocean.resolved(.light))
        let expected = ThemePalette.AreaFill.gradient(
            top: tokens[.sidebarBG].color, bottom: tokens[.sidebarBGEnd].color)
        for area: ThemePalette.Area in [.rail, .sidebar] {
            let scoped = frame.scoped(to: area)
            #expect(scoped.fill(of: area, inside: frame) == expected)
            #expect(scoped.paintsGradient)
        }
    }

    @Test func theTopBarShowsTheGradientOfThePartItLiesIn() {
        let frame = palette(.ocean)
        let toolbar = frame.scoped(to: .toolbar)
        #expect(toolbar.fill(of: .toolbar, inside: frame.scoped(to: .sidebar)) == .clear)
    }

    @Test func overAColoredRailTheTopBarStartsTheGradient() throws {
        let frame = palette(try theme(##""sidebar": {"bgEnd": "#CBDDF7"}, "rail": {"bg": "#101010"}"##))
        let rail = frame.scoped(to: .rail)
        #expect(rail.fill(of: .rail, inside: frame) == .solid(rail.areaBackground))
        let toolbar = frame.scoped(to: .toolbar)
        #expect(toolbar.fill(of: .toolbar, inside: rail) == .solid(frame.scoped(to: .sidebar).areaBackground))
    }

    @Test func otherPartsAreNotTouchedByTheGradient() {
        let frame = palette(.ocean)
        for area: ThemePalette.Area in [.tabBar, .statusBar, .inspector, .noteBar] {
            #expect(!frame.scoped(to: area).paintsGradient)
        }
    }

    /// The colors of the sidebar are chosen against the end where they read worst, not only against the start.
    @Test func theTextOfTheSidebarHoldsAlongTheWholeGradient() throws {
        let frame = palette(
            try theme(##""sidebar": {"bg": "#FFFFFF", "bgEnd": "#8090A0", "fg": "#666666", "muted": "#777777"}"##))
        let sidebar = frame.scoped(to: .sidebar)
        let bottom = try #require(RGBA(hex: "#8090A0"))
        #expect(Contrast.ratio(sidebar.members.text, bottom) >= Contrast.aaNormalText)
    }

    @Test func thePreviewOfTheThemeShowsTheGradient() throws {
        let ocean = ThemePreviewColors(theme: .ocean, appearance: .light)
        #expect(ocean.sidebar == RGBA(hex: "#D8F1F4"))
        #expect(ocean.sidebarBottom == RGBA(hex: "#CBDDF7"))
        #expect(ocean.railBottom == RGBA(hex: "#CBDDF7"))
        let plain = ThemePreviewColors(theme: .note62, appearance: .light)
        #expect(plain.sidebarBottom == nil && plain.railBottom == nil)
    }

    @Test func aViewInsideAPartWithAGradientPaintsNothingOverIt() {
        let frame = palette(.ocean)
        let sidebar = frame.scoped(to: .sidebar)
        #expect(sidebar.underGradient(sidebar.chrome) == .clear)
        #expect(frame.underGradient(frame.chrome) == frame.chrome)
        #expect(frame.hasSidebarGradient && !palette(.note62).hasSidebarGradient)
    }

    /// Every color of a part with a gradient is chosen against all of it: a color that reads where the text of the
    /// theme reads worst may vanish at the other end.
    @Test(arguments: [
        ("#777777", "#FFFFFF", "#000000", "#FFFFFF"), ("#FFFFFF", "#777777", "#000000", "#FFFFFF"),
        ("#101010", "#606060", "#FFFFFF", "#303030"), ("#D8F1F4", "#5080B0", "#101010", "#F0F0F0"),
    ])
    func everyColorOfAGradientPartReadsOnAllOfIt(start: String, end: String, text: String, muted: String) throws {
        let custom = try theme(
            "\"sidebar\": {\"bg\": \"\(start)\", \"bgEnd\": \"\(end)\", \"fg\": \"\(text)\", "
                + "\"muted\": \"\(muted)\"}, \"rail\": {\"icon\": \"\(muted)\"}")
        let tokens = try #require(custom.resolved(.light))
        let frame = palette(custom)
        for area: ThemePalette.Area in [.sidebar, .rail] {
            let part = frame.scoped(to: area)
            let grounds = tokens.backgrounds(of: try #require(area.windowArea))
            for entry in ThemePalette.tileSet(for: area) {
                let color = part.members[keyPath: entry.path]
                for ground in grounds {
                    let ratio = Contrast.ratio(foreground: color, background: ground, over: ground)
                    #expect(ratio >= entry.minimum, "\(area) \(entry.path) on \(ground.hex): \(ratio)")
                }
            }
        }
    }

    /// The top bar shows only the top of the gradient: its colors are chosen there, not at the bottom.
    @Test func theColorsOfTheTopBarAreChosenOnTheTopOfTheGradient() throws {
        let custom = try theme(
            ##""sidebar": {"bg": "#FFFFFF", "bgEnd": "#101010"}, "toolbar": {"fg": "#000000"}"##)
        let bar = palette(custom).scoped(to: .toolbar)
        let top = try #require(RGBA(hex: "#FFFFFF"))
        #expect(Contrast.ratio(bar.members.text, top) >= Contrast.aaNormalText)
        #expect(Contrast.ratio(bar.members.muted, top) >= Contrast.aaLargeText)
        let pair = ContrastPair(.toolbarFG, on: .toolbarBG, in: .toolbar, minimum: Contrast.aaLargeText)
        #expect(try #require(custom.resolved(.light)).contrast(of: pair).passes)
    }

    /// The rows of tasks on the iPad lie on the gradient: their tags and priorities are adapted to it.
    @Test func theTagAndThePriorityOfATaskReadOnTheGradient() throws {
        let custom = try theme(
            ##""sidebar": {"bg": "#123456", "bgEnd": "#123457"}, "tag": {"fg": "#123456"}, "##
                + ##""syntax": {"priority": "#123456"}"##)
        let sidebar = palette(custom).scoped(to: .sidebar)
        let tokens = try #require(custom.resolved(.light))
        for ground in tokens.backgrounds(of: .sidebar) {
            #expect(Contrast.ratio(sidebar.members.tag, ground) >= Contrast.aaNormalText)
            #expect(Contrast.ratio(sidebar.members.priority, ground) >= Contrast.aaNormalText)
        }
        #expect(sidebar.tag == sidebar.members.tag.color && sidebar.priority == sidebar.members.priority.color)
    }
}
