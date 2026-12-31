import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The segmented control, the fields, the dialogs and the small headings (#1650). A theme that sets none of their tokens
/// keeps the look the app had before.
@Suite("Controls, fields, dialogs and headings")
struct ControlColorsTests {
    private func palette(_ theme: Theme, _ appearance: Appearance = .light) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
    }

    /// A theme of the app, which may have schema 2, on a white page.
    private func own(_ tokens: String) throws -> ThemePalette {
        let json = """
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"background": "#FFFFFF", "text": "#1F2329", \(tokens)}}}
            """
        return palette(try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion))
    }

    private func color(_ hex: String) throws -> Color { try #require(RGBA(hex: hex)).color }

    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func theBuiltInThemesKeepTheirLook(id: String, appearance: Appearance) throws {
        let page = palette(try #require(Theme.builtIn.first { $0.id == id }), appearance)
        #expect(page.onDialog() == page && page.onDialog(cards: true) == page)
        for part in [page] + ThemePalette.Area.allCases.map({ page.scoped(to: $0) }) {
            #expect(
                part.segments
                    == .init(
                        track: part.control, label: part.muted, hoveredLabel: part.text, selected: part.background,
                        selectedLabel: part.text))
            #expect(part.field == .init(fill: part.control, border: part.border, text: part.text, corners: .standard))
            #expect(part.formField == nil && part.sectionHeading == part.muted)
            #expect(part.onDialog() == page)
        }
    }

    @Test func theSegmentsAndFieldsTakeTheColorsOfTheTheme() throws {
        let page = try own(
            ##""control": {"bg": "#DCE9E6", "selectedBg": "#075E57"}, "field": {"bg": "#F4F8F7", "border": "#5F7C78"}"##
        )
        #expect(try page.segments.track == color("#DCE9E6") && page.segments.selected == color("#075E57"))
        // The text of the page does not read on the dark segment.
        #expect(page.segments.selectedLabel == RGBA.white.color && page.segments.hoveredLabel == page.text)
        #expect(
            try page.field
                == .init(fill: color("#F4F8F7"), border: color("#5F7C78"), text: page.text, corners: .standard))
        #expect(page.formField == page.field)
        // A fill the text does not read on gives way; the border of the theme stays.
        let weak = try own(##""field": {"bg": "#202020", "border": "#5F7C78"}"##)
        #expect(try weak.field.fill == weak.control && weak.field.border == color("#5F7C78"))
    }

    @Test func aDialogIsAPageOfItsOwnColor() throws {
        let page = try own(##""dialog": {"bg": "#FFF4E0"}"##)
        let dialog = page.scoped(to: .statusBar).onDialog()
        #expect(try dialog.background == color("#FFF4E0") && dialog.chrome == dialog.background)
        for text in [dialog.members.text, dialog.members.muted, dialog.members.dangerText] {
            #expect(Contrast.ratio(text, dialog.base) >= Contrast.aaNormalText)
        }
        // What asks for the page inside a dialog stays on the dialog, and a dialog from a dialog is the same one.
        #expect(dialog.scoped(to: .page) == dialog && dialog.onDialog() == dialog)
        #expect(dialog.scoped(to: .sidebar).scoped(to: .page) == dialog)
        let cards = page.onDialog(cards: true)
        #expect(cards.background == dialog.background && cards.chrome != cards.background)
    }

    @Test func aDialogTheTextDoesNotReadOnIsNotUsed() throws {
        let page = try own(##""dialog": {"bg": "#202020"}"##)
        #expect(page.onDialog() == page)
    }

    @Test func aSmallHeadingGivesWayWhereItDoesNotRead() throws {
        let page = try own(##""section": {"fg": "#075E57"}, "sidebar": {"bg": "#12302D", "fg": "#FFFFFF"}"##)
        #expect(try page.sectionHeading == color("#075E57"))
        let sidebar = page.scoped(to: .sidebar)
        #expect(sidebar.sectionHeading == sidebar.muted)
    }
}
