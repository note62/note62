import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// The window under the icon in the menu bar looks like the left panel (#1331, docs/09).
@Suite struct MenuWindowPaletteTests {
    private static func themes() throws -> [Theme] {
        let custom = try Theme(
            json: Data(
                """
                {"id": "sunset", "name": "Sunset", "version": "1.0.0", "appearances": ["light", "dark"],
                 "tokens": {
                   "light": {"background": "#FFFDF8", "text": "#2A1A10",
                             "sidebar": {"bg": "#FFE3C2", "bgEnd": "#E9C6FF", "fg": "#2A1A10", "muted": "#5C4636"}},
                   "dark": {"background": "#1E1A22", "text": "#F1E8F5",
                            "sidebar": {"bg": "#3A1F2B", "bgEnd": "#1D2350", "fg": "#F1E8F5", "muted": "#BFAFC8"}}}}
                """.utf8))
        // A sidebar that is the page: the box still has to stand out.
        let flat = try Theme(
            json: Data(
                """
                {"id": "flat", "name": "Flat", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"background": "#FFFFFF", "sidebar": {"bg": "#FFFFFF"}}}}
                """.utf8))
        return Theme.builtIn + [custom, flat]
    }

    private static func each(_ appearance: Appearance) throws -> [(Theme, ActiveTheme)] {
        try themes().filter { $0.supports(appearance) }.map {
            ($0, ActiveTheme(theme: $0, appearance: appearance, accent: nil, options: [:]))
        }
    }

    private static func ratio(_ foreground: RGBA, _ background: RGBA) -> Double {
        Contrast.ratio(foreground: foreground, background: background, over: background)
    }

    private static func grounds(_ palette: ThemePalette) -> [RGBA] {
        palette.gradientGrounds(of: .sidebar) ?? [palette.base]
    }

    @Test(arguments: Appearance.allCases) func theWindowIsTheSidebar(appearance: Appearance) throws {
        for (theme, active) in try Self.each(appearance) {
            let palettes = MenuWindowPalettes(active)
            let app = ThemePalette(active)
            let sidebar = app.scoped(to: .sidebar)
            var expected = sidebar
            // The only difference: the outline of the check boxes, where it would be much weaker than on the page.
            expected.faint = palettes.window.faint
            expected.members.faint = palettes.window.members.faint
            #expect(palettes.window == expected, "\(theme.id)")
            #expect(palettes.fill == sidebar.fill(of: .sidebar, inside: app), "\(theme.id)")
        }
    }

    @Test func oceanAndACustomThemeRunTheirGradientOverTheWindow() throws {
        for (theme, active) in try Self.each(.light) + Self.each(.dark) {
            let isGradient = if case .gradient = MenuWindowPalettes(active).fill { true } else { false }
            #expect(isGradient == ["ocean", "sunset"].contains(theme.id), "\(theme.id)")
        }
    }

    @Test(arguments: Appearance.allCases) func theTextsReadOnTheWholeWindow(appearance: Appearance) throws {
        for (theme, active) in try Self.each(appearance) {
            let window = MenuWindowPalettes(active).window
            let page = ThemePalette(active)
            let asOnThePage = Self.ratio(page.members.faint, page.base) * 0.9
            let checkBox = window.paintsGradient ? Contrast.aaLargeText : min(asOnThePage, Contrast.aaLargeText)
            for ground in Self.grounds(window) {
                #expect(Self.ratio(window.members.text, ground) >= Contrast.aaNormalText, "\(theme.id) text")
                let heading = Self.ratio(window.menuWindowHeadingRGBA, ground)
                #expect(heading >= Contrast.aaNormalText, "\(theme.id) heading")
                #expect(Self.ratio(window.members.muted, ground) >= Contrast.aaLargeText, "\(theme.id) muted")
                // Over a gradient the check box holds; a flat sidebar keeps the faint marker the lists have everywhere.
                #expect(Self.ratio(window.members.faint, ground) >= checkBox, "\(theme.id) check box")
                #expect(Self.ratio(window.members.dangerText, ground) >= Contrast.aaNormalText, "\(theme.id) overdue")
            }
        }
    }

    @Test func theHeadingsOfOceanAreNotTheColorOfTheRows() throws {
        for (theme, active) in try Self.each(.light) + Self.each(.dark) where theme.id == "ocean" {
            let window = MenuWindowPalettes(active).window
            #expect(window.menuWindowHeadingRGBA != window.members.text)
            #expect(window.menuWindowHeadingRGBA != window.members.muted)
        }
    }

    @Test(arguments: Appearance.allCases) func theLineBetweenThePartsIsSeen(appearance: Appearance) throws {
        for (theme, active) in try Self.each(appearance) {
            let window = MenuWindowPalettes(active).window
            for ground in Self.grounds(window) {
                let line = Self.ratio(window.menuWindowDividerRGBA, ground)
                #expect(line >= 1.4, "\(theme.id) \(line)")
            }
        }
    }

    @Test(arguments: Appearance.allCases) func theBoxStandsOutAndItsTextReads(appearance: Appearance) throws {
        for (theme, active) in try Self.each(appearance) {
            let palettes = MenuWindowPalettes(active)
            let box = palettes.box.base
            #expect(box.alpha == 1)
            for ground in Self.grounds(palettes.window) {
                #expect(Self.ratio(box, ground) >= MenuWindowPalettes.boxMinimum, "\(theme.id) box on the window")
            }
            // What the editor draws in the box, with the colors the theme made for its page.
            let tokens = try #require(active.theme.resolved(appearance))
            let page = tokens[.background].withAlpha(1)
            for token in [ColorToken.text, .textMuted, .heading, .syntaxLink, .syntaxMarker, .accent] {
                let onPage = Self.ratio(tokens[token], page)
                let onBox = Self.ratio(tokens[token], box)
                #expect(onBox >= min(onPage * 0.85, Contrast.aaNormalText), "\(theme.id) \(token) \(onBox)")
            }
            #expect(Self.ratio(palettes.box.members.text, box) >= Contrast.aaNormalText, "\(theme.id) field")
            #expect(Self.ratio(palettes.box.members.muted, box) >= Contrast.aaNormalText, "\(theme.id) placeholder")
        }
    }
}
