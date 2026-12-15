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

private func parsedDefinition(_ text: String) -> ViewDefinition? {
    if case .success(let definition) = ViewDefinition.parse(block: text) { return definition }
    return nil
}

private final class DayClock: @unchecked Sendable {
    var date: Date
    init(_ date: Date) { self.date = date }
}

@MainActor
private func eventuallyAsync(timeout: Double = 10, _ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        if Task.isCancelled { return false }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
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

    /// A note that is being encrypted is not written by a view: the change would be lost with the plain file.
    @Test func aCellOfANoteThatIsBeingLockedIsNotWritten() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(session, "type: table\nsource: folder:P\ncolumns: [title, status]")
        guard case .table(let table)? = model.result, let row = table.rows.first(where: { $0.title == "Zahrada" })
        else { Issue.record("no table"); return }
        model.isBeingLocked = { $0 == "P/Zahrada.md" }
        #expect(await model.setCell(row: row, column: "status", text: "done") == false)
        #expect(model.actionFailure as? ViewEditError == .noteBeingLocked(path: "P/Zahrada.md"))
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Zahrada.md"), encoding: .utf8)
        #expect(text == "---\nstatus: active\nprice: 10\n---\n# Zahrada\n")
    }

    /// The session tells the views of its tab which notes are being locked.
    @Test func aViewOfTheSessionKnowsWhichNotesAreBeingLocked() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        #expect(session.openNewView(definition: "type: table\nsource: folder:P\ncolumns: [title, status]") == nil)
        let model = try #require(session.openView)
        #expect(!model.isBeingLocked("P/Zahrada.md"))
        session.pathsBeingLocked.insert("P/Zahrada.md")
        #expect(model.isBeingLocked("P/Zahrada.md"))
    }

    @Test func aCellThatIsNotOfTheColumnTypeIsNotAccepted() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        let model = try await openView(session, "type: table\nsource: folder:P\ncolumns: [title, price:number]")
        #expect(model.accepts("12", inColumn: "price"))
        #expect(!model.accepts("abc", inColumn: "price"))
        #expect(model.accepts("", inColumn: "price"))
    }

    @Test func aCellTypedInTheLocaleIsWrittenInTheStoredForm() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(
            session, "type: table\nsource: folder:P\ncolumns: [title, price:number, due:date]\nsort: title")
        model.locale = Locale(identifier: "cs_CZ")
        #expect(model.accepts("1 234,5", inColumn: "price"))
        #expect(model.accepts("24. 12. 2026", inColumn: "due"))
        #expect(!model.accepts("24/12/2026 x", inColumn: "due"))
        guard case .table(let table)? = model.result, let row = table.rows.first(where: { $0.title == "Zahrada" })
        else { Issue.record("no table"); return }
        await model.setCell(row: row, column: "price", text: "1 234,5")
        #expect(model.actionFailure == nil)
        guard case .table(let next)? = model.result, let again = next.rows.first(where: { $0.title == "Zahrada" })
        else { Issue.record("no table"); return }
        await model.setCell(row: again, column: "due", text: "24. 12. 2026 9:30")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Zahrada.md"), encoding: .utf8)
        #expect(text.contains("price: 1234.5"))
        #expect(text.contains("due: 2026-12-24T09:30:00"))
        #expect(!text.contains(","))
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
        await model.moveCard(
            "P/Kolo.md", fromVault: model.vaultIdentity, snapshot: model.dragSnapshot(), toLane: "done")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Kolo.md"), encoding: .utf8)
        #expect(text.contains("status: done"))
    }

    @Test func movingATaskInTheCalendarRewritesItsDate() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(session, "type: calendar")
        guard case .calendar(let calendar)? = model.result else { Issue.record("no calendar"); return }
        #expect(calendar.range.lowerBound <= TaskDateFixture.first && calendar.range.upperBound >= TaskDateFixture.last)
        let entry = try #require(calendar.days.flatMap(\.entries).first { $0.text.contains("hnojivo") })
        await model.moveEntry(
            entry.id, fromVault: model.vaultIdentity, snapshot: model.dragSnapshot(), toDay: TaskDateFixture.moved)
        let text = try String(contentsOf: folder.url.appendingPathComponent("T/Plan.md"), encoding: .utf8)
        #expect(text.contains("Koupit hnojivo @2026-12-15"))

        // A task without a date gets one when dropped on a day.
        guard case .calendar(let updated)? = model.result, let undated = updated.undated.first else {
            Issue.record("no undated task")
            return
        }
        await model.moveEntry(
            undated.id, fromVault: model.vaultIdentity, snapshot: model.dragSnapshot(), toDay: TaskDateFixture.moved)
        let after = try String(contentsOf: folder.url.appendingPathComponent("T/Plan.md"), encoding: .utf8)
        #expect(after.contains("Bez termínu @2026-12-15"))
    }

    @Test func theCalendarShowsWholeWeeksAroundTheMonth() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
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
        #expect(await eventually { session.savedViews.map(\.name) == ["Projekty"] })
        #expect(
            FileManager.default.fileExists(
                atPath: folder.url.appendingPathComponent(".note62/views/Projekty.json").path))

        session.closeView()
        session.openSavedView("Projekty")
        #expect(session.openView?.definition == model.definition)

        try session.deleteSavedView("Projekty")
        #expect(await eventually { session.savedViews.isEmpty })
    }

    @Test func savedTaskViewsFollowAddingRenamingAndDeleting() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        let store = SavedViewStore(vault: session.vault)
        func save(_ name: String, _ text: String) throws {
            try store.save(SavedView(name: name, definitionText: text))
        }
        try save("Tabulka", "type: table")
        try save("Poznamky", "type: kanban\nitems: notes\nby: status")
        try save("Rozhrani", "type: kanban\nitems: tasks")
        try save("Kalendar", "type: calendar")
        try save("Novy", "type: hologram")
        session.refreshSavedViews()
        #expect(await eventually { session.savedViews.count == 5 })
        #expect(session.savedTaskViews.map(\.name).sorted() == ["Kalendar", "Rozhrani"])
        #expect(session.savedTaskViews.map(\.isReadable) == [true, true])

        // Saving a new board of tasks, renaming one and deleting one show in the list.
        session.openNewView(.taskBoard)
        try session.saveOpenView(as: "Sprint")
        #expect(await eventually { session.savedTaskViews.map(\.name).contains("Sprint") })
        try session.renameSavedView("Rozhrani", to: "Hotovo")
        #expect(
            await eventually {
                let names = session.savedTaskViews.map(\.name)
                return names.contains("Hotovo") && !names.contains("Rozhrani")
            })
        try session.deleteSavedView("Kalendar")
        #expect(await eventually { !session.savedTaskViews.map(\.name).contains("Kalendar") })
        #expect(session.savedTaskViews.map(\.name).sorted() == ["Hotovo", "Sprint"])
        // The list of the views keeps all of them.
        #expect(session.savedViews.count == 5)
    }

    @Test func aViewSavedByAnotherWindowAppearsInTheList() async throws {
        let (session, folder) = try await viewsSession()
        defer { session.stop() }
        session.startSavedViewsWatch(interval: .milliseconds(50))
        // The first read of the list is done (and empty) before the other window writes anything.
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.savedViews.isEmpty)
        // Another window (or a synchronized device) writes the file; this session did nothing.
        let views = folder.url.appendingPathComponent(".note62/views", isDirectory: true)
        try FileManager.default.createDirectory(at: views, withIntermediateDirectories: true)
        let saved = SavedView(name: "Cizi", definition: try #require(parsedDefinition("type: table")))
        try SavedViewStore(vault: session.vault).save(saved)
        #expect(await eventually { session.savedViews.map(\.name) == ["Cizi"] })
        try await Task.sleep(for: .milliseconds(300))
        try FileManager.default.removeItem(at: views.appendingPathComponent("Cizi.json"))
        #expect(await eventually { session.savedViews.isEmpty })
    }

    @Test func overlappingEditsOfOneNoteDoNotLoseEachOther() async throws {
        let folder = try TempFolder()
        let keys = (0..<10).map { "k\($0)" }
        try folder.write("N.md", "---\n" + keys.map { "\($0): a\n" }.joined() + "---\n# N\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try await openView(session, "type: table\ncolumns: [title, " + keys.joined(separator: ", ") + "]")
        guard case .table(let table)? = model.result, let row = table.rows.first else {
            Issue.record("no table")
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for key in keys { group.addTask { await model.setCell(row: row, column: key, text: "b") } }
        }
        let text = try String(contentsOf: folder.url.appendingPathComponent("N.md"), encoding: .utf8)
        #expect(keys.allSatisfy { text.contains("\($0): b") })
    }

    @Test func aDropFromAnotherVaultIsRefused() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(
            session, "type: kanban\nitems: notes\nsource: folder:P\nby: status\nlanes: [idea, active, done]")
        await model.moveCard("P/Kolo.md", fromVault: UUID(), snapshot: model.dragSnapshot(), toLane: "done")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Kolo.md"), encoding: .utf8)
        #expect(text.contains("status: idea"))
    }

    @Test func aDropIsCheckedAgainstWhatTheDragStartedFrom() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(
            session, "type: kanban\nitems: notes\nsource: folder:P\nby: status\nlanes: [idea, active, paused, done]")
        let snapshot = model.dragSnapshot()
        // The note changes on disk during the drag, and the view already shows it when the card is dropped.
        try folder.write("P/Kolo.md", "---\nstatus: paused\nprice: 5\n---\n# Kolo\n")
        let refreshed = await eventuallyAsync {
            await model.reload()
            guard case .kanban(let board)? = model.result else { return false }
            return board.lanes.first { $0.id == "paused" }?.cards.isEmpty == false
        }
        #expect(refreshed)
        await model.moveCard("P/Kolo.md", fromVault: model.vaultIdentity, snapshot: snapshot, toLane: "done")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Kolo.md"), encoding: .utf8)
        #expect(text.contains("status: paused"))
        #expect(model.actionFailure != nil)
    }

    @Test func aDropOnABoardGroupedByAnotherPropertyIsRefused() async throws {
        let (session, folder) = try await viewsSession()
        let source = try await openView(
            session, "type: kanban\nitems: notes\nsource: folder:P\nby: status\nlanes: [idea, active, done]")
        let destination = try await openView(
            session, "type: kanban\nitems: notes\nsource: folder:P\nby: price\nlanes: [5, 10, done]")
        await destination.moveCard(
            "P/Kolo.md", fromVault: destination.vaultIdentity, snapshot: source.dragSnapshot(), toLane: "done")
        let text = try String(contentsOf: folder.url.appendingPathComponent("P/Kolo.md"), encoding: .utf8)
        #expect(text.contains("status: idea") && text.contains("price: 5"))
        // The same grouping is accepted.
        let same = try await openView(
            session, "type: kanban\nitems: notes\nsource: folder:P\nby: status\nlanes: [idea, active, done]")
        await same.moveCard(
            "P/Kolo.md", fromVault: same.vaultIdentity, snapshot: source.dragSnapshot(), toLane: "done")
        let moved = try String(contentsOf: folder.url.appendingPathComponent("P/Kolo.md"), encoding: .utf8)
        #expect(moved.contains("status: done"))
    }

    @Test func aCalendarDropIsCheckedAgainstWhatTheDragStartedFrom() async throws {
        let (session, folder) = try await viewsSession()
        let model = try await openView(session, "type: calendar")
        guard case .calendar(let calendar)? = model.result,
            let entry = calendar.days.flatMap(\.entries).first(where: { $0.text.contains("hnojivo") })
        else { Issue.record("no entry"); return }
        let snapshot = model.dragSnapshot()
        try folder.write("T/Plan.md", "# Plan\n\n- [ ] Koupit hnojivo jinak @2026-12-12\n- [ ] Bez termínu\n")
        let refreshed = await eventuallyAsync {
            await model.reload()
            guard case .calendar(let current)? = model.result else { return false }
            return current.days.flatMap(\.entries).contains { $0.text.contains("jinak") }
        }
        #expect(refreshed)
        await model.moveEntry(
            entry.id, fromVault: model.vaultIdentity, snapshot: snapshot, toDay: TaskDateFixture.moved)
        let text = try String(contentsOf: folder.url.appendingPathComponent("T/Plan.md"), encoding: .utf8)
        #expect(text.contains("@2026-12-12"))
        #expect(model.actionFailure != nil)
    }

    @Test func anOpenViewFollowsTheDay() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        defer { session.stop() }
        let clock = DayClock(Date(timeIntervalSince1970: 1_796_904_000))
        session.now = { clock.date }
        session.openNewView(definition: "type: calendar")
        let model = try #require(session.openView)
        func todayMarked() -> TaskDate? {
            guard case .calendar(let calendar)? = model.result else { return nil }
            return calendar.days.first(where: \.isToday)?.date
        }
        #expect(await eventually { todayMarked() != nil })
        let first = todayMarked()
        clock.date = clock.date.addingTimeInterval(86_400)
        session.dayNotifications.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await eventually { todayMarked() != nil && todayMarked() != first })
    }

    @Test func aCellEditIsCheckedAgainstTheValueWhereItStarted() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        let model = try await openView(session, "type: table\nsource: folder:P\ncolumns: [title, status]")
        guard case .table(let table)? = model.result, var old = table.rows.first else {
            Issue.record("no table")
            return
        }
        old.cells[1] = ViewValue.infer("old")
        var new = old
        new.cells[1] = ViewValue.infer("disk")
        var baseline = CellEditBaseline()
        #expect(baseline.expectation(currentRow: old, currentValue: ViewValue.infer("old")).row == old)
        baseline.begin(row: old, value: ViewValue.infer("old"))
        // The note changed on disk while the cell was being typed in: the expectation stays the first one.
        baseline.begin(row: new, value: ViewValue.infer("disk"))
        let expected = baseline.expectation(currentRow: new, currentValue: ViewValue.infer("disk"))
        #expect(expected.row == old && expected.value == ViewValue.infer("old"))
        baseline.end()
        #expect(baseline.expectation(currentRow: new, currentValue: ViewValue.infer("disk")).row == new)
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

    @Test func aDeletedViewThatIsOpenStaysInItsTabAsADraft() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        let model = try #require(session.openView)
        try session.saveOpenView(as: "Projekty")
        try session.deleteSavedView("Projekty")
        guard case .draft(let id)? = session.activeTab?.view else {
            Issue.record("the tab does not show a draft: \(String(describing: session.activeTab?.view))")
            return
        }
        #expect(session.draftModel(id) === model)
        // Showing the tab again finds the model, not the file that is gone.
        session.showView(.draft(id))
        #expect(session.openView === model)
    }

    @Test func manyIndexChangesEvaluateTheViewOnlyOnce() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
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
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        let model = try await openView(session, "type: table")
        let before = model.definition
        let error = await model.setDefinition(text: "type: table\ncolumns: [title]\nbogus: 1")
        #expect(error?.line == 3)
        #expect(model.definition == before)
        #expect(await model.setDefinition(text: "type: table\ncolumns: [title]") == nil)
    }

    @Test func openingANoteClosesTheView() async throws {
        let (session, folder) = try await viewsSession()
        defer { withExtendedLifetime(folder) {} }  // the folder is removed when it is released
        session.openNewView(.calendar)
        #expect(session.openView != nil)
        session.open("P/Kolo.md")
        #expect(session.openView == nil)
    }

    @Test func theActiveContentTellsWhichSectionOfThePanelItBelongsTo() async throws {
        let (session, _) = try await viewsSession()
        #expect(session.activeContent == .none)
        session.open("P/Kolo.md")
        #expect(session.activeContent == .note)
        session.showTaskView(.today)
        #expect(session.activeContent == .taskView)
        session.openNewView(.taskBoard)
        #expect(session.activeContent == .view(showsTasks: true))
        session.openNewView(.table)
        #expect(session.activeContent == .view(showsTasks: false))
        session.open("P/Kolo.md")
        #expect(session.activeContent == .note)
    }
}

private enum TaskDateFixture {
    static let first = TaskDate(year: 2026, month: 12, day: 1)!
    static let last = TaskDate(year: 2026, month: 12, day: 31)!
    static let moved = TaskDate(year: 2026, month: 12, day: 15)!
}
