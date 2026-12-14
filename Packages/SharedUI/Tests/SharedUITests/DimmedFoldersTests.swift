import Foundation
import Testing
import ThemeKit

@testable import SharedUI

/// The dimmed folders are paths in the vault, not a look: one list for every theme and both palettes (docs/14).
@MainActor
@Suite struct DimmedFoldersTests {
    private func model(_ settings: AppearanceSettings = AppearanceSettings()) -> AppearanceModel {
        AppearanceModel(store: MemoryAppearanceStore(settings))
    }

    private func dimmed(_ model: AppearanceModel, _ system: Appearance, contrast: Bool = false) -> [String]? {
        model.active(system: system, increaseContrast: contrast).options["dimFolders"]?.paths
    }

    @Test func theListSurvivesSwitchingTheTheme() {
        let model = model()
        model.select(theme: "paper", for: .light)
        model.setOption("dimFolders", to: .strings(["Areas", "Daily"]), theme: Theme.paper)
        #expect(dimmed(model, .light) == ["Areas", "Daily"])
        model.select(theme: "note62", for: .light)
        #expect(dimmed(model, .light) == ["Areas", "Daily"])
        model.selectEverywhere(theme: "high-contrast")
        #expect(dimmed(model, .light) == ["Areas", "Daily"])
    }

    @Test func theListIsTheSameInLightAndDarkAndWithHighContrast() {
        let model = model()
        model.select(theme: "paper", for: .light)
        model.select(theme: "note62", for: .dark)
        model.setOption("dimFolders", to: .strings(["Archive"]), theme: Theme.note62)
        #expect(dimmed(model, .light) == ["Archive"])
        #expect(dimmed(model, .dark) == ["Archive"])
        #expect(dimmed(model, .light, contrast: true) == ["Archive"])
        #expect(model.printing().options["dimFolders"]?.paths == ["Archive"])
    }

    @Test func settingsAndSidebarReadTheSameValue() {
        // The Settings pane shows `options(of:)` of the shown theme, the sidebar `active(...).options`.
        let model = model()
        model.setOption("dimFolders", to: .strings(["A", "B"]), theme: Theme.note62)
        for theme in Theme.builtIn {
            #expect(model.options(of: theme)["dimFolders"] == .strings(["A", "B"]), "\(theme.id)")
        }
    }

    @Test func theListIsCleanedLikeAnyFolderOption() {
        let model = model()
        model.setOption("dimFolders", to: .strings(["A", "A", "", "B"]), theme: Theme.note62)
        #expect(model.settings.dimFolders == ["A", "B"])
        #expect(!model.setOption("dimFolders", to: .bool(true), theme: Theme.note62))
    }

    @Test func resettingTheOptionsOfAThemeKeepsTheFolders() {
        let model = model()
        model.setOption("dimFolders", to: .strings(["A"]), theme: Theme.note62)
        model.setOption("boldFolders", to: .bool(false), theme: Theme.note62)
        model.resetOptions(of: Theme.note62)
        #expect(model.options(of: Theme.note62)["dimFolders"] == .strings(["A"]))
        model.resetAll()
        #expect(model.options(of: Theme.note62)["dimFolders"] == .strings([]))
    }

    @Test func theListIsStoredAndLoadedAgain() {
        let store = MemoryAppearanceStore()
        AppearanceModel(store: store).setOption("dimFolders", to: .strings(["A"]), theme: Theme.paper)
        #expect(AppearanceModel(store: store).options(of: Theme.note62)["dimFolders"] == .strings(["A"]))
    }

    // MARK: Migration of the values stored per theme

    private func old(_ json: String) throws -> AppearanceSettings {
        try JSONDecoder().decode(AppearanceSettings.self, from: Data(json.utf8))
    }

    @Test func listsOfAllThemesAreUnitedFirstThoseOfTheChosenThemes() throws {
        let settings = try old(
            """
            {"lightTheme": "paper", "darkTheme": "note62", "options": {
              "high-contrast": {"dimFolders": ["Z", "A"]},
              "note62": {"dimFolders": ["B", "A"], "boldFolders": false},
              "paper": {"dimFolders": ["Areas", "B"]}}}
            """)
        #expect(settings.dimFolders == ["Areas", "B", "A", "Z"])
        // The rest of the options stays with its theme.
        #expect(settings.options["note62"] == ["boldFolders": .bool(false)])
        #expect(settings.options["paper"] == nil)
        #expect(settings.options["high-contrast"] == nil)
    }

    @Test func oldValuesOfAnotherThemeApplyAfterTheUpdate() throws {
        // What the owner had: the list typed under "paper", the sidebar then showed "note62".
        let settings = try old(#"{"lightTheme": "note62", "options": {"paper": {"dimFolders": ["Areas"]}}}"#)
        let model = model(settings)
        #expect(dimmed(model, .light) == ["Areas"])
        model.select(theme: "paper", for: .light)
        #expect(dimmed(model, .light) == ["Areas"])
    }

    @Test func aStoredNewListWinsOverOldValuesAndRoundTrips() throws {
        let settings = try old(#"{"dimFolders": ["New"], "options": {"paper": {"dimFolders": ["Old"]}}}"#)
        #expect(settings.dimFolders == ["New"])
        let again = try JSONDecoder().decode(AppearanceSettings.self, from: JSONEncoder().encode(settings))
        #expect(again == settings)
    }

    @Test func settingsWithoutAnyListStayEmpty() throws {
        #expect(try old(#"{"mode": "dark"}"#).dimFolders == [])
        #expect(try old(#"{"dimFolders": 5, "options": {"x": {"dimFolders": "no"}}}"#).dimFolders == [])
    }
}

extension OptionValue {
    fileprivate var paths: [String]? { if case .strings(let value) = self { value } else { nil } }
}
