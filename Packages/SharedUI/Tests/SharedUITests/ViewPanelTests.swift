import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

@MainActor
private func viewsSession() async throws -> (VaultSession, TempFolder) {
    let folder = try TempFolder()
    try folder.write("P/Zahrada.md", "---\nstatus: active\nprice: 10\n---\n# Zahrada\n")
    try folder.write("P/Kolo.md", "---\nstatus: idea\nprice: 5\n---\n# Kolo\n")
    try folder.write("T/Plan.md", "# Plan\n\n- [ ] Koupit hnojivo @2026-12-12\n- [ ] Bez termínu\n")
    let session = try await makeIndexedSession(folder)
    // Noon UTC of the reference day: the same day in every time zone the tests run in.
    session.now = { Date(timeIntervalSince1970: 1_796_904_000) }
    return (session, folder)
}

@MainActor
private func openView(_ session: VaultSession, _ text: String) async throws -> ViewPanelModel {
    guard case .success(let definition) = ViewDefinition.parse(block: text) else { throw ViewEditError.unknownLane("") }
    let model = ViewPanelModel(
        vault: session.vault, index: session.index, definition: definition, now: session.now)
    await model.reload()
    return model
}

@MainActor
@Suite struct ViewPanelTests {
    @Test func aTableShowsTheNotesAndWritesACellToTheFile() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(
            session, "type: table\nsource: folder:P\ncolumns: [title, status, price]\nsort: title")
        guard case .table(let table)? = model.result else { Issue.record("no table"); return }
        #expect(table.rows.map(\.title) == ["Kolo", "Zahrada"])
        let row = try #require(table.rows.first { $0.title == "Zahrada" })
        #expect(model.canEdit(column: "status"))
        #expect(!model.canEdit(column: "title"))

