import Foundation
import Testing
import ThemeKit

@testable import SharedUI

/// Bold and dimmed folders are settings of the app, not of a theme (docs/14). The dimmed folders are paths in the
/// vault: one list for every theme and both palettes.
@MainActor
@Suite struct DimmedFoldersTests {
    private func model(_ settings: AppearanceSettings = AppearanceSettings()) -> AppearanceModel {
        AppearanceModel(store: MemoryAppearanceStore(settings))
    }

    @Test func theListSurvivesSwitchingTheTheme() {
        let model = model()
        model.select(theme: "paper", for: .light)
        model.setDimFolders(["Areas", "Daily"])
        #expect(model.settings.dimFolders == ["Areas", "Daily"])
        model.select(theme: "note62", for: .light)
        model.selectEverywhere(theme: "high-contrast")
        #expect(model.settings.dimFolders == ["Areas", "Daily"])
    }

    @Test func theListIsCleanedLikeAnyFolderOption() {
        let model = model()
        model.setDimFolders(["A", "A", "", "B"])
        #expect(model.settings.dimFolders == ["A", "B"])
    }

    @Test func boldFoldersAreOnByDefaultForEveryTheme() {
        let model = model()
        #expect(model.settings.boldFolders)
        for theme in Theme.builtIn {
            model.selectEverywhere(theme: theme.id)
            #expect(model.settings.boldFolders, "\(theme.id)")
        }
        model.setBoldFolders(false)
        model.selectEverywhere(theme: "paper")
        #expect(!model.settings.boldFolders)
    }

    @Test func resettingTheOptionsOfAThemeKeepsTheFolderSettings() {
        let model = model()
        model.setDimFolders(["A"])
        model.setBoldFolders(false)
        model.resetOptions(of: Theme.note62)
        #expect(model.settings.dimFolders == ["A"])
        #expect(!model.settings.boldFolders)
        model.resetAll()
        #expect(model.settings.dimFolders.isEmpty)
        #expect(model.settings.boldFolders)
    }

    @Test func theSettingsAreStoredAndLoadedAgain() {
        let store = MemoryAppearanceStore()
        let first = AppearanceModel(store: store)
        first.setDimFolders(["A"])
        first.setBoldFolders(false)
        let second = AppearanceModel(store: store)
        #expect(second.settings.dimFolders == ["A"])
        #expect(!second.settings.boldFolders)
    }

    @Test func theArchiveIsDimmedUnlessItIsSwitchedOff() throws {
        let store = MemoryAppearanceStore()
        let first = AppearanceModel(store: store)
        #expect(first.settings.dimsArchive)
        first.setDimFolders(["A"])
        first.setDimsArchive(false)
        first.selectEverywhere(theme: "paper")
        first.resetOptions(of: Theme.note62)
        let second = AppearanceModel(store: store)
        #expect(!second.settings.dimsArchive)
        #expect(second.settings.dimFolders == ["A"], "the list chosen by hand does not change")
        let json = try JSONEncoder().encode(second.settings)
        #expect(try !JSONDecoder().decode(AppearanceSettings.self, from: json).dimsArchive)
        second.resetAll()
        #expect(second.settings.dimsArchive)
        // Settings of an older version do not know the switch.
        #expect(try old(#"{"dimFolders": ["A"], "boldFolders": false}"#).dimsArchive)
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
        // The bold folders of the theme in use are taken over, nothing of it stays with the themes.
        #expect(!settings.boldFolders)
        #expect(settings.options["note62"] == nil)
        #expect(settings.options["paper"] == nil)
        #expect(settings.options["high-contrast"] == nil)
    }

    @Test func oldValuesOfAnotherThemeApplyAfterTheUpdate() throws {
        // What the owner had: the list typed under "paper", the sidebar then showed "note62".
        let settings = try old(#"{"lightTheme": "note62", "options": {"paper": {"dimFolders": ["Areas"]}}}"#)
        let model = model(settings)
        #expect(model.settings.dimFolders == ["Areas"])
        model.select(theme: "paper", for: .light)
        #expect(model.settings.dimFolders == ["Areas"])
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

    // MARK: Bold folders stored per theme

    @Test func boldFoldersTakeTheStoredValueOfAnyTheme() throws {
        #expect(try old(#"{"mode": "dark"}"#).boldFolders)
        #expect(try old(#"{"options": {"high-contrast": {"boldFolders": false}}}"#).boldFolders == false)
        // A theme in use wins over the others.
        let settings = try old(
            #"{"lightTheme": "paper", "options": {"note62": {"boldFolders": false}, "paper": {"boldFolders": true}}}"#)
        #expect(settings.boldFolders)
        #expect(settings.options.isEmpty)
    }

    @Test func aStoredBoldValueWinsOverOldOnes() throws {
        let settings = try old(#"{"boldFolders": false, "options": {"paper": {"boldFolders": true}}}"#)
        #expect(!settings.boldFolders)
        #expect(settings.options["paper"] != nil)  // left alone, nothing reads it
        #expect(try old(#"{"boldFolders": 5}"#).boldFolders)
    }
}
