import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// The one divider of the app (#944): one device pixel, in the theme's `divider` token in every part of the window.
@Suite struct ThinDividerTests {
    @Test("The divider is one device pixel thick")
    func onePixel() {
        #expect(ThinDivider.thickness(displayScale: 2) == 0.5)
        #expect(ThinDivider.thickness(displayScale: 3) == 1.0 / 3)
        #expect(ThinDivider.thickness(displayScale: 1) == 1)
        // An unknown scale never makes the line thicker than 1 pt.
        #expect(ThinDivider.thickness(displayScale: 0) == 1)
    }

    /// The hairline of a part is darkened where the token is faint on its background; the divider is not, so the
    /// line under the top bar, in the agent panel and over the status bar look like the one beside the ribbon.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func everyPartHasTheSameDivider(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let tokens = try #require(theme.resolved(appearance, accent: nil))
        let frame = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
        #expect(frame.divider == tokens[.divider].color)
        for area in ThemePalette.Area.allCases {
            #expect(frame.scoped(to: area).divider == frame.divider, "\(id) \(appearance) \(area)")
        }
    }

    /// The Modern theme colors its status bar: the line over it is still the divider of the window (#944).
    @Test(arguments: Appearance.allCases)
    func theStatusBarOfTheModernThemeHasTheWindowDivider(appearance: Appearance) {
        let frame = ThemePalette(ActiveTheme(theme: .studio, appearance: appearance, accent: nil, options: [:]))
        #expect(frame.isColored(.statusBar))
        #expect(frame.scoped(to: .statusBar).divider == frame.divider)
    }
}
