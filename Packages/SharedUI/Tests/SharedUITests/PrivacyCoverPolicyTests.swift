import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

@MainActor
@Suite struct PrivacyCoverPolicyTests {
    private func theme(_ theme: Theme, _ appearance: Appearance) -> ActiveTheme {
        ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:])
    }

    @Test func theCoverIsWhiteInEveryLightTheme() {
        for builtIn in Theme.builtIn where builtIn.supports(.light) {
            #expect(PrivacyCoverPolicy.background(theme(builtIn, .light)) == .white, "\(builtIn.id)")
        }
    }

    @Test func theCoverHasTheBackgroundOfADarkTheme() {
        for builtIn in Theme.builtIn where builtIn.supports(.dark) {
            let dark = theme(builtIn, .dark)
            #expect(PrivacyCoverPolicy.background(dark) == ThemePalette(dark).areaBackground, "\(builtIn.id)")
            #expect(PrivacyCoverPolicy.background(dark) != .white, "\(builtIn.id)")
        }
    }

    @Test func nothingShowsThroughATranslucentBackground() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let themeFolder = folder.appendingPathComponent("veil")
        try FileManager.default.createDirectory(at: themeFolder, withIntermediateDirectories: true)
        let json =
            ##"{"id": "veil", "name": "Veil", "version": "1", "appearances": ["dark"],"##
            + ##" "tokens": {"dark": {"background": "#10203080"}}}"##
        try Data(json.utf8).write(to: themeFolder.appendingPathComponent("theme.json"))
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.reloadUserThemes(applicationSupport: folder)
        let veil = theme(try #require(model.theme(id: "veil")), .dark)
        #expect(ThemePalette(veil).background != ThemePalette(veil).areaBackground)
        #expect(PrivacyCoverPolicy.background(veil) == ThemePalette(veil).areaBackground)
    }
}
