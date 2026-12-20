import Foundation
import Testing
import ThemeKit

@testable import SharedUI

private let nightOnly = """
    {"id": "night", "name": "Night", "version": "1", "appearances": ["dark"],
     "tokens": {"dark": {"accent": "#FF8800", "background": "#101010", "text": "#EEEEEE", "rail": {"bg": "#202020"}}}}
    """

private func themesFolder(_ themes: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("appearance-page-\(UUID().uuidString)")
    for (folder, json) in themes {
        let url = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url.appendingPathComponent("theme.json"))
    }
    return root
}

/// The choice of the theme on the Appearance page (#928): one theme for both modes, the advanced choice and the
/// state derived from the stored settings.
@MainActor
@Suite struct AppearancePageThemeTests {
    @Test func aCardSetsTheThemeForBothModes() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        #expect(model.selectForBothModes(theme: "paper"))
        #expect(model.settings.lightTheme == "paper")
        #expect(model.settings.darkTheme == "paper")
        #expect(model.sharedThemeID == "paper")
        #expect(!model.usesSeparateThemes)
        #expect(model.active(system: .dark).theme.id == "paper")
    }

    @Test func anUnknownThemeIsRefused() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        #expect(!model.selectForBothModes(theme: "missing"))
        #expect(model.sharedThemeID == "note62")
    }

    @Test func storedDifferentThemesOpenTheAdvancedChoice() {
        var stored = AppearanceSettings()
        stored.lightTheme = "paper"
        stored.darkTheme = "studio"
        let model = AppearanceModel(store: MemoryAppearanceStore(stored))
        #expect(model.usesSeparateThemes)
        #expect(model.sharedThemeID == nil)
    }

    @Test func aMissingStoredThemeCountsAsTheDefault() {
        var stored = AppearanceSettings()
        stored.lightTheme = "gone"
        stored.darkTheme = "note62"
        let model = AppearanceModel(store: MemoryAppearanceStore(stored))
        #expect(model.sharedThemeID == "note62")
    }

    @Test func theAdvancedChoiceKeepsDifferentThemesAndClosingItUsesTheShownOne() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.select(theme: "paper", for: .light)
        model.select(theme: "studio", for: .dark)
        #expect(model.usesSeparateThemes)
        model.useOneTheme(from: .dark)
        #expect(model.sharedThemeID == "studio")
        #expect(model.active(system: .light).theme.id == "studio")
    }

    @Test func aThemeForOneModeShowsTheDefaultInTheOther() throws {
        let root = try themesFolder(["night": nightOnly])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.reloadUserThemes(applicationSupport: root)
        #expect(model.selectForBothModes(theme: "night"))
        #expect(model.sharedThemeID == "night")
        #expect(model.active(system: .dark).theme.id == "night")
        #expect(model.active(system: .light).theme.id == "note62")
    }
}

/// The colors of the preview of a card come from the tokens of the theme (#928).
@Suite struct ThemePreviewColorsTests {
    @Test func colorsComeFromTheTokens() throws {
        for theme in Theme.builtIn {
            for appearance in Appearance.allCases where theme.supports(appearance) {
                let tokens = try #require(theme.resolved(appearance))
                let colors = ThemePreviewColors(theme: theme, appearance: appearance)
                #expect(!colors.isFallback)
                #expect(colors.rail == tokens.composedBackground(of: .rail))
                #expect(colors.sidebar == tokens.composedBackground(of: .sidebar))
                #expect(colors.background == tokens[.background].withAlpha(1))
                #expect(colors.accent == tokens[.accent])
                #expect(colors.text == tokens[.text])
            }
        }
    }

    @Test func lightAndDarkHalvesDiffer() {
        let light = ThemePreviewColors(theme: .note62, appearance: .light)
        let dark = ThemePreviewColors(theme: .note62, appearance: .dark)
        #expect(light.background != dark.background)
        #expect(light.text != dark.text)
    }

    @Test @MainActor func aMissingAppearanceShowsTheDefaultLook() throws {
        let root = try themesFolder(["night": nightOnly])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.reloadUserThemes(applicationSupport: root)
        let night = try #require(model.theme(id: "night"))
        let light = ThemePreviewColors(theme: night, appearance: .light)
        #expect(light.isFallback)
        #expect(light == ThemePreviewColors(theme: .note62, appearance: .light).withFallback)
        let dark = ThemePreviewColors(theme: night, appearance: .dark)
        #expect(!dark.isFallback)
        #expect(dark.accent == RGBA(hex: "#FF8800"))
        #expect(dark.background == RGBA(hex: "#101010"))
    }
}

/// The row of accent colors (#928): the accent of the theme, a preset or a color of the user's own.
@MainActor
@Suite struct AccentChoiceTests {
    @Test func noAccentIsTheOneOfTheTheme() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        #expect(model.accentChoice == .theme)
    }

    @Test func aPresetIsRecognised() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        for preset in AccentPreset.allCases {
            model.setAccent(preset.color)
            #expect(model.accentChoice == .preset(preset))
        }
    }

    @Test func anyOtherColorIsCustom() throws {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        let color = try #require(RGBA(hex: "#123456"))
        model.setAccent(color)
        #expect(model.accentChoice == .custom(color))
        model.setAccent(nil)
        #expect(model.accentChoice == .theme)
    }

    @Test func presetsAreDistinct() {
        #expect(Set(AccentPreset.allCases.map(\.color.hex)).count == AccentPreset.allCases.count)
    }
}

extension ThemePreviewColors {
    fileprivate var withFallback: ThemePreviewColors {
        var copy = self
        copy.isFallback = true
        return copy
    }
}
