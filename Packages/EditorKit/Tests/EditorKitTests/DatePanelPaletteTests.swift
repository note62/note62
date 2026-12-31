#if os(macOS)
import Foundation
import SwiftUI
import Testing

@testable import EditorKit
@testable import ThemeKit

/// The date picker and the find bar of the editor take `dialog.bg` and `field.*` where the theme sets them and its texts
/// read on them (#1650).
@Suite struct DatePanelPaletteTests {
    private func tokens(_ extra: String) throws -> ResolvedTokens {
        let json = """
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"background": "#FFFFFF", "text": "#1F2329", "textMuted": "#5B6270"\(extra)}}}
            """
        let theme = try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
        return try #require(theme.resolved(.light))
    }

    @Test(arguments: ["note62", "paper", "high-contrast", "studio", "ocean"], Appearance.allCases)
    func theBuiltInThemesKeepTheirLook(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let tokens = try #require(theme.resolved(appearance))
        for isDialog in [true, false] {
            let panel = DatePanelPalette(tokens: tokens, isDialog: isDialog)
            #expect(panel.background == tokens[.chrome].color)
            #expect(panel.field == tokens[.text].color.opacity(0.06) && panel.fieldBorder == tokens[.border].color)
        }
    }

    @Test func theColorsOfTheThemeAreUsedWhereTheTextReads() throws {
        let set = try tokens(##", "dialog": {"bg": "#FFF4E0"}, "field": {"bg": "#F4F8F7", "border": "#5F7C78"}"##)
        let panel = DatePanelPalette(tokens: set)
        #expect(panel.background == set[.dialogBG].color)
        #expect(panel.field == set[.fieldBG].color && panel.fieldBorder == set[.fieldBorder].color)
        #expect(DatePanelPalette(tokens: set, isDialog: false).background == set[.chrome].color)
        let dark = try tokens(##", "dialog": {"bg": "#202020"}, "field": {"bg": "#202020"}"##)
        #expect(DatePanelPalette(tokens: dark).background == dark[.chrome].color)
        #expect(DatePanelPalette(tokens: dark).field == dark[.text].color.opacity(0.06))
    }
}
#endif
