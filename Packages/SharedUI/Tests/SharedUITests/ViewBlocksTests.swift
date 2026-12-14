import Foundation
import PreviewKit
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

@MainActor
@Suite struct ViewBlocksTests {
    /// Noon UTC of the reference day (2026-12-10): the same day in every time zone the tests run in.
    private let now = Date(timeIntervalSince1970: 1_796_904_000)

    private func session(_ configure: (TempFolder) throws -> Void = { _ in }) async throws -> (
        VaultSession, TempFolder
    ) {
        let folder = try TempFolder()
        try folder.write("P/Zahrada.md", "---\nstatus: active\nprice: 10\n---\n# Zahrada\n")
        try folder.write("P/Kolo.md", "---\nstatus: idea\nprice: 5\n---\n# Kolo\n")
        try folder.write("T/Plan.md", "# Plan\n\n- [ ] Koupit hnojivo @2026-12-12 !!\n- [@] Bez termínu\n")
        try configure(folder)
        let session = try await makeIndexedSession(folder)
        session.now = { Date(timeIntervalSince1970: 1_796_904_000) }
        return (session, folder)
    }

    /// The narrow no-break space that newer ICU puts before `PM` is a plain space for these tests.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private func block(_ body: String) -> String { "# Poznámka\n\n```view\n\(body)\n```\n" }

    private func result(
        _ session: VaultSession, _ body: String
    ) async throws -> PreviewViewBlock {
        let results = await session.viewBlocks(in: block(body), now: now)
        return try #require(results.views[PreviewTaskView.key(forBlock: body)])
    }

