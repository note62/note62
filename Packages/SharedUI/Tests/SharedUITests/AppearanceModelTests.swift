import Foundation
import Testing
import ThemeKit

@testable import SharedUI

private let darkOnly = """
    {"id": "night", "name": "Night", "version": "1", "appearances": ["dark"],
     "tokens": {"dark": {"accent": "#FF8800"}},
     "options": [{"id": "amount", "label": "Amount", "type": "slider", "min": 0, "max": 1, "default": 0.5}]}
    """

private let broken = """
    {"id": "broken", "name": "Broken", "version": "1", "appearances": ["light"],
     "tokens": {"light": {"accent": "blue"}}}
    """

private func directory(themes: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("appearance-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for (folder, json) in themes {
        let url = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url.appendingPathComponent("theme.json"))
    }
    return root
}

@MainActor
@Suite struct AppearanceModelTests {
    private func model(_ store: MemoryAppearanceStore = MemoryAppearanceStore()) -> AppearanceModel {
        AppearanceModel(store: store)
    }

    @Test func startsWithNote62FollowingTheSystem() {
        let model = model()
        #expect(model.settings.mode == .system)
        #expect(model.active(system: .dark).theme.id == "note62")
        #expect(model.active(system: .dark).appearance == .dark)
        #expect(model.active(system: .light).appearance == .light)
    }

    /// A clean installation has nothing stored: the store and the model are the ones of the Mac, the iPhone and the
    /// iPad (#1676).
    @Test func aCleanInstallationGetsTheDefaultTheme() {
        let defaults = TestDefaults()
        defer { defaults.cleanup() }
        let model = AppearanceModel(store: UserDefaultsAppearanceStore(defaults: defaults.defaults))
        for appearance in Appearance.allCases {
            #expect(model.active(system: appearance).theme.id == "note62")
            #expect(model.active(system: appearance).theme.localizedName(languages: ["en"]) == "Default")
        }
        #expect(!model.usesSeparateThemes && model.accent == nil)
    }

    @Test func aFixedModeOverridesTheSystem() {
        let model = model()
        model.setMode(.dark)
        #expect(model.active(system: .light).appearance == .dark)
        model.setMode(.light)
        #expect(model.active(system: .dark).appearance == .light)
    }

    @Test func choosesAThemePerAppearance() {
        let model = model()
        #expect(model.select(theme: "paper", for: .light))
        #expect(model.select(theme: "high-contrast", for: .dark))
        #expect(model.active(system: .light).theme.id == "paper")
        #expect(model.active(system: .dark).theme.id == "high-contrast")
    }

    @Test func refusesAnUnknownTheme() {
        let model = model()
        #expect(!model.select(theme: "missing", for: .light))
        #expect(model.settings.lightTheme == "note62")
    }

    @Test func aSingleAppearanceThemeIsOnlyForThatAppearance() throws {
        let root = try directory(themes: ["night": darkOnly])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model()
        model.reloadUserThemes(applicationSupport: root)
        #expect(model.themes(for: .dark).map(\.id).contains("night"))
        #expect(!model.themes(for: .light).map(\.id).contains("night"))
        #expect(!model.select(theme: "night", for: .light))
        #expect(model.select(theme: "night", for: .dark))
        #expect(model.active(system: .dark).theme.id == "night")
    }

    @Test func aChosenThemeThatDisappearsFallsBackToNote62() throws {
        let root = try directory(themes: ["night": darkOnly])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model()
        model.reloadUserThemes(applicationSupport: root)
        model.select(theme: "night", for: .dark)
        try FileManager.default.removeItem(at: root.appendingPathComponent("night"))
        model.reloadUserThemes(applicationSupport: root)
        #expect(model.active(system: .dark).theme.id == "note62")
    }

    @Test func theChoiceIsSavedAndRestored() {
        let store = MemoryAppearanceStore()
        let first = model(store)
        first.setMode(.dark)
        first.select(theme: "paper", for: .dark)
        first.setAccent(RGBA(red8: 0xE0, green8: 0x20, blue8: 0x20))
        let second = model(store)
        #expect(second.settings.mode == .dark)
        #expect(second.settings.darkTheme == "paper")
        #expect(second.accent?.hex == "#E02020")
    }

    @Test func userDefaultsStoreRoundTripsAndSurvivesGarbage() throws {
        let scratch = TestDefaults("appearance")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        let store = UserDefaultsAppearanceStore(defaults: defaults)
        var settings = AppearanceSettings()
        settings.mode = .light
        settings.options["night"] = ["amount": .number(0.2)]
        settings.boldFolders = false
        settings.dimFolders = ["Areas"]
        store.save(settings)
        #expect(store.load() == settings)
        defaults.set(Data("not json".utf8), forKey: "appearanceSettings")
        #expect(store.load() == AppearanceSettings())
    }

