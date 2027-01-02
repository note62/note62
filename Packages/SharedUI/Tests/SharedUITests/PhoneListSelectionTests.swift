import Foundation
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The selected row of a list on the iPhone and in a narrow window of the iPad (#1741, docs/14).
@Suite struct PhoneListSelectionTests {
    private func page(_ theme: Theme, _ appearance: Appearance, accent: RGBA? = nil) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: [:]))
    }

    private func imported(_ tokens: [String: Any], _ appearance: Appearance) throws -> Theme {
        let json: [String: Any] = [
            "schemaVersion": 2, "id": "imported", "name": "Imported", "version": "1",
            "appearances": [appearance.rawValue], "tokens": [appearance.rawValue: tokens],
            "style": ["selection": "stripe"],
        ]
        return try Theme(json: JSONSerialization.data(withJSONObject: json))
    }

    /// What a selected row draws: its text and icon, the muted second line or count, the name of a habit.
    private func expectReadable(_ row: ThemePalette, _ name: String) {
        let tile = row.members.selectionTile.composited(over: row.base)
        func expect(_ color: RGBA, _ minimum: Double, _ what: String) {
            let ratio = Contrast.ratio(color.composited(over: tile), tile)
            #expect(ratio >= minimum, "\(name) \(what): \(ratio)")
        }
        expect(row.members.accentText, 4.5, "text of the row")
        expect(row.members.text, 4.5, "name of a habit")
        expect(row.selectedRowMuted ?? row.members.muted, 3, "muted")
        expect(row.selectionStripeRGBA, 3, "stripe")
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aSelectedRowHasTheSelectionOfTheTheme(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        guard theme.supports(appearance) else { return }
        let page = page(theme, appearance)
        let row = page.withListSelection()
        #expect(row.members.selectionTile.hex == page.resolved[.treeSelectionBG].hex)
        #expect(row.members.accentText.hex == page.resolved[.treeSelectionFG].hex)
        #expect(row.accentSoft == row.members.selectionTile.color && row.accentText == row.members.accentText.color)
        expectReadable(row, "\(id) \(appearance)")
    }

    /// The colors approved for Reykjavik (#1718).
    @Test func reykjavikIsYellow() {
        #expect(page(.reykjavik, .light).withListSelection().accentSoft == RGBA(hex: "#D5DB52")?.color)
        #expect(page(.reykjavik, .dark).withListSelection().accentSoft == RGBA(hex: "#4F4E0E")?.color)
    }

    /// Only the selected row changes, and what is opened from the list starts from the page.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theRestOfThePageStays(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        guard theme.supports(appearance) else { return }
        let page = page(theme, appearance)
        var row = page.withListSelection()
        #expect(row.scoped(to: .page) == page)
        #expect(row.scoped(to: .toolbar).chrome == page.scoped(to: .toolbar).chrome)
        row.selectedRowMuted = nil
        row.accentSoft = page.accentSoft
        row.accentText = page.accentText
        row.members.selectionTile = page.members.selectionTile
        row.members.accentText = page.members.accentText
        #expect(row == page)
    }

    /// Without a selection of its own the theme looks as before, also with the accent of the user.
    @Test(arguments: Appearance.allCases)
    func aThemeWithoutItsOwnSelectionStays(appearance: Appearance) throws {
        for accent in [nil, RGBA(hex: "#B3261E")] {
            let page = page(.note62, appearance, accent: accent)
            #expect(page.withListSelection() == page)
        }
    }

    /// The left panel has its selection already (the folders on a gradient).
    @Test func aPartOfTheWindowStays() {
        let panel = page(.reykjavik, .light).scoped(to: .sidebar)
        #expect(panel.withListSelection() == panel)
    }

    /// A theme with a dark panel beside a light page: white on dark blue reads on its tile, but the dark texts of the
    /// page in the same row would not.
    @Test(
        arguments: [
            ["bg": "#12355B", "fg": "#FFFFFF"], ["bg": "#FFFFFF", "fg": "#FFFFFF"],
            ["bg": "#FFFFFF20", "fg": "#FFFFFF"],
            ["bg": "#7A7A7A", "fg": "#808080"], ["bg": "#000000", "fg": "#FF00FF"],
            ["bg": "#00000000", "fg": "#FFFF00"],
            ["bg": "#FFE08A", "fg": "#3A2A00"],
        ], Appearance.allCases)
    func anImportedThemeReads(selection: [String: String], appearance: Appearance) throws {
        let theme = try imported(["tree": ["selection": selection]], appearance)
        expectReadable(page(theme, appearance).withListSelection(), "\(selection) \(appearance)")
    }

    /// The app target has no tests: the lists of the phone use the colors, the columns of the wide iPad do not.
    @Test func theListsOfThePhoneUseIt() throws {
        func source(_ file: String) throws -> String {
            let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-iOS/\(file)")
            return try String(contentsOf: url, encoding: .utf8)
        }
        for file in ["NotesLists.swift", "PhoneTasksTab.swift"] {
            #expect(try source(file).contains(".phoneListSelection()"), "\(file)")
        }
        #expect(try !source("TabletColumns.swift").contains("phoneListSelection"))
    }
}