    @Test func aDefinitionInTheBlockBecomesATable() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let view = try await result(
            session, "type: table\nsource: folder:P\ncolumns: [title, status, price]\nsort: title\ntotals: price sum")
        guard case .table(let table) = view.content else { Issue.record("not a table: \(view.content)"); return }
        #expect(table.columns.map(\.label) == ["title", "status", "price"])
        #expect(table.columns.map(\.isNumeric) == [false, false, true])
        let rows = table.groups.flatMap(\.rows)
        #expect(rows.map(\.title) == ["Kolo", "Zahrada"])
        #expect(rows.map(\.cells) == [["Kolo", "idea", "5"], ["Zahrada", "active", "10"]])
        // a row names its note by an index into the notes of the view
        #expect(rows.map { view.notes[$0.note] } == ["P/Kolo.md", "P/Zahrada.md"])
        #expect(table.totals == ["Total", "", "Σ 15"])
        #expect(table.rowCount == 2 && table.groups.first?.title == nil)
    }

    @Test func theCellsOfATableAreWrittenInTheFormOfTheLocale() async throws {
        let (session, folder) = try await session { folder in
            try folder.write("Q/Cena.md", "---\nprice: 1234.5\nwhen: 2026-12-10T15:05:00\n---\n# Cena\n")
        }
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let body = "type: table\nsource: folder:Q\ncolumns: [title, price, when]\ntotals: price sum"
        func cells(_ identifier: String) async throws -> ([String], [String]) {
            let results = await session.viewBlocks(in: block(body), now: now, locale: Locale(identifier: identifier))
            let view = try #require(results.views[PreviewTaskView.key(forBlock: body)])
            guard case .table(let table) = view.content else { Issue.record("not a table"); return ([], []) }
            return (table.groups.flatMap(\.rows).flatMap(\.cells).map(Self.plain), (table.totals ?? []).map(Self.plain))
        }
        let czech = try await cells("cs_CZ")
        #expect(czech.0 == ["Cena", "1 234,5", "10. 12. 2026 15:05"])
        #expect(czech.1 == ["Total", "Σ 1 234,5", ""])
        let american = try await cells("en_US")
        #expect(american.0.first == "Cena" && american.0[1] == "1,234.5")
        #expect(american.0[2].hasPrefix("12/10/2026") && american.0[2].hasSuffix("3:05 PM"))
        let british = try await cells("en_GB")
        #expect(british.0[2].hasPrefix("10/12/2026") && british.0[2].hasSuffix("15:05"))
    }

    @Test func aBoardAndACalendarAreEvaluatedLikeInTheWindow() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let board = try await result(session, "type: kanban\nitems: tasks")
        guard case .kanban(let kanban) = board.content else { Issue.record("not a board"); return }
        #expect(kanban.lanes.map(\.title) == ["Open", "In Progress", "Done"])
        let open = try #require(kanban.lanes.first?.cards.first)
        #expect(open.title == "Koupit hnojivo" && open.priority == 2 && open.state == "open")
        #expect(open.due == "2026-12-12" && board.notes[open.note] == "T/Plan.md")

        let calendarView = try await result(session, "type: calendar")
        guard case .calendar(let calendar) = calendarView.content else { Issue.record("not a calendar"); return }
        #expect(calendar.weekdays.count == 7)
        // whole weeks around December 2026: Monday 30 November to Sunday 3 January
        #expect(calendar.days.first?.date == "2026-11-30" && calendar.days.last?.date == "2027-01-03")
        #expect(calendar.days.first?.isOutside == true)
        let today = try #require(calendar.days.first { $0.isToday })
        #expect(today.date == "2026-12-10")
        let due = try #require(calendar.days.first { $0.date == "2026-12-12" }?.entries.first)
        #expect(due.text == "Koupit hnojivo" && due.state == "open" && due.priority == 2)
        #expect(calendar.undated.map(\.text) == ["Bez termínu"] && calendar.undated.first?.state == "progress")
    }

    @Test func aWrongDefinitionShowsTheErrorWithItsPosition() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let view = try await result(session, "type: table\ncolumns: [title]\nbogus: 1")
        #expect(view.content == .error("3:1: unknown key `bogus`"))
        #expect(view.notes.isEmpty)

        // the app can say it in its own language
        session.viewBlockTexts.definitionError = { kind in
            if case .missingKey(let key) = kind { return "chybí klíč `\(key)`" }
            return "jiná chyba"
        }
        let missing = try await result(session, "source: folder:P")
        #expect(missing.content == .error("1:1: chybí klíč `type`"))
    }

    @Test func aBlockCanReferToASavedView() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.openNewView(definition: "type: table\nsource: folder:P\ncolumns: [title]")
        try session.saveOpenView(as: "Projekty")

        let view = try await result(session, "view: Projekty")
        guard case .table(let table) = view.content else { Issue.record("not a table: \(view.content)"); return }
        #expect(table.rowCount == 2 && view.savedName == "Projekty")
        let results = await session.viewBlocks(in: block("view: Projekty"), now: now)
        #expect(results.sources[PreviewTaskView.key(forBlock: "view: Projekty")] == .saved("Projekty"))

        let missing = try await result(session, "view: Nikde")
        #expect(missing.content == .error("There is no saved view “Nikde”."))
        // the name is also accepted in quotes
        let quoted = try await result(session, "view: \"Projekty\"")
        #expect(quoted.savedName == "Projekty")
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeOfASavedViewBumpsTheRevisionEvenWithTheSameNameAndReadability() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.openNewView(definition: "type: table\nsource: folder:P\ncolumns: [title]")
        try session.saveOpenView(as: "Projekty")
        session.startSavedViewsWatch(interval: .milliseconds(50))
        // Reads started earlier (by `start()`, by the save) end with revisions of their own; the edit below has to
        // be told apart from them, so the test waits for the list that already holds the saved view (not for a
        // guessed time, which a busy machine overruns). Only the newest read sets the list, so none is left behind.
        await waitUntil(watching: { _ = session.savedViews }, until: { session.savedViews.map(\.name) == ["Projekty"] })
        let revision = session.savedViewsRevision
        let names = session.savedViews

        // Another window edits the definition; the list of views stays the same.
        guard
            case .success(let definition) = ViewDefinition.parse(
                block: "type: table\nsource: folder:T\ncolumns: [title]")
        else { Issue.record("wrong definition"); return }
        let edited = SavedView(name: "Projekty", definition: definition)
        try SavedViewStore(vault: session.vault).save(edited)
        await waitUntil(watching: { _ = session.savedViewsRevision }, until: { session.savedViewsRevision > revision })
        #expect(session.savedViewsRevision > revision)
        #expect(session.savedViews == names)
    }

    @Test func aLockedNoteNeverGetsIntoAResult() async throws {
        let (session, folder) = try await session { folder in
            try folder.write(
                "P/Tajne.md.n62lock", "---\nstatus: secret\nprice: 99\n---\n- [ ] Tajný úkol @2026-12-10\n")
        }
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let table = try await result(session, "type: table\nsource: folder:P\ncolumns: [title, status]\nsort: title")
        guard case .table(let model) = table.content else { Issue.record("not a table"); return }
        #expect(model.rowCount == 2)
        #expect(!table.notes.contains { $0.hasSuffix(".n62lock") })
        let board = try await result(session, "type: kanban\nitems: notes\nsource: folder:P\nby: status")
        guard case .kanban(let kanban) = board.content else { Issue.record("not a board"); return }
        #expect(kanban.lanes.flatMap(\.cards).count == 2)
        #expect(!kanban.lanes.map(\.title).contains("secret"))
        let calendar = try await result(session, "type: calendar")
        guard case .calendar(let days) = calendar.content else { Issue.record("not a calendar"); return }
        #expect(!days.days.flatMap(\.entries).contains { $0.text.contains("Tajný") })
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeOfTheIndexChangesTheResult() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let body = "type: table\nsource: folder:P\ncolumns: [title]"
        let before = try await result(session, body)
        guard case .table(let first) = before.content else { Issue.record("not a table"); return }
        #expect(first.rowCount == 2)

        let revision = session.indexRevision
        try folder.write("P/Nová.md", "---\nstatus: idea\n---\n# Nová\n")
        await waitUntil(watching: { _ = session.indexRevision }, until: { session.indexRevision != revision })
        #expect(session.indexRevision != revision)

        let after = try await result(session, body)
        guard case .table(let second) = after.content else { Issue.record("not a table"); return }
        #expect(second.rowCount == 3)
        #expect(after != before)
    }

    @Test func aBlockOfAnyOtherLanguageOrANoteWithoutBlocksHasNoResult() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        #expect(await session.viewBlocks(in: "# Nic\n\n```tasks\nview: today\n```\n", now: now) == ViewBlockResults())
        // the same text twice is one result
        let twice = "```view\ntype: table\n```\n\n```view\ntype: table\n```\n"
        #expect(await session.viewBlocks(in: twice, now: now).views.count == 1)
    }

    @Test func aHugeResultIsCutAndCounted() async throws {
        let (session, folder) = try await session { folder in
            for number in 0..<(PreviewViewBlock.maxItems + 20) {
                try folder.write("Many/N\(number).md", "# N\(number)\n")
            }
        }
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let view = try await result(session, "type: table\nsource: folder:Many\ncolumns: [title]")
        guard case .table(let table) = view.content else { Issue.record("not a table"); return }
        #expect(table.rowCount == PreviewViewBlock.maxItems + 20)
        #expect(table.groups.flatMap(\.rows).count == PreviewViewBlock.maxItems && view.hidden == 20)
    }
}