    @Test func aDamagedFieldFallsBackToItsDefault() throws {
        let json = Data(#"{"mode": "purple", "lightTheme": "paper", "accent": 5}"#.utf8)
        let settings = try JSONDecoder().decode(AppearanceSettings.self, from: json)
        #expect(settings.mode == .system)
        #expect(settings.lightTheme == "paper")
        #expect(settings.accent == nil)
    }

    @Test func accentReplacesTheAccentOfTheTheme() {
        let model = model()
        let before = model.active(system: .light)
        #expect(before.accent == nil)
        #expect(before.css?.contains("--n62-accent: #1F6FEB;") == true)
        model.setAccent(RGBA(red8: 0x10, green8: 0x20, blue8: 0x30))
        let after = model.active(system: .light)
        #expect(after.effectiveAccent.hex == "#102030")
        #expect(after.css?.contains("--n62-accent: #102030;") == true)
        model.setAccent(nil)
        #expect(model.active(system: .light).accent == nil)
    }

    @Test func optionsOfAUserThemeKeepTheirValuesAndRejectInvalidOnes() throws {
        let root = try directory(themes: ["night": darkOnly])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model()
        model.reloadUserThemes(applicationSupport: root)
        let night = try #require(model.theme(id: "night"))
        #expect(model.options(of: night)["amount"] == .number(0.5))
        #expect(model.setOption("amount", to: .number(9), theme: night))
        #expect(model.options(of: night)["amount"] == .number(1))
        #expect(!model.setOption("amount", to: .bool(true), theme: night))
        #expect(!model.setOption("nope", to: .bool(true), theme: night))
        model.resetOptions(of: night)
        #expect(model.options(of: night)["amount"] == .number(0.5))
    }

    @Test func builtInThemesHaveNoOptionsToSet() {
        let model = model()
        for theme in Theme.builtIn {
            #expect(model.options(of: theme).isEmpty, "\(theme.id)")
            #expect(!model.setOption("tintedChrome", to: .bool(true), theme: theme), "\(theme.id)")
            #expect(!model.setOption("boldFolders", to: .bool(true), theme: theme), "\(theme.id)")
        }
    }

    @Test func noThemeDrawsARuleUnderHeadings() {
        let model = model()
        for theme in Theme.builtIn {
            model.selectEverywhere(theme: theme.id)
            #expect(model.active(system: .light).css?.contains("heading-rule") == false, "\(theme.id)")
        }
    }

    @Test func increaseContrastSelectsHighContrastUnlessSwitchedOff() {
        let model = model()
        #expect(model.active(system: .light, increaseContrast: true).theme.id == "high-contrast")
        model.setHighContrastAutomatic(false)
        #expect(model.active(system: .light, increaseContrast: true).theme.id == "note62")
    }

    @Test func printingIsLightWhateverTheWindowShows() {
        let model = model()
        model.setMode(.dark)
        model.select(theme: "paper", for: .light)
        model.select(theme: "high-contrast", for: .dark)
        let printing = model.printing()
        #expect(printing.appearance == .light)
        #expect(printing.theme.id == "paper")
        #expect(printing.css?.contains("color-scheme: light;") == true)
    }

    @Test func anInvalidUserThemeIsReportedAndTheOthersLoad() throws {
        let root = try directory(themes: ["night": darkOnly, "broken": broken])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model()
        model.reloadUserThemes(applicationSupport: root)
        #expect(model.userThemes.map(\.theme.id) == ["night"])
        #expect(model.problems.count == 1)
        let problem = try #require(model.problems.first)
        #expect(problem.folder == "broken")
        #expect(problem.issues.contains { $0.contains("tokens.light.accent") })
    }

    @Test func aFolderWhoseNameDiffersFromTheIdIsAProblem() throws {
        let root = try directory(themes: ["other": darkOnly])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model()
        model.reloadUserThemes(applicationSupport: root)
        #expect(model.userThemes.isEmpty)
        #expect(model.problems.first?.folder == "other")
    }

    @Test func aUserThemeDoesNotReplaceABuiltInOne() throws {
        let impostor = darkOnly.replacingOccurrences(of: "\"night\"", with: "\"paper\"")
        let root = try directory(themes: ["paper": impostor])
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model()
        model.reloadUserThemes(applicationSupport: root)
        #expect(model.themes.filter { $0.id == "paper" }.count == 1)
        #expect(model.theme(id: "paper")?.supports(.light) == true)
    }

    @Test func resetAllBringsBackTheDefaults() {
        let model = model()
        model.setMode(.dark)
        model.select(theme: "paper", for: .dark)
        model.resetAll()
        #expect(model.settings == AppearanceSettings())
    }
}
