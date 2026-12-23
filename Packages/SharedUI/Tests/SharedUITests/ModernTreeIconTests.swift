import Testing
import ThemeKit

@testable import SharedUI

/// The icons of the tree of the Modern theme are in the accent color, and the rows stay readable (#1106).
@Suite struct ModernTreeIconTests {
    private static let themeAccent = "theme"
    /// The accent of the theme, two light ones, a saturated one and a very dark one.
    private static let accents = [themeAccent, "#F3D9F5", "#FFD60A", "#2E9E5B", "#1A1A66"]

    private func sidebar(_ appearance: Appearance, accent: String) -> ThemePalette {
        ThemePalette(
            ActiveTheme(theme: .studio, appearance: appearance, accent: RGBA(hex: accent), options: [:])
        ).scoped(to: .sidebar)
    }

    @Test(arguments: Appearance.allCases)
    func theIconsAreInTheAccentOfTheTheme(appearance: Appearance) throws {
        let accent = try #require(Theme.studio.resolved(appearance))[.accent]
        #expect(sidebar(appearance, accent: Self.themeAccent).members.treeIcon == accent)
    }

    @Test(arguments: Appearance.allCases, accents)
    func theRowIsReadableAtRestOnHoverAndSelected(appearance: Appearance, accent: String) {
        let palette = sidebar(appearance, accent: accent)
        let members = palette.members
        let hovered = members.hoverTile.composited(over: palette.base)
        for background in [palette.base, hovered] {
            #expect(Contrast.ratio(members.treeIcon.composited(over: background), background) >= Contrast.aaLargeText)
            for name in [members.treeFolder, members.treeFile] {
                #expect(Contrast.ratio(name.composited(over: background), background) >= Contrast.aaNormalText)
            }
        }
        // The selected row draws its icon and its name in the text of the selection.
        let selected = members.selectionTile.composited(over: palette.base)
        #expect(Contrast.ratio(members.accentText.composited(over: selected), selected) >= Contrast.aaNormalText)
    }

    /// A light accent is darkened in its own hue, not replaced by a gray.
    @Test func aLightAccentIsDarkenedInItsHue() throws {
        let palette = sidebar(.light, accent: "#F3D9F5")
        #expect(palette.members.treeIcon != (try #require(RGBA(hex: "#F3D9F5"))))
        #expect(palette.members.treeIcon != palette.members.muted)
        #expect(palette.members.treeIcon.green < palette.members.treeIcon.blue)
    }
}
