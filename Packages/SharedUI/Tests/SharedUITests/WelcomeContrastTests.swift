import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// #975: the Welcome screen is a window with no vault, so nothing above it sets `\.chrome`; its buttons took the
/// light fallback palette while the window was dark (dark text on a dark window). The screen has to work out its own
/// palette from the appearance the window really has, as the vault window does, and paint the page with it.
@MainActor
@Suite struct WelcomeContrastTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// The palette of the appearance in use reads on its own page in every theme, light and dark, and after a switch
    /// of the mode: this is what the Welcome screen has to be given. The light fallback does not read on a dark page.
    @Test func welcomePaletteReadsOnItsPageInEveryThemeAndMode() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        for mode in AppearanceMode.allCases {
            model.setMode(mode)
            for system in [Appearance.light, .dark] {
                let palette = ThemePalette(model.active(system: system))
                let tokens = palette.resolved
                let page = tokens[.background].withAlpha(1)
                #expect(Contrast.ratio(tokens[.text], page) >= 4.5, "text \(mode) on \(system)")
                #expect(Contrast.ratio(tokens[.textMuted], page) >= 3, "muted \(mode) on \(system)")
            }
        }
        let fallback = ThemePalette.fallback.resolved
        let darkPage = ThemePalette(
            ActiveTheme(theme: .note62, appearance: .dark, accent: nil, options: [:])
        ).resolved[.background].withAlpha(1)
        #expect(Contrast.ratio(fallback[.text], darkPage) < 3, "the light fallback is unreadable on a dark page")
    }

    /// The Welcome view must not use the default (light) `\.chrome`: it gets the palette of the active appearance
    /// below `preferredColorScheme`, puts it in the environment and paints the page with it.
    @Test func welcomeViewUsesThePaletteOfTheActiveAppearance() throws {
        let view = try source("Apps/Note62-macOS/WelcomeView.swift")
        #expect(view.contains("appearance.active(colorScheme, contrast)"))
        #expect(view.contains(".environment(\\.chrome, palette)"))
        #expect(view.contains(".background(palette.background)"))
        #expect(view.contains(".systemControlColors(of: palette)"))
    }
}