        await model.setCell(row: row, column: "status", text: "done")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Zahrada.md"), encoding: .utf8)
        #expect(text == "---\nstatus: done\nprice: 10\n---\n# Zahrada\n")
        #expect(model.actionFailure == nil)
    }

    @Test func aCellThatIsNotOfTheColumnTypeIsNotAccepted() async throws {
        let (session, _) = try await viewsSession()
        let model = try await openView(session, "type: table\nsource: folder:P\ncolumns: [title, price:number]")
        #expect(model.accepts("12", inColumn: "price"))
        #expect(!model.accepts("abc", inColumn: "price"))
        #expect(model.accepts("", inColumn: "price"))
    }

    @Test func aStaleCellEditIsRefusedAndTheFileKeepsTheOtherChange() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(session, "type: table\nsource: folder:P\ncolumns: [title, status]")
        guard case .table(let table)? = model.result, let row = table.rows.first(where: { $0.title == "Zahrada" })
        else { Issue.record("no table"); return }
        try folder.write("P/Zahrada.md", "---\nstatus: paused\nprice: 10\n---\n# Zahrada\n")
        await model.setCell(row: row, column: "status", text: "done")
        #expect(model.actionFailure != nil)
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Zahrada.md"), encoding: .utf8)
        #expect(text.contains("status: paused"))
    }

    @Test func movingACardOfANoteBoardChangesTheProperty() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(
            session, "type: kanban\nitems: notes\nsource: folder:P\nby: status\nlanes: [idea, active, done]")
        guard case .kanban(let board)? = model.result else { Issue.record("no board"); return }
        #expect(board.lanes.map(\.id) == ["idea", "active", "done"])
        await model.moveCard("P/Kolo.md", toLane: "done")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Kolo.md"), encoding: .utf8)
        #expect(text.contains("status: done"))
    }

    @Test func movingATaskInTheCalendarRewritesItsDate() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(session, "type: calendar")
        guard case .calendar(let calendar)? = model.result else { Issue.record("no calendar"); return }
        #expect(calendar.range.lowerBound <= TaskDateFixture.first && calendar.range.upperBound >= TaskDateFixture.last)
        let entry = try #require(calendar.days.flatMap(\.entries).first { $0.text.contains("hnojivo") })
        await model.moveEntry(entry.id, toDay: TaskDateFixture.moved)
        let text = try String(contentsOf: folder.url.appendingPathComponent("T/Plan.md"), encoding: .utf8)
        #expect(text.contains("Koupit hnojivo @2026-12-15"))

        // A task without a date gets one when dropped on a day.
        guard case .calendar(let updated)? = model.result, let undated = updated.undated.first else {
            Issue.record("no undated task")
            return
        }
        await model.moveEntry(undated.id, toDay: TaskDateFixture.moved)
        let after = try String(contentsOf: folder.url.appendingPathComponent("T/Plan.md"), encoding: .utf8)
        #expect(after.contains("Bez termínu @2026-12-15"))
    }

    @Test func theCalendarShowsWholeWeeksAroundTheMonth() async throws {
        let (session, _) = try await viewsSession()
        let model = try await openView(session, "type: calendar")
        // December 2026 starts on Tuesday and ends on Thursday: Monday 2026-11-30 to Sunday 2027-01-03.
        guard case .calendar(let calendar)? = model.result else { Issue.record("no calendar"); return }
        #expect(calendar.range.lowerBound.description == "2026-11-30")
        #expect(calendar.range.upperBound.description == "2027-01-03")
        await model.showMonth(offset: 1)
        #expect(model.month.description == "2027-01-01")
        await model.showCurrentMonth()
        #expect(model.month.description == "2026-12-01")
    }

    @Test func savingAViewListsItAndOpeningItGivesTheSameDefinition() async throws {
        let (session, folder) = try await viewsSession()
        session.openNewView(.table)
        let model = try #require(session.openView)
        #expect(model.hasUnsavedChanges)
        try session.saveOpenView(as: "Projekty")
        #expect(model.name == "Projekty")
        #expect(!model.hasUnsavedChanges)
        #expect(await eventually { session.savedViews == [SavedViewItem(name: "Projekty", isReadable: true)] })
        #expect(
            FileManager.default.fileExists(
                atPath: folder.url.appendingPathComponent(".note62/views/Projekty.json").path))

        session.closeView()
        session.openSavedView("Projekty")
        #expect(session.openView?.definition == model.definition)

        try session.deleteSavedView("Projekty")
        #expect(await eventually { session.savedViews.isEmpty })
    }

    @Test func aRefusedCellEditReportsThatNothingWasWritten() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(session, "type: table\nsource: folder:P\ncolumns: [title, status]")
        guard case .table(let table)? = model.result, let row = table.rows.first(where: { $0.title == "Zahrada" })
        else { Issue.record("no table"); return }
        try folder.write("P/Zahrada.md", "---\nstatus: paused\nprice: 10\n---\n# Zahrada\n")
        #expect(await model.setCell(row: row, column: "status", text: "done") == false)
        #expect(await model.setCell(row: row, column: "status", text: row.cells[1].displayText) == true)
    }

    @Test func saveAsDoesNotReplaceAnotherViewUnlessAsked() async throws {
        let (session, folder) = try await viewsSession()
        session.openNewView(.table)
        try session.saveOpenView(as: "Projekty")
        session.openNewView(.calendar)
        let calendar = try #require(session.openView)
        #expect(throws: ViewSaveError.exists("Projekty")) { try session.saveOpenView(as: "Projekty") }
        #expect(calendar.name == nil)
        let file = folder.url.appendingPathComponent(".note62/views/Projekty.json")
        #expect(try String(contentsOf: file, encoding: .utf8).contains("table"))

        try session.saveOpenView(as: "Projekty", replacing: true)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("calendar"))
        // Saving a view under its own name is not a replacement of another view.
        try session.saveOpenView(as: "Projekty")
    }

    @Test func aDeletedViewThatIsOpenCountsAsNotSaved() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        let model = try #require(session.openView)
        try session.saveOpenView(as: "Projekty")
        #expect(!model.hasUnsavedChanges)
        try session.deleteSavedView("Projekty")
        #expect(model.name == nil)
        #expect(model.hasUnsavedChanges)
    }

    @Test func manyIndexChangesEvaluateTheViewOnlyOnce() async throws {
        let (session, _) = try await viewsSession()
        session.openNewView(.table)
        let model = try #require(session.openView)
        #expect(await eventually { model.result != nil })
        let before = model.reloadCount
        for _ in 0..<20 { session.refreshOpenView() }
        #expect(await eventually { model.reloadCount > before })
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.reloadCount == before + 1)
    }

    @Test func aDefinitionWithAnErrorIsNotApplied() async throws {
        let (session, _) = try await viewsSession()
        let model = try await openView(session, "type: table")
        let before = model.definition
        let error = await model.setDefinition(text: "type: table\ncolumns: [title]\nbogus: 1")
        #expect(error?.line == 3)
        #expect(model.definition == before)
        #expect(await model.setDefinition(text: "type: table\ncolumns: [title]") == nil)
    }

    @Test func openingANoteClosesTheView() async throws {
        let (session, _) = try await viewsSession()
        session.openNewView(.calendar)
        #expect(session.openView != nil)
        session.open("P/Kolo.md")
        #expect(session.openView == nil)
    }
}

private enum TaskDateFixture {
    static let first = TaskDate(year: 2026, month: 12, day: 1)!
    static let last = TaskDate(year: 2026, month: 12, day: 31)!
    static let moved = TaskDate(year: 2026, month: 12, day: 15)!
}
