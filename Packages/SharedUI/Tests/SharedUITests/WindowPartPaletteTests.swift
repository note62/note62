import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

@Suite struct WindowPartPaletteTests {
    private static let areas: [ThemePalette.Area] = [
        .rail, .sidebar, .tabBar, .activeTab, .noteBar, .inspector, .statusBar,
    ]

    private func palette(
        _ theme: Theme, _ appearance: Appearance, options: [String: OptionValue] = [:]
    ) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: options))
    }

    /// The window of a theme that sets no window token looks as before: every part has the general palette.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aThemeWithoutWindowTokensHasTheSamePaletteInEveryPart(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let setsToken = ColorToken.allCases.contains { $0.isWindowPart && theme.defines($0, in: appearance) }
        guard !setsToken else { return }
        let base = palette(theme, appearance)
        for area in Self.areas {
            #expect(base.scoped(to: area) == base, "\(id) \(appearance) \(area)")
        }
        #expect(base.parts.treeDimFolder == nil)
    }

    @Test func theTintedChromeFollowsTheBarsTheThemeDoesNotColorItself() {
        let tinted = palette(.note62, .light, options: ["tintedChrome": .bool(true), "chromeAmount": .number(0.2)])
        let plain = palette(.note62, .light)
        #expect(tinted.chrome != plain.chrome)
        for area in [ThemePalette.Area.rail, .sidebar, .tabBar, .statusBar] {
            #expect(tinted.scoped(to: area).chrome == tinted.chrome, "\(area)")
        }
        #expect(tinted.scoped(to: .sidebar) != plain.scoped(to: .sidebar))
    }

    @Test func aThemeThatSetsWindowTokensChangesOnlyThoseParts() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"statusBar": {"bg": "#1F3A63", "fg": "#DCE6F5"},
                                      "tree": {"selection": {"bg": "#D1D7E3"}, "dimFolder": "#ACACAC"}}}}
                """##.utf8))
        let base = palette(theme, .light)
        #expect(base.scoped(to: .statusBar).chrome != base.chrome)
        #expect(base.scoped(to: .statusBar).muted != base.muted)
        #expect(base.scoped(to: .sidebar).accentSoft != base.accentSoft)
        #expect(base.scoped(to: .sidebar).chrome == base.chrome)
        #expect(base.scoped(to: .tabBar) == base)
        #expect(base.parts.treeDimFolder != nil)
    }

    @Test func theInspectorTakesTheWholeSelectionPairForItsChips() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"tree": {"selection": {"bg": "#D1D7E3", "fg": "#2A55A0"}}}}}
                """##.utf8))
        let base = palette(theme, .light)
        let inspector = base.scoped(to: .inspector)
        #expect(inspector.accentSoft == base.scoped(to: .sidebar).accentSoft)
        #expect(inspector.accentText == base.scoped(to: .sidebar).accentText)
        #expect(inspector.accentText != base.accentText)
    }

    @Test func aBarTheThemeColorsItselfGivesItsChipsItsOwnText() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["dark"],
                 "tokens": {"dark": {"statusBar": {"bg": "#1F3A63", "fg": "#DCE6F5"}}}}
                """##.utf8))
        let base = palette(theme, .dark)
        let bar = base.scoped(to: .statusBar)
        #expect(bar.accentText == bar.muted)
        #expect(bar.accentSoft != base.accentSoft)
        #expect(bar.hover != base.hover)
        #expect(palette(.note62, .dark).scoped(to: .statusBar).hover == palette(.note62, .dark).hover)
        #expect(palette(.note62, .dark).scoped(to: .statusBar).danger == palette(.note62, .dark).danger)
        // A theme that leaves the bar alone keeps the pair.
        #expect(palette(.note62, .dark).scoped(to: .statusBar).accentText == palette(.note62, .dark).accentText)
    }

    @Test func aBarTheThemeColorsItselfKeepsTheHoverOfItsButtonsReadable() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"statusBar": {"bg": "#000000", "fg": "#FFFFFF"}}}}
                """##.utf8))
        let base = palette(theme, .light)
        #expect(base.scoped(to: .statusBar).text == base.scoped(to: .statusBar).muted)
        #expect(base.scoped(to: .statusBar).text != base.text)
        #expect(palette(.note62, .light).scoped(to: .statusBar).text == palette(.note62, .light).text)
    }

    @Test func aTabTheThemeColorsItselfGivesItsCloseButtonTheTextOfTheTab() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"tab": {"active": {"bg": "#202020", "fg": "#F0F0F0"}}}}}
                """##.utf8))
        let base = palette(theme, .light)
        let tab = base.scoped(to: .activeTab)
        #expect(tab.muted != base.muted)
        #expect(tab.muted != tab.background)
        #expect(palette(.note62, .light).scoped(to: .activeTab).muted == palette(.note62, .light).muted)
    }

    // MARK: - The rule of the parts the theme colors itself (docs/14)

    private static let coloredAreas: [(area: ThemePalette.Area, tokens: String)] = [
        (.rail, ##""rail": {"bg": "BG", "icon": "FG"}"##),
        (.sidebar, ##""sidebar": {"bg": "BG", "fg": "FG"}"##),
        (.tabBar, ##""tabBar": {"bg": "BG", "fg": "FG"}"##),
        (.activeTab, ##""tab": {"active": {"bg": "BG", "fg": "FG"}}"##),
        (.noteBar, ##""noteBar": {"bg": "BG", "fg": "FG"}"##),
        (.inspector, ##""inspector": {"bg": "BG", "fg": "FG"}"##),
        (.statusBar, ##""statusBar": {"bg": "BG", "fg": "FG"}"##),
    ]

    private func coloredTheme(
        _ tokens: String, background: String, foreground: String, _ appearance: Appearance
    ) throws -> Theme {
        let body = tokens.replacingOccurrences(of: "BG", with: background).replacingOccurrences(
            of: "FG", with: foreground)
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["\(appearance.rawValue)"],
             "tokens": {"\(appearance.rawValue)": {\(body)}}}
            """
        return try Theme(json: Data(json.utf8))
    }

    /// Black bar with white text in a light theme, white bar with black text in a dark one: whatever the theme
    /// leaves to the page (dark text, light text), every foreground of the part holds its contrast on the bar.
    @Test(arguments: [(Appearance.light, "#000000", "#FFFFFF"), (Appearance.dark, "#FFFFFF", "#000000")])
    func everyForegroundOfAColoredPartIsReadableOnIt(
        appearance: Appearance, background: String, foreground: String
    ) throws {
        for (area, tokens) in Self.coloredAreas {
            let theme = try coloredTheme(tokens, background: background, foreground: foreground, appearance)
            let base = palette(theme, appearance)
            let found = try #require(base.foregrounds(for: area), "\(area)")
            let bar = found.background
            let name = "\(appearance) \(area)"
            #expect(Contrast.ratio(found.text, bar) >= 4.5, "text \(name)")
            #expect(Contrast.ratio(found.muted, bar) >= 3, "muted \(name)")
            let underPointer = found.hover.composited(over: bar)
            #expect(Contrast.ratio(found.text, underPointer) >= 4.5, "text on hover \(name)")
            #expect(Contrast.ratio(found.accent, bar) >= 3, "accent \(name)")
            #expect(Contrast.ratio(found.dangerText, bar) >= 3, "danger text \(name)")
            let tile = found.selection.composited(over: bar)
            #expect(Contrast.ratio(found.accentText, tile) >= 3, "selected \(name)")
            // The colors of the tokens the views read directly, the unset ones too.
            for (key, color) in base.adjustedParts(for: area, found) {
                let tileBase = key == .inspectorTabIconActive ? found.selection.composited(over: bar) : bar
                let minimum: Double = key.group == .text ? 4.5 : 3
                #expect(Contrast.ratio(color, tileBase) >= minimum, "\(key) \(name)")
            }
            // The palette of the part has these colors.
            let scoped = base.scoped(to: area)
            #expect(scoped.text == found.text.color, "palette text \(name)")
            #expect(scoped.muted == found.muted.color, "palette muted \(name)")
            #expect(scoped.hover == found.hover.color, "palette hover \(name)")
        }
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aPartTheThemeLeavesAloneHasNoForegroundsToFix(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let base = palette(theme, appearance)
        for area in Self.areas where theme.defines(.sidebarBG, in: appearance) == false {
            let own = ColorToken.allCases.filter { $0.isWindowPart && theme.defines($0, in: appearance) }
            if own.isEmpty { #expect(base.foregrounds(for: area) == nil, "\(id) \(appearance) \(area)") }
        }
    }

    /// A surface with its own background gets the general palette back, in every part of the window.
    @Test func aSurfaceWithItsOwnBackgroundGetsThePagePalette() throws {
        for (area, tokens) in Self.coloredAreas {
            let theme = try coloredTheme(tokens, background: "#000000", foreground: "#FFFFFF", .light)
            let base = palette(theme, .light)
            #expect(base.scoped(to: area).scoped(to: .page) == base.scoped(to: .page), "\(area)")
            let page = base.scoped(to: area).scoped(to: .page)
            #expect(page.text == base.text && page.muted == base.muted && page.background == base.background)
            #expect(page.dangerText == base.dangerText && page.hover == base.hover && page.chrome == base.chrome)
        }
    }

    /// A card on a black panel is read with the colors of the page, a row drawn straight onto the panel with the
    /// colors of the panel: the two palettes differ, and each holds its contrast on its own background.
    @Test func aCardAndATranscriptRowOnAColoredPanelNeedDifferentPalettes() throws {
        let theme = try coloredTheme(
            ##""inspector": {"bg": "BG", "fg": "FG"}"##, background: "#000000", foreground: "#FFFFFF", .light)
        let base = palette(theme, .light)
        let panel = base.scoped(to: .inspector)
        let card = panel.scoped(to: .page)
        #expect(panel.text != card.text)
        #expect(card.background == base.background)
        let found = try #require(base.foregrounds(for: .inspector))
        #expect(Contrast.ratio(found.text, found.background) >= 4.5)
        let page = try #require(Theme.note62.resolved(.light))
        #expect(Contrast.ratio(page[.text], page[.background]) >= 4.5)
    }

    @Test func theModernThemeKeepsItsOwnPartColors() {
        for appearance in Appearance.allCases {
            let base = palette(.studio, appearance)
            #expect(base.scoped(to: .inspector).parts.inspectorTabIcon == base.parts.inspectorTabIcon)
            #expect(base.scoped(to: .sidebar).parts.treeIcon == base.parts.treeIcon)
        }
    }
}

private enum PartKeyGroup { case text, icon }

extension ThemePalette.PartKey {
    fileprivate var group: PartKeyGroup {
        switch self {
        case .treeFolder, .treeFile, .noteBarText: .text
        default: .icon
        }
    }
}
