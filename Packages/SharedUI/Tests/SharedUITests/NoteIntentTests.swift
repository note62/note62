import Foundation
import LockKit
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

    @Test func aTaskLineTakesAPriorityAndATag() throws {
        let due = try #require(TaskDate("2026-12-24"))
        let line = try #require(
            NoteIntentPlanner.taskLine(from: "Wrap gifts", due: due, priority: .high, tag: "#family time"))
        let parsed = try #require(TaskItem.parse(line: line))
        #expect(parsed.text == "Wrap gifts" && parsed.due?.date == due && parsed.priority == .high)
        #expect(parsed.tags == ["family-time"])
        #expect(NoteIntentPlanner.taskLine(from: "a", tag: " # ") == "- [ ] a")
        // Not a tag for the app: nothing is written rather than a task without it.
        #expect(NoteIntentPlanner.taskLine(from: "a", tag: "!!") == nil)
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
        #expect(session.openNote?.editor.text == withID("- [ ] old\n- [ ] new\n"))
    }

    @Test func aTaskGoesThroughTheEditorOfAnotherWindowToo() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Tasks.md", "- [ ] old\n")
        let window = try await makeSession(folder)
        defer { window.stop() }
        window.open("Inbox/Tasks.md")
        #expect(await eventually { window.openNote?.path == "Inbox/Tasks.md" })
        window.openNote?.editor.applyTextChange(to: "- [ ] old\n- [ ] typed\n")
        let other = try await makeSession(folder)
        defer { other.stop() }
        _ = try await other.intentAddTask("new")
        #expect(window.openNote?.editor.text == withID("- [ ] old\n- [ ] typed\n- [ ] new\n"))
        #expect(window.openNote?.conflict == nil)
        #expect(try withoutNewID(window.vault.readNote(at: "Inbox/Tasks.md")) == "- [ ] old\n- [ ] typed\n- [ ] new\n")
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

    @Test func aNewNoteGoesToTheChosenFolderAndTakesATemplate() async throws {
        let folder = try TempFolder()
        try folder.write("Work/Plans/x.md", "x\n")
        try folder.write("Templates/Meeting.md", "---\nfolder: Meetings\n---\n# {{title}}\n\n## Notes\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.intentFolders().contains("Work/Plans"))
        #expect(session.intentTemplates() == ["Templates/Meeting.md"])
        #expect(try await session.intentCreateNote(title: "A", text: "b", folder: "work/plans") == "Work/Plans/A.md")
        let made = try await session.intentCreateNote(title: "Team", text: "agenda", template: "Meeting")
        #expect(made == "Meetings/Team.md")
        let text = try read(folder, made)
        #expect(text.contains("# Team\n") && text.hasSuffix("## Notes\n\nagenda\n"))
        let picked = try await session.intentCreateNote(
            title: "Team", text: "", folder: "Work", template: "Templates/Meeting.md")
        #expect(picked == "Work/Team.md")
        await #expect(throws: NoteIntentFailure.folderGone) {
            try await session.intentCreateNote(title: "A", text: "", folder: "Nowhere")
        }
        await #expect(throws: NoteIntentFailure.templateGone) {
            try await session.intentCreateNote(title: "A", text: "", template: "Nothing")
        }
        #expect(!folder.exists("Nowhere") && !folder.exists("Inbox/A.md"))
    }

    @Test func aTemplateDoesNotLeadIntoAFolderClosedToShortcuts() async throws {
        let folder = try TempFolder()
        for (name, target) in [("Out", "Away"), ("Deep", "Away/New"), ("Safe", "Private"), ("Hidden", ".hidden")] {
            try folder.write("Templates/\(name).md", "---\nfolder: \(target)\n---\n# {{title}}\n")
        }
        try folder.write("Away/c.md", "x\n")
        try folder.write("Private/b.md", "x\n")
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let excluding = SpotlightSettings(excludedFolders: ["Away"])
        for template in ["Out", "Deep", "Safe"] {
            await #expect(throws: NoteIntentFailure.folderGone) {
                try await session.intentCreateNote(title: "N", text: "", template: template, settings: excluding)
            }
        }
        #expect(!folder.exists("Away/N.md") && !folder.exists("Away/New") && !folder.exists("Private/N.md"))
        // A hidden folder is no folder for a template anyway: the note goes to the Inbox.
        let inbox = try await session.intentCreateNote(title: "N", text: "", template: "Hidden", settings: excluding)
        #expect(inbox == "Inbox/N.md" && !folder.exists(".hidden"))
        // A folder the person chose holds whatever the template says.
        try folder.write("Open/a.md", "x\n")
        #expect(await eventually { session.intentFolders().contains("Open") })
        let made = try await session.intentCreateNote(
            title: "N", text: "", folder: "Open", template: "Out", settings: excluding)
        #expect(made == "Open/N.md")
    }

    @Test func aFolderDeletedAMomentAgoIsNotMadeAgain() async throws {
        let folder = try TempFolder()
        try folder.write("Work/a.md", "x\n")
        let session = VaultSession(vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 60))
        await session.start()
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Work"))
        #expect(session.intentFolders().contains("Work"))
        await #expect(throws: NoteIntentFailure.folderGone) {
            try await session.intentCreateNote(title: "N", text: "", folder: "Work")
        }
        #expect(!folder.exists("Work"))
    }

    @Test func protectedAndExcludedFoldersAndTemplatesAreNotOffered() async throws {
        let folder = try TempFolder()
        for path in ["Open/a.md", "Private/Inside/b.md", "Away/c.md", "Templates/T.md"] {
            try folder.write(path, "x\n")
        }
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let excluding = SpotlightSettings(excludedFolders: ["Away", "Templates"])
        #expect(session.intentFolders(settings: excluding) == ["Open"])
        #expect(session.intentTemplates(settings: excluding).isEmpty)
        for closed in ["Private", "Private/Inside", "Away"] {
            await #expect(throws: NoteIntentFailure.folderGone) {
                try await session.intentCreateNote(title: "N", text: "", folder: closed, settings: excluding)
            }
        }
        await #expect(throws: NoteIntentFailure.templateGone) {
            try await session.intentCreateNote(title: "N", text: "", template: "T", settings: excluding)
        }
        // A mark that is not downloaded: some folder is protected and it is not known which.
        try folder.write(".note62/locked-folders/.0123456789abcdef0123456789abcdef.json.icloud", "x")
        #expect(session.intentFolders().isEmpty && session.intentTemplates().isEmpty)
        await #expect(throws: NoteIntentFailure.protectionUnclear) {
            try await session.intentCreateNote(title: "N", text: "", folder: "Open")
        }
    }

    @Test func aTaskGoesToTheChosenNote() async throws {
        let folder = try TempFolder()
        try folder.write("Trip.md", "# Trip\n\n- [ ] tickets\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let id = IntentNoteID.path(vault: session.vault.id, path: "Trip.md")
        #expect(try await session.intentAddTask("pack", priority: .low, tag: "travel", note: id) == "Trip.md")
        #expect(try read(folder, "Trip.md") == "# Trip\n\n- [ ] tickets\n- [ ] pack #travel !\n")
        #expect(!folder.exists("Inbox"))
    }

    @Test func theDailyNoteOfAnotherDayOpens() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let day = try #require(ISO8601DateFormatter().date(from: "2026-11-05T12:00:00Z"))
        let path = try await session.intentOpenDaily(for: day)
        #expect(path == DailyNote.path(for: day, settings: session.settings) && folder.exists(path))
        #expect(try await session.intentOpenDaily() != path)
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
