import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The calendar, the board, the head of a table and the check boxes of tasks (#1650). A theme that sets none of their
/// tokens keeps the look the app had before; only the number of today is readable everywhere.
@Suite("Calendar, board, table and check boxes")
struct TaskColorsTests {
    private func palette(_ theme: Theme, _ appearance: Appearance = .light, accent: RGBA? = nil) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: [:]))
    }

    /// A theme of the app, which may have schema 2.
    private func theme(_ tokens: String) throws -> Theme {
        let json = """
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {\(tokens)}}}
            """
        return try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
    }

    private func hex(_ text: String) -> RGBA {
        guard let color = RGBA(hex: text) else { preconditionFailure("not a color: \(text)") }
        return color
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theBuiltInThemesKeepTheirLook(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        for accent in [nil, hex("#FFD60A"), hex("#8E44AD")] {
            let page = palette(theme, appearance, accent: accent)
            for token in [ColorToken.kanbanLaneBG, .cardBG, .calendarEntryBG, .tableHeadBG] {
                #expect(page.ownSurface(token) == nil)
            }
            #expect(page.cardBorder == page.border && page.checkboxDone == nil)
            #expect(page.overdueChip == nil && page.cardPriorityRGBA == page.members.dangerText)
            for part in [page] + ThemePalette.Area.allCases.map({ page.scoped(to: $0) }) {
                #expect(part.checkboxBorder == part.faint)
            }
            // Today is on the accent as before. Its number is white as before where white reads, else black.
            let today = page.calendarToday
            #expect(today.fillRGBA == page.members.accent.composited(over: page.base))
            #expect(Contrast.ratio(today.labelRGBA, today.fillRGBA) >= Contrast.aaNormalText)
            let readsWhite = Contrast.ratio(.white, today.fillRGBA) >= Contrast.aaNormalText
            #expect(today.labelRGBA == (readsWhite ? .white : .black))
        }
    }

    @Test func todayTakesThePairOfTheTheme() throws {
        let own = palette(try theme(##""calendar": {"todayBg": "#FFC98F", "todayFg": "#12302D"}"##)).calendarToday
        #expect(own.fillRGBA.hex == "#FFC98F" && own.labelRGBA.hex == "#12302D")
        let weak = palette(try theme(##""calendar": {"todayBg": "#FFC98F", "todayFg": "#FFFFFF"}"##)).calendarToday
        #expect(weak.labelRGBA == .black)
    }

    @Test func aSurfaceOfTheThemeHasTextsThatReadOnIt() throws {
        let tokens =
            ##""kanban": {"laneBg": "#12302D"}, "card": {"bg": "#202020", "border": "#FF00FF"}, "##
            + ##""calendar": {"entryBg": "#00000080"}, "table": {"headBg": "#101010"}"##
        let page = palette(try theme(tokens))
        for token in [ColorToken.kanbanLaneBG, .cardBG, .calendarEntryBG, .tableHeadBG] {
            let surface = try #require(page.ownSurface(token))
            #expect(surface.base == page.resolved[token].composited(over: page.base), "\(token)")
            for text in [surface.members.text, surface.members.muted, surface.members.dangerText] {
                #expect(Contrast.ratio(text, surface.base) >= Contrast.aaNormalText, "\(token)")
            }
        }
        #expect(page.cardBorder == hex("#FF00FF").color)
    }

    @Test func aCardTakesThePriorityOfTheThemeWithTheOverduePair() throws {
        func card(_ priority: String, _ more: String) throws -> ThemePalette {
            let tokens = ##""syntax": {"priority": "\##(priority)"}, "card": {"bg": "#202020"}\##(more)"##
            return try #require(palette(try theme(tokens)).ownSurface(.cardBG))
        }
        let overdue = ##", "overdue": {"bg": "#FFBE82", "fg": "#12302D"}"##
        // Without the pair the priority stays in the danger color, as before.
        let before = try card("#FFBE82", "")
        #expect(before.overdueChip == nil && before.cardPriorityRGBA == before.members.dangerText)
        let own = try card("#FFBE82", overdue)
        #expect(own.cardPriorityRGBA.hex == "#FFBE82")
        #expect(own.overdueChip?.fillRGBA.hex == "#FFBE82" && own.overdueChip?.labelRGBA.hex == "#12302D")
        // A priority that does not read on the card gives way to the danger color.
        let weak = try card("#303030", overdue)
        #expect(weak.cardPriorityRGBA == weak.members.dangerText)
    }

    @Test func theCheckBoxesTakeTheColorsOfTheTheme() throws {
        let page = palette(try theme(##""checkbox": {"border": "#5F7C78", "done": "#075E57"}"##))
        #expect(page.checkboxBorder == hex("#5F7C78").color)
        let done = try #require(page.checkboxDone)
        #expect(done.fillRGBA.hex == "#075E57" && done.labelRGBA == page.resolved[.background])
        // An outline nobody would see, and a mark that would not read on its fill.
        let weak = palette(
            try theme(##""background": "#FFFFFF", "checkbox": {"border": "#FEFEFE", "done": "#FFE0B0"}"##))
        #expect(weak.checkboxBorder == weak.faint)
        #expect(try #require(weak.checkboxDone).labelRGBA == .black)
    }
}
