import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

@Suite struct NoteIntentPlanTests {
    @Test func theTitleIsTheFirstLineWithoutMarkdownMarks() {
        #expect(NoteIntentPlanner.title(from: "## Buy milk\nand eggs", fallback: "x") == "Buy milk")
        #expect(NoteIntentPlanner.title(from: "- [ ] Call Eva", fallback: "x") == "Call Eva")
        #expect(NoteIntentPlanner.title(from: " \n\n", fallback: "Inbox") == "Inbox")
        #expect(NoteIntentPlanner.title(from: String(repeating: "a", count: 100), fallback: "x").count == 60)
        #expect(NoteIntentPlanner.title(from: "a/b: c", fallback: "x") == "ab c")
    }

    @Test func aTaskLineIsOneOpenTaskWithTheDueDate() throws {
        #expect(NoteIntentPlanner.taskLine(from: "  Call Eva\nabout the trip ") == "- [ ] Call Eva about the trip")
        let due = try #require(TaskDate("2026-12-24"))
        let line = try #require(NoteIntentPlanner.taskLine(from: "Wrap gifts", due: due))
        #expect(line.hasPrefix("- [ ] Wrap gifts"))
        let parsed = try #require(TaskItem.parse(line: line))
        #expect(parsed.due?.date == due && parsed.state == .open)
        #expect(NoteIntentPlanner.taskLine(from: "  \n ") == nil)
    }

    @Test func aLineIsAppendedAsTheLastLine() {
        #expect(NoteIntentPlanner.appending("- [ ] a", to: "") == "- [ ] a\n")
        #expect(NoteIntentPlanner.appending("- [ ] b", to: "- [ ] a") == "- [ ] a\n- [ ] b\n")
        #expect(NoteIntentPlanner.appending("- [ ] b", to: "- [ ] a\n") == "- [ ] a\n- [ ] b\n")
    }

    @Test func theTextOfANewNoteGetsAHeadingUnlessItHasOne() {
        #expect(NoteIntentPlanner.noteText(title: "T", text: "") == "# T\n")
        #expect(NoteIntentPlanner.noteText(title: "T", text: "body") == "# T\n\nbody\n")
        #expect(NoteIntentPlanner.noteText(title: "T", text: "# Own\nbody") == "# Own\nbody\n")
    }

    private let notes = [
        QuickOpenCandidate(path: "Garden/Plants.md", title: "Plants"),
        QuickOpenCandidate(path: "Garden/Plant care.md", title: "Plant care", aliases: ["Watering"]),
        QuickOpenCandidate(path: "Café.md", title: "Café"),
        QuickOpenCandidate(path: "Work/Plants.md", title: "Plants"),
    ]

    @Test func aNameFindsTheNoteByTitleFileNameOrAliasIgnoringCaseAndAccents() {
        #expect(NoteIntentPlanner.resolve("watering", in: notes) == .found("Garden/Plant care.md"))
        #expect(NoteIntentPlanner.resolve("CAFE", in: notes) == .found("Café.md"))
        #expect(NoteIntentPlanner.resolve("care", in: notes) == .found("Garden/Plant care.md"))
    }

    @Test func aNameThatFitsSeveralNotesOrNoneSaysSo() {
        #expect(NoteIntentPlanner.resolve("plants", in: notes) == .ambiguous(titles: ["Plants", "Plants"]))
        #expect(NoteIntentPlanner.resolve("plan", in: notes) == .ambiguous(titles: ["Plant care", "Plants", "Plants"]))
        #expect(NoteIntentPlanner.resolve("zzz", in: notes) == .none)
        #expect(NoteIntentPlanner.resolve("  ", in: notes) == .none)
    }
}

@MainActor
@Suite struct NoteIntentSessionTests {
    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func addToInboxWritesANewNoteThereWithoutOpeningIt() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let path = try await session.intentAddToInbox("Idea for the garden\nmore")
        #expect(path == "Inbox/Idea for the garden.md")
        #expect(try withoutNewID(read(folder, path)) == "Idea for the garden\nmore\n")
        #expect(session.openNote == nil)
        let second = try await session.intentAddToInbox("Idea for the garden")
        #expect(second == "Inbox/Idea for the garden 2.md")
    }

    @Test func theInboxIsTheFolderWithTheRoleInbox() async throws {
        let folder = try TempFolder()
        try folder.write("Capture/seed.md", "x\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.inbox, to: "Capture")
        #expect(try await session.intentAddToInbox("hello") == "Capture/hello.md")
    }

    @Test func emptyTextWritesNothing() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        await #expect(throws: NoteIntentFailure.empty) { try await session.intentAddToInbox(" \n ") }
        await #expect(throws: NoteIntentFailure.empty) { try await session.intentAddTask("") }
        #expect(!folder.exists("Inbox"))
    }

    @Test func tasksAreAppendedToTheTasksNoteOfTheInbox() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let due = try #require(TaskDate("2026-12-24"))
        #expect(try await session.intentAddTask("Wrap gifts", due: due) == "Inbox/Tasks.md")
        _ = try await session.intentAddTask("Call Eva")
        // The note the first task creates gets its stable ID (docs/02, "New notes").
        let text = try withoutNewID(read(folder, "Inbox/Tasks.md"))
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("- [ ] Wrap gifts") && lines[0].contains("2026-12-24"))
        #expect(lines[1] == "- [ ] Call Eva")
    }

    @Test func aTaskGoesThroughTheEditorOfTheOpenNote() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Tasks.md", "- [ ] old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.open("Inbox/Tasks.md")
        #expect(await eventually { session.openNote?.path == "Inbox/Tasks.md" })
        _ = try await session.intentAddTask("new")
        #expect(session.openNote?.editor.text == withID("- [ ] old\n- [ ] new\n", path: "Inbox/Tasks.md"))
    }

    @Test func newNoteIsMadeAndOpened() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let path = try await session.intentCreateNote(title: "Trip", text: "pack the bag")
        #expect(path == "Inbox/Trip.md")
        #expect(try withoutNewID(read(folder, path)) == "# Trip\n\npack the bag\n")
        #expect(await eventually { session.openNote?.path == path })
        await #expect(throws: NoteIntentFailure.empty) { try await session.intentCreateNote(title: " ", text: "") }
    }

    @Test func openNoteByNameAndTheFailuresOfIt() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Plant care.md", "# Plant care\n")
        try folder.write("Plants.md", "# Plants\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(try await session.intentOpenNote(named: "garden") == "Garden.md")
        #expect(await eventually { session.openNote?.path == "Garden.md" })
        await #expect(throws: NoteIntentFailure.notFound("nothing")) {
            try await session.intentOpenNote(named: "nothing")
        }
        do {
            _ = try await session.intentOpenNote(named: "plan")
            Issue.record("expected an ambiguous name")
        } catch let failure as NoteIntentFailure {
            #expect(failure == .ambiguous("plan", titles: ["Plant care", "Plants"]))
        }
    }

    @Test func theDailyNoteOpensAndSwitchedOffDailyNotesSayThatInstead() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let path = try await session.intentOpenDaily()
        #expect(path.hasSuffix(".md") && folder.exists(path))
        try session.vault.setFolderRole(.journal, unused: true)
        await #expect(throws: NoteIntentFailure.dailyNotesOff) { try await session.intentOpenDaily() }
    }
}
