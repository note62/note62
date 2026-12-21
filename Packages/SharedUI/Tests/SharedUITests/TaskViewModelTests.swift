import EditorKit
import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// A session with an index and an editor that saves at once (the tests do not wait for the autosave).
@MainActor
private func taskSession(_ folder: TempFolder) async throws -> VaultSession {
    try await makeIndexedSession(folder)
}

private func day(_ offset: Int) throws -> TaskDate {
    let today = try #require(TaskDate(Date(), in: .current))
    return try #require(today.adding(days: offset))
}

/// The date of noon, `offset` days from now, so that a day more or less is never in doubt.
private func noon(_ offset: Int) throws -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let start = calendar.startOfDay(for: Date())
    let date = try #require(calendar.date(byAdding: .day, value: offset, to: start))
    return try #require(calendar.date(byAdding: .hour, value: 12, to: date))
}

@MainActor
private func shown(_ model: TaskViewModel) -> [String] { model.sections.flatMap(\.rows).map(\.task.text) }

/// Evaluates the view again until `condition` holds (the index follows a written file a moment later).
@MainActor
private func reload(_ model: TaskViewModel, now: Date? = nil, until condition: () -> Bool = { true }) async -> Bool {
    for _ in 0..<200 {
        await model.reload(now: now)
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}

@MainActor
@Suite struct TaskViewModelTests {
    // MARK: Views and filters

    @Test func showsTheFixedViewsOverTheIndex() async throws {
        let folder = try TempFolder()
        let today = try day(0)
        try folder.write(
            "A.md",
            """
            - [ ] late @\(try day(-1))
            - [ ] due today @\(today)
            - [@] working #x
            - [ ] soon @\(try day(3))
            - [ ] no date
            - [x] finished done:\(today)
            """)
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        #expect(shown(model) == ["late", "due today"])
        #expect(model.sections.map(\.kind) == [.overdue, .today])
        #expect(model.sections.first?.rows.first?.isOverdue == true)

        model.select(.upcoming)
        await model.reload()
        #expect(shown(model) == ["soon"])
        model.select(.inProgress)
        await model.reload()
        #expect(shown(model) == ["working"])
        model.select(.noDate)
        await model.reload()
        #expect(shown(model) == ["no date"])
        model.select(.done)
        await model.reload()
        #expect(shown(model) == ["finished"])
        model.select(.tag("x"))
        await model.reload()
        #expect(shown(model) == ["working"])
        model.select(.overdue)
        await model.reload()
        #expect(shown(model) == ["late"])
    }

    @Test func filtersByFolderTagAndPriority() async throws {
        let folder = try TempFolder()
        let today = try day(0)
        try folder.write("Projects/Bike.md", "- [ ] chain @\(today) !! #bike\n- [ ] brakes @\(today) #bike\n")
        try folder.write("Projects/Archive/Old.md", "- [ ] old chain @\(today) !! #bike\n")
        try folder.write("Home.md", "- [ ] dishes @\(today) !!! #home\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        #expect(model.count == 4)
        #expect(model.folders == ["Projects", "Projects/Archive"])
        #expect(model.tags == ["bike", "home"])

        model.folder = "Projects"
        #expect(Set(shown(model)) == ["chain", "brakes", "old chain"])
        model.folder = "Projects/Archive"
        #expect(shown(model) == ["old chain"])
        model.folder = nil

        model.tagFilter = "home"
        #expect(shown(model) == ["dishes"])
        model.tagFilter = "bike"
        model.priority = .medium
        #expect(Set(shown(model)) == ["chain", "old chain"])
        model.folder = "Projects"
        model.tagFilter = nil
        #expect(Set(shown(model)) == ["chain", "old chain"])
        #expect(model.isFiltered)
        model.clearFilters()
        #expect(model.count == 4 && !model.isFiltered)
    }

    @Test func theTagOfAViewByTagIsTheTagFilter() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one #a\n- [ ] two #b\n- [x] three #a\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.tag("a"))
        await model.reload()
        #expect(model.selectedTag == "a")
        #expect(shown(model) == ["one"])
        model.selectedTag = "b"
        await model.reload()
        #expect(model.kind == .tag("b") && shown(model) == ["two"])
    }

    @Test func theSidebarListsTheTagsOfTheOpenTasks() async throws {
        let folder = try TempFolder()
        try folder.write(
            "A.md",
            """
            - [ ] one @\(try day(-2)) #a
            - [ ] two #a #b
            - [@] three @\(try day(400)) #b
            - [x] four #c
            """)
        let session = try await taskSession(folder)
        defer { session.stop() }
        session.taskTagsDidAppear()
        #expect(
            await eventually {
                session.taskTags == [TaskTagCount(name: "a", count: 2), TaskTagCount(name: "b", count: 2)]
            })
    }

    @Test func theDoneViewLooksBackSevenOrThirtyDays() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [x] recent done:\(try day(-2))\n- [x] older done:\(try day(-20))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.done)
        await model.reload()
        #expect(shown(model) == ["recent"])
        model.doneDays = 30
        #expect(model.needsReload)
        await model.reload()
        #expect(shown(model) == ["recent", "older"])
    }

    @Test func aNewDayMovesTheTasks() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] tomorrow @\(try day(1))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload(now: try noon(0))
        #expect(shown(model).isEmpty)
        await model.reload(now: try noon(1))
        #expect(shown(model) == ["tomorrow"] && model.sections.first?.kind == .today)
        await model.reload(now: try noon(2))
        #expect(model.sections.first?.kind == .overdue)
        #expect(model.sections.first?.rows.first?.isOverdue == true)
        // The session tells the views when the day changes.
        let before = session.dayRevision
        session.dayDidChange()
        #expect(session.dayRevision == before + 1)
    }

    @Test func lockedNotesShowNothing() async throws {
        let folder = try TempFolder()
        try folder.write("Open.md", "- [ ] visible @\(try day(0)) #t\n")
        try folder.write("Secret.md", "- [ ] hidden @\(try day(0)) #t\n")
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: indexFolder) }
        let session = try await makeLockSession(
            folder, services: lockServices(), indexed: true, indexFolder: indexFolder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let model = session.showTaskView(.today)
        #expect(await reload(model, until: { shown(model).count == 2 }))

        try await session.lockNote("Secret.md")
        #expect(await reload(model, until: { shown(model) == ["visible"] }))
        #expect(model.sections.flatMap(\.rows).allSatisfy { !$0.notePath.hasSuffix(".n62lock") })
        // Even a stale row of the view cannot write into it.
        #expect(throws: (any Error).self) {
            try session.editTask(
                inNote: "Secret.md.n62lock", line: .disk(DiskLine(0)), source: "- [ ] hidden",
                change: .setPriority(.high))
        }
    }

    @Test func theTabOfTheNoteLeavesTheViewWhenItIsClicked() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let tab = try #require(session.activeTabID)
        _ = session.showTaskView(.today)
        #expect(session.activeTabID != tab)
        session.activateTab(tab)
        #expect(session.taskView == nil)
        #expect(await eventually { session.openNote?.path == "A.md" })
    }

    @Test func openingANoteLeavesTheView() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        #expect(session.taskView === model)
        let row = try #require(model.sections.first?.rows.first)
        #expect(session.showTaskView(.overdue) === model, "the same model serves every view")
        model.open(row)
        #expect(session.taskView == nil)
        #expect(await eventually { session.openNote?.path == "A.md" })
    }
}

