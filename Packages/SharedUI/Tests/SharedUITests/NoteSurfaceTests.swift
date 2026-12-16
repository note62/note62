import Foundation
import Testing
import ThemeKit

@testable import SharedUI

@MainActor
@Suite struct NoteSurfaceTests {
    private func model(
        mode: AppearanceMode = .system, surface: NoteSurface = .followApp, store: MemoryAppearanceStore? = nil
    ) -> AppearanceModel {
        let model = AppearanceModel(store: store ?? MemoryAppearanceStore())
        model.setMode(mode)
        model.setNoteSurface(surface)
        return model
    }

    private struct Case {
        var mode: AppearanceMode
        var system: Appearance
        var surface: NoteSurface
        var app: Appearance
        var expected: Appearance
    }

    /// Every mode of the app, every system appearance, every choice of the surface: what the window and the
    /// surface show.
    private static let cases: [Case] = {
        var result: [Case] = []
        for mode in AppearanceMode.allCases {
            for system in Appearance.allCases {
                let app = mode.forced ?? system
                for surface in NoteSurface.allCases {
                    let expected: Appearance =
                        switch surface {
                        case .followApp: app
                        case .light: .light
                        case .dark: .dark
                        }
                    result.append(Case(mode: mode, system: system, surface: surface, app: app, expected: expected))
                }
            }
        }
        return result
    }()

    @Test func surfaceAndWindowAppearanceForEveryCombination() {
        #expect(Self.cases.count == 18)
        for item in Self.cases {
            let model = model(mode: item.mode, surface: item.surface)
            let label = "\(item.mode) \(item.system) \(item.surface)"
            #expect(model.active(system: item.system).appearance == item.app, "window \(label)")
            #expect(model.surface(system: item.system).appearance == item.expected, "surface \(label)")
            #expect(model.surfaceAppearance(app: item.app) == item.expected)
        }
    }

    @Test func followingTheAppGivesTheTheme() {
        for mode in AppearanceMode.allCases {
            for system in Appearance.allCases {
                let model = model(mode: mode)
                #expect(model.surface(system: system) == model.active(system: system))
            }
        }
    }

    @Test func surfaceIsTheThemeOfTheWindowInAnotherPalette() {
        let model = model(mode: .dark, surface: .light)
        model.select(theme: "paper", for: .light)
        model.select(theme: "studio", for: .dark)
        let window = model.active(system: .light)
        let surface = model.surface(system: .light)
        #expect(window.theme.id == "studio" && window.appearance == .dark)
        #expect(surface.theme.id == "studio" && surface.appearance == .light)
        model.setNoteSurface(.dark)
        model.setMode(.light)
        #expect(model.active(system: .dark).theme.id == "paper")
        #expect(model.surface(system: .dark).theme.id == "paper")
        #expect(model.surface(system: .dark).appearance == .dark)
    }

    @Test func themeWithOneAppearanceKeepsItsOwnPalette() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("surface-\(UUID().uuidString)")
        let theme = folder.appendingPathComponent("night")
        try FileManager.default.createDirectory(at: theme, withIntermediateDirectories: true)
        let json = #"{"id": "night", "name": "Night", "version": "1", "appearances": ["dark"], "tokens": {"dark": {}}}"#
        try Data(json.utf8).write(to: theme.appendingPathComponent("theme.json"))
        let model = model(mode: .dark, surface: .light)
        model.reloadUserThemes(applicationSupport: folder, vault: nil)
        #expect(model.select(theme: "night", for: .dark))
        let surface = model.surface(system: .dark)
        #expect(surface.theme.id == "night")
        #expect(surface.appearance == .dark)
        #expect(surface == model.active(system: .dark))
    }

    @Test func surfaceKeepsTheAccentAndTheOptionsOfItsTheme() throws {
        let model = model(mode: .dark, surface: .light)
        model.setAccent(try #require(RGBA(hex: "#FF8800")))
        let surface = model.surface(system: .dark)
        #expect(surface.accent == model.accent)
        #expect(surface.options == model.options(of: surface.theme))
    }

    @Test func surfaceCssIsThePaletteOfItsAppearance() throws {
        let mixed = model(mode: .dark, surface: .light)
        let light = model(mode: .light)
        #expect(try #require(mixed.surface(system: .dark).css) == (try #require(light.active(system: .light).css)))
        #expect(mixed.surface(system: .dark).css != mixed.active(system: .dark).css)
    }

    @Test func increasedContrastUsesHighContrastForTheSurfaceToo() {
        let model = model(mode: .dark, surface: .light)
        let surface = model.surface(system: .dark, increaseContrast: true)
        #expect(surface.theme.id == Theme.highContrast.id)
        #expect(surface.appearance == .light)
        model.setHighContrastAutomatic(false)
        #expect(model.surface(system: .dark, increaseContrast: true).theme.id == "note62")
        #expect(model.surface(system: .dark, increaseContrast: true).appearance == .light)
    }

    @Test func printingIgnoresTheSurface() {
        let model = model(mode: .dark, surface: .dark)
        #expect(model.printing().appearance == .light)
    }

    @Test func choiceIsSavedAndSurvivesRestart() {
        let store = MemoryAppearanceStore()
        _ = model(surface: .dark, store: store)
        #expect(AppearanceModel(store: store).settings.noteSurface == .dark)
    }

    @Test func oldSettingsWithoutTheChoiceFollowTheApp() throws {
        let json = #"{"mode":"dark","lightTheme":"paper"}"#
        let settings = try JSONDecoder().decode(AppearanceSettings.self, from: Data(json.utf8))
        #expect(settings.noteSurface == .followApp)
        #expect(settings.mode == .dark)
        let broken = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"noteSurface":"x"}"#.utf8))
        #expect(broken.noteSurface == .followApp)
    }

    @Test func resetGoesBackToFollowingTheApp() {
        let model = model(surface: .light)
        model.resetAll()
        #expect(model.settings.noteSurface == .followApp)
    }

    @Test func alwaysDarkWindowIgnoresForcedLightMode() {
        for mode in AppearanceMode.allCases {
            let theme = model(mode: mode).activeDark()
            #expect(theme.appearance == .dark)
        }
        #expect(model(mode: .light).activeDark(increaseContrast: false).appearance == .dark)
    }
}
