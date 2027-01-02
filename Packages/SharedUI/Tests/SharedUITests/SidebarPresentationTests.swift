import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// What is presented from the rail or the sidebar starts from the palette of the page: the colors of a part are
/// chosen for its background, which a sheet or a lifted row does not have.
@MainActor @Suite struct SidebarPresentationTests {
    private func palette() throws -> ThemePalette {
        let json =
            "{\"id\": \"t\", \"name\": \"T\", \"version\": \"1.0.0\", \"appearances\": [\"light\"], \"tokens\": "
            + "{\"light\": {\"background\": \"#FFFFFF\", \"sidebar\": {\"bg\": \"#101010\", "
            + "\"bgEnd\": \"#202020\", \"fg\": \"#FFFFFF\"}}}}"
        let theme = try Theme(json: Data(json.utf8))
        return ThemePalette(ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:]))
    }

    @Test(arguments: [ThemePalette.Area.rail, .sidebar])
    func thePageOfAPartWithAGradientIsThePaletteOfTheTheme(area: ThemePalette.Area) throws {
        let frame = try palette()
        let part = frame.scoped(to: area)
        #expect(part.members.text != frame.members.text || part.members.muted != frame.members.muted)
        let page = part.scoped(to: .page)
        #expect(page == frame && page.members == frame.members)
        #expect(!page.paintsGradient)
        #expect(page.underGradient(page.chrome) == page.chrome)
    }

    @Test func aLiftedRowHasThePaletteOfThePage() throws {
        let frame = try palette()
        let item = LiftedItem(title: "Note", icon: .note, palette: frame.scoped(to: .sidebar))
        #expect(item.page.members == frame.members)
        let white = try #require(RGBA(hex: "#FFFFFF"))
        #expect(Contrast.ratio(item.page.members.text, white) >= Contrast.aaNormalText)
    }

    /// The files of the rail and the column of the iPad and of the sidebar of the phone. What one of them presents
    /// names the palette of a dialog, which starts from the page; a row is never lifted or given a menu by hand.
    private static let columnFiles = [
        "TabletColumns", "TabletRail", "NotesTree", "NoteRow", "NoteMoves", "FavoritesSection", "TaskRowView",
        "TasksView", "TaskViewsList", "TagsColumn", "SearchResultsList", "SavedViewsSection",
    ]

    private func source(_ path: String) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            .components(separatedBy: "\n")
    }

    @Test func whatTheColumnPresentsStartsFromThePage() throws {
        var found = 0
        for file in Self.columnFiles {
            let lines = try source("Apps/Note62-iOS/\(file).swift")
            for (index, line) in lines.enumerated() {
                let place = "\(file).swift:\(index + 1)"
                if [".sheet(", ".popover(", ".fullScreenCover("].contains(where: line.contains) {
                    found += 1
                    let content = lines[index..<min(index + 6, lines.count)].joined(separator: "\n")
                    #expect(content.contains("onDialogPalette()"), "\(place) presents with the colors of the column")
                }
                #expect(!line.contains(".contextMenu"), "\(place) use rowContextMenu")
                #expect(!line.contains(".draggable("), "\(place) use rowDraggable")
                if line.contains(".tint(palette.") {
                    Issue.record("\(place) tints a swipe action with the colors of the column")
                }
            }
        }
        #expect(found >= 3, "the check found only \(found) presentations")
    }

    /// The bar names Favorites of the iPhone and has its order; the list has no second heading (#1385).
    @Test func favoritesOfThePhoneHaveOneHeading() throws {
        let list = try source("Apps/Note62-iOS/NotesLists.swift").joined(separator: "\n")
        #expect(list.contains("showsHeader: false"))
        let screen = try source("Apps/Note62-iOS/NotesTree.swift").joined(separator: "\n")
        #expect(screen.contains("FavoritesSortPicker()"))
        let column = try source("Apps/Note62-iOS/TabletColumns.swift").joined(separator: "\n")
        #expect(!column.contains("showsHeader"))
    }

    /// The confirmations of a capture float over the column, and the selection of notes is the tree itself: the
    /// first is on the page, the second stays on the gradient.
    @Test func theOwnSurfacesOfTheColumnDoNotMixThePalettes() throws {
        let capture = try source("Apps/Note62-iOS/QuickCaptureMenu.swift").joined(separator: "\n")
        #expect(capture.contains("toast.onPagePalette()") && capture.contains("page.chrome"))
        let selection = try source("Apps/Note62-iOS/NoteSelection.swift").joined(separator: "\n")
        #expect(selection.contains(".background(palette.underGradient(palette.background))"))
    }

    @Test func theRowsOfTheSidebarOfTheMacAreLiftedOnThePage() throws {
        let text = try source("Apps/Note62-macOS/TreeRowDrag.swift").joined(separator: "\n")
        #expect(text.contains("LiftedItem("))
    }
}