@MainActor
@Suite struct TaskViewEditTests {
    private func read(_ session: VaultSession, _ path: String) throws -> String { try session.vault.readNote(at: path) }

    // MARK: A note that is not open

    @Test func changesTheStateInAnotherNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n- [ ] two @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        model.toggle(row)
        #expect(model.failure == nil)
        let text = try read(session, "A.md")
        #expect(text.hasPrefix("- [x] one @\(try day(0)) done:\(try day(0))\n- [ ] two"))
        // The index follows the file; the done task stays in the view until it is flushed.
        #expect(await reload(model, until: { shown(model) == ["one", "two"] }))
        model.flushPendingRemovals()
        #expect(await reload(model, until: { shown(model) == ["two"] }))
        // And back: a done task is reopened and loses `done:`.
        model.select(.done)
        #expect(await reload(model, until: { shown(model) == ["one"] }))
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(try read(session, "A.md").hasPrefix("- [ ] one @\(try day(0))\n"))
    }

    @Test func setsEveryStateFromTheMenu() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        var row = try #require(model.sections.first?.rows.first)
        model.setState(.inProgress, of: row)
        #expect(try read(session, "A.md").hasPrefix("- [@] one"))
        row.task = try #require(TaskItem.parse(line: "- [@] one @\(try day(0))"))
        model.setState(.cancelled, of: row)
        #expect(try read(session, "A.md").hasPrefix("- [-] one"))
    }

    @Test func changesTheDueDateThePriorityAndTheText() async throws {
        let folder = try TempFolder()
        try folder.write("Notes/A.md", "# A\n\n- [ ] one @\(try day(0)) #t ^id1\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        var row = try #require(model.sections.first?.rows.first)
        #expect(row.line == 2 && row.notePath == "Notes/A.md" && row.noteName == "A")

        let due = TaskDue(date: try day(5), time: TaskTime(hour: 9, minute: 30))
        model.setDue(due, of: row)
        #expect(try read(session, "Notes/A.md") == "# A\n\n- [ ] one @\(due.date) 09:30 #t ^id1\n")
        row.task = try #require(TaskItem.parse(line: "- [ ] one @\(due.date) 09:30 #t ^id1"))
        model.setDue(nil, of: row)
        #expect(try read(session, "Notes/A.md") == "# A\n\n- [ ] one #t ^id1\n")
        row.task = try #require(TaskItem.parse(line: "- [ ] one #t ^id1"))
        model.setPriority(.high, of: row)
        #expect(try read(session, "Notes/A.md") == "# A\n\n- [ ] one #t !!! ^id1\n")
        row.task = try #require(TaskItem.parse(line: "- [ ] one #t !!! ^id1"))
        model.setText("one and a half", of: row)
        #expect(try read(session, "Notes/A.md") == "# A\n\n- [ ] one and a half #t !!! ^id1\n")
        #expect(model.failure == nil)
    }

    @Test func aTextThatIsNotJustTextIsRefused() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        model.setText("one @2030-01-01", of: row)
        guard case .refused? = model.failure else {
            Issue.record("expected a refusal, got \(String(describing: model.failure))")
            return
        }
        #expect(try read(session, "A.md") == "- [ ] one @\(try day(0))\n")
        model.dismissFailure()
        #expect(model.failure == nil)
    }

    @Test func aTaskThatMovedIsFoundByItsTextAndAChangedOneIsRefused() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)

        // A line was added above in the meantime: the task is found by its text.
        try folder.write("A.md", "intro\n- [ ] one @\(try day(0))\n")
        model.setPriority(.low, of: row)
        #expect(model.failure == nil)
        #expect(try read(session, "A.md") == "intro\n- [ ] one @\(try day(0)) !\n")

        // The task was edited elsewhere: nothing is written, the view is told to read again.
        try folder.write("A.md", "- [ ] something else @\(try day(0))\n")
        model.setPriority(.high, of: row)
        #expect(model.failure == .stale && model.needsReload)
        #expect(try read(session, "A.md") == "- [ ] something else @\(try day(0))\n")
    }

    @Test func aRepeatingTaskBehavesLikeCommandReturn() async throws {
        let folder = try TempFolder()
        let due = try day(0)
        try folder.write("A.md", "- [ ] water #t @\(due) every week ^w\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        model.toggle(row)
        let lines = try read(session, "A.md").split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0] == "- [ ] water #t @\(try day(7)) every week")
        #expect(lines[1] == "- [x] water #t @\(due) every week done:\(due) ^w")
        // The same text typed into the editor with ⌘Enter gives the same result.
        let typed = try #require(
            TaskItem.completeRecurring(in: "- [ ] water #t @\(due) every week ^w\n", line: 0, today: due))
        #expect(typed.text == (try read(session, "A.md")))
    }

    // MARK: The open note

    @Test func unsavedTextIsWrittenBeforeTheViewTakesTheTabAndTheChangeFollows() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n- [ ] two @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        session.select("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("unsaved line\n", in: note)
        #expect(note.isDirty)

        // The view has a tab of its own: the note of the other tab is closed and what was unsaved is written.
        let model = session.showTaskView(.today)
        #expect(session.openNote == nil)
        #expect(await reload(model, until: { shown(model).count == 2 }))
        let row = try #require(model.sections.first?.rows.first)
        model.setPriority(.medium, of: row)
        let expected = "- [ ] one @\(try day(0)) !!\n- [ ] two @\(try day(0))\nunsaved line\n"
        #expect(await eventually { (try? read(session, "A.md")) == withID(expected) })
        #expect(session.taskView === model, "editing in the view does not leave it")
    }

    @Test func aChangeInTheViewIsWrittenToTheNoteOfAnotherTab() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        session.select("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let model = session.showTaskView(.today)
        #expect(await reload(model, until: { shown(model).count == 1 }))
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(await eventually { (try? read(session, "A.md"))?.hasPrefix("- [x] one") == true })
    }

    @Test func theHeaderCountOfTodayIsTheBadge() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] due @\(try day(0))\n- [ ] late @\(try day(-3))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        #expect(await reload(model, until: { shown(model).count == 2 }))
        #expect(model.count == 2)
        #expect(model.headerCount == 1)
        #expect(model.overdueCount == 1)
    }

    @Test func aRepeatingTaskIsWrittenToItsNote() async throws {
        let folder = try TempFolder()
        let due = try day(0)
        try folder.write("A.md", "- [ ] water @\(due) every day\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        #expect(await reload(model, until: { shown(model).count == 1 }))
        model.toggle(try #require(model.sections.first?.rows.first))
        let expected = "- [ ] water @\(try day(1)) every day\n- [x] water @\(due) every day done:\(due)\n"
        #expect(await eventually { (try? read(session, "A.md")) == expected })
    }

    /// Codex finding (PR 88): a task edit written while its note is being encrypted would be deleted with the plain
    /// file without being in the encrypted copy.
    @Test func aTaskOfANoteThatIsBeingLockedIsNotChanged() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        session.pathsBeingLocked.insert("A.md")
        model.setPriority(.high, of: row)
        let expected = "- [ ] one @\(try day(0))\n"
        let onDisk = try read(session, "A.md")
        #expect(model.failure == .locking)
        #expect(onDisk == expected)
    }

    /// Codex finding (PR 88): the edit of the open note is in its editor and its write fails; the task panel says so.
    @Test func aTaskEditThatCannotBeSavedIsReported() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "- [ ] one @\(try day(0))\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        session.open("Sub/A.md")
        #expect(await eventually { session.openNote?.path == "Sub/A.md" })
        let note = try #require(session.openNote)
        note.editor.attach(FakeBuffer())
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        model.setPriority(.high, of: row)
        #expect(note.isDirty)
        #expect(model.failure == .unavailable)
    }

    /// A task edit goes through a note that was closed after a failed write too, and its failure is reported too.
    @Test func aTaskEditOfANoteKeptAfterAFailedWriteIsReported() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "- [ ] one @\(try day(0))\n")
        try folder.write("B.md", "# B\n")
        let session = try await taskSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.today)
        await model.reload()
        let row = try #require(model.sections.first?.rows.first)
        session.open("Sub/A.md")
        #expect(await eventually { session.openNote?.path == "Sub/A.md" })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type(" x", in: note)
        session.select("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(session.unsavedClosedNotes.count == 1)
        model.setPriority(.high, of: row)
        #expect(model.failure == .unavailable)
    }
}
