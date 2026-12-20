import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// #971: the New Vault dialog (and any sheet at the root of a window) had a dark panel with texts and controls of the
/// other appearance. The panel and the texts must come from one palette that reads in every built-in theme, light
/// and dark, and the appearance of the window must be the one of that palette in every mode.
@MainActor
@Suite struct SheetContrastTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// A sheet is painted with `chrome` and its texts use `text`, `muted` and `dangerText`.
    @Test func textReadsOnTheColorOfTheSheetInEveryTheme() {
        for theme in Theme.builtIn {
            for appearance in [Appearance.light, .dark] {
                let palette = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
                let tokens = palette.resolved
                let panel = tokens[.chrome].withAlpha(1)
                let name = "\(theme.name) \(appearance)"
                #expect(Contrast.ratio(tokens[.text], panel) >= 4.5, "text \(name)")
                #expect(Contrast.ratio(tokens[.textMuted], panel) >= 3, "muted \(name)")
            }
        }
    }

    /// The palette of a window follows the mode at once: forced mode wins over the system, "system" follows it, and
    /// the scheme the windows are given (`preferredColorScheme`) is the appearance of that palette.
    @Test func paletteAppearanceAndWindowSchemeAgreeInEveryMode() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        for mode in AppearanceMode.allCases {
            model.setMode(mode)
            for system in [Appearance.light, .dark] {
                let palette = model.active(system: system).appearance
                let scheme: Appearance =
                    switch model.preferredColorScheme {
                    case .dark?: .dark
                    case .light?: .light
                    default: system
                    }
                #expect(palette == scheme, "\(mode) on \(system)")
            }
        }
    }

    /// The sheet of the root of a window lies outside `preferredColorScheme` of the scene: it has to get the scheme
    /// of the mode itself, and its palette has to be read below it. Windows follow a change of the mode at once.
    @Test func newVaultSheetIsThemedAndWindowsFollowTheMode() throws {
        let root = try source("Apps/Note62-macOS/RootView.swift")
        #expect(root.contains("NewVaultSheet(appModel: model).themedSheet()"))
        let themed = try source("Apps/Note62-macOS/ThemedSheet.swift")
        #expect(themed.contains(".preferredColorScheme(appearance.preferredColorScheme)"))
        #expect(themed.contains("appearance.active(colorScheme, contrast)"))
        let sheet = try source("Apps/Note62-macOS/NewVaultSheet.swift")
        #expect(sheet.contains(".foregroundStyle(chrome.text)"))
        let app = try source("Apps/Note62-macOS/Note62App.swift")
        #expect(app.contains("WindowAppearanceController.shared.start(model: appearance)"))
        let controller = try source("Apps/Note62-macOS/WindowAppearanceController.swift")
        #expect(controller.contains("_ = model.settings.mode"))
        #expect(controller.contains("NSWindow.willBeginSheetNotification"))
    }
}
