import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

private let note = "---\nstatus: active\n---\n- [ ] old\n"

/// A session with a note that has a task and a property, and another note to go to.
@MainActor
private struct Fixture {
    let folder: TempFolder
    let session: VaultSession
    let edit = FieldEdit()

    init() async throws {
        folder = try TempFolder()
        try folder.write("P/A.md", note)
        try folder.write("B.md", "B\n")
        session = try await makeIndexedSession(folder)
    }

    var text: String {
        get throws { try String(contentsOf: folder.url.appendingPathComponent("P/A.md"), encoding: .utf8) }
    }

    /// The text of the task is typed over in the view of the tasks without a date.
    func typeTask(_ typed: String) async throws {
        let model = session.showTaskView(.noDate)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        model.beginTextEdit(of: row, in: edit)
        edit.text = typed
    }

    /// The `status` cell of a table is typed over.
    func typeCell(_ typed: String) async throws {
        #expect(session.openNewView(definition: "type: table\nsource: folder:P\ncolumns: [title, status]") == nil)
        let model = try #require(session.openView)
        let loaded = await eventually {
            if case .table(let table)? = model.result { !table.rows.isEmpty } else { false }
        }
        #expect(loaded)
        guard case .table(let table)? = model.result, let row = table.rows.first else {
            Issue.record("no table")
            return
        }
        edit.text = "active"
        model.beginCellEdit(edit, row: row, column: "status", value: row.cells[1], in: session)
        edit.text = typed
    }
}

@MainActor @Suite struct FieldEditTests {
    @Test func closingTheVaultWritesTheTypedTaskText() async throws {
        let fixture = try await Fixture()
        try await fixture.typeTask("new")
        fixture.session.stop()
        #expect(try fixture.text.contains("- [ ] new\n"))
    }

    @Test func anotherNoteWritesTheTypedTaskText() async throws {
        let fixture = try await Fixture()
        defer { fixture.session.stop() }
        try await fixture.typeTask("new")
        fixture.session.open("B.md")
        #expect(try fixture.text.contains("- [ ] new\n"))
    }

    @Test func anAbandonedEditWritesNothing() async throws {
        let fixture = try await Fixture()
        try await fixture.typeTask("new")
        fixture.edit.cancel()
        fixture.session.stop()
        #expect(try fixture.text == note)
    }

    /// The window stays on the view (a click on the active tab): the field learns that its text was written.
    @Test func aCommitBySessionEndsTheEdit() async throws {
        let fixture = try await Fixture()
        defer { fixture.session.stop() }
        try await fixture.typeTask("new")
        #expect(fixture.edit.isActive)
        fixture.session.commitPendingForms()
        #expect(!fixture.edit.isActive)
        #expect(try fixture.text.contains("- [ ] new\n"))
    }

    @Test func aRemovedFilterTakesNoLateText() async throws {
        let fixture = try await Fixture()
        defer { fixture.session.stop() }
        #expect(
            fixture.session.openNewView(definition: "type: table\nsource: folder:P\ncolumns: [title, status]") == nil)
        let query = ViewQueryEditorModel(panel: try #require(fixture.session.openView))
        #expect(await query.addFilter(ViewFilter(field: "title", condition: .isNotEmpty)))
        #expect(await query.addFilter(ViewFilter(field: "status", condition: .isNotEmpty)))
        let removed = query.filterIDs[0]
        #expect(await query.removeFilter(at: 0))
        #expect(await query.editFilter(removed) { $0.field = "late" } == false)
        #expect(await query.setOperand("late", ofFilter: removed) == false)
        #expect(query.shownDefinition.filters.map(\.field) == ["status"])
    }

    @Test func closingTheVaultWritesTheTypedCell() async throws {
        let fixture = try await Fixture()
        try await fixture.typeCell("done")
        fixture.session.stop()
        #expect(try fixture.text.contains("status: done\n"))
    }

    @Test func anotherNoteWritesTheTypedCell() async throws {
        let fixture = try await Fixture()
        defer { fixture.session.stop() }
        try await fixture.typeCell("done")
        fixture.session.open("B.md")
        #expect(try fixture.text.contains("status: done\n"))
    }

    @Test func aCellChangedMeanwhileReportsThatNothingWasStored() async throws {
        let fixture = try await Fixture()
        defer { fixture.session.stop() }
        try await fixture.typeCell("done")
        try fixture.folder.write("P/A.md", "---\nstatus: other\n---\n")
        fixture.session.commitPendingForms()
        #expect(fixture.edit.stored == false)
        #expect(try fixture.text == "---\nstatus: other\n---\n")
    }

    @Test func anUntouchedCellWritesNothing() async throws {
        let fixture = try await Fixture()
        try await fixture.typeCell("active")
        fixture.session.stop()
        #expect(try fixture.text == note)
    }
}
