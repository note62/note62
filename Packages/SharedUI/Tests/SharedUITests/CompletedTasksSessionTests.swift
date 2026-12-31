import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// "Delete Completed and Cancelled Tasks…" of a note (#1097): a closed note is written keeping its form, with its
/// earlier text in the version history; an open one changes in its editor as one edit.
@MainActor
@Suite struct CompletedTasksSessionTests {
    private static let note = "# Plan\r\n- [ ] Buy milk\r\n- [x] Call Anna\r\n  - [x] Find number\r\n- [-] Old idea\r\n"
    private static let cleaned = "# Plan\r\n- [ ] Buy milk\r\n"

    private func session(_ folder: TempFolder, _ support: TempFolder) async throws -> (VaultSession, URL) {
        let vault = try Vault.open(at: folder.url)
        let directory = VaultSupportFolders.history(applicationSupport: support.url, vaultID: vault.id)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .none,
            versionHistoryDirectory: directory, dayNotifications: NotificationCenter())
        await session.start()
        return (session, directory)
    }

    private func bytes(_ folder: TempFolder, _ path: String) throws -> Data {
        try Data(contentsOf: folder.url.appendingPathComponent(path))
    }

    @Test func aClosedNoteIsWrittenKeepingItsLineEndingsAndItsEarlierTextIsKept() async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", Self.note)
        let support = try TempFolder()
        let (session, directory) = try await session(folder, support)
        defer { session.stop() }
        #expect(session.completedTaskCount(inNote: "Plan.md") == 3)
        #expect(try await session.deleteCompletedTasks(inNote: "Plan.md") == 3)
        #expect(try bytes(folder, "Plan.md") == Data(Self.cleaned.utf8))
        let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
        var kept: [Data] = []
        for version in try await history.versions(of: "Plan.md") { kept.append(try await history.data(for: version)) }
        #expect(kept.contains { String(bytes: $0, encoding: .utf8)?.contains("- [x] Call Anna") == true })
        #expect(session.completedTaskCount(inNote: "Plan.md") == 0)
    }

    @Test func theTextBeforeTheCleanupIsKeptEvenRightAfterASavedVersion() async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", "# Plan\n")
        let support = try TempFolder()
        let (session, directory) = try await session(folder, support)
        defer { session.stop() }
        let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
        // A save a moment ago: the editor records the next one only after ten minutes.
        #expect(try await history.recordSave(path: "Plan.md", data: Data("# Plan\n".utf8)) != nil)
        try folder.write("Plan.md", "# Plan\n- [x] Added since\n- [ ] Keep\n")
        #expect(try await session.deleteCompletedTasks(inNote: "Plan.md") == 1)
        var kept: [String] = []
        for version in try await history.versions(of: "Plan.md") {
            kept.append(String(bytes: try await history.data(for: version), encoding: .utf8) ?? "")
        }
        #expect(kept.contains("# Plan\n- [x] Added since\n- [ ] Keep\n"))
        #expect(kept.contains("# Plan\n- [ ] Keep\n"))
    }

    @Test func aNoteWithoutCompletedTasksIsNotWritten() async throws {
        let folder = try TempFolder()
        try folder.write("Open.md", "- [ ] a\n  - [x] b\n")
        try folder.write("Kept.md", "- [x] A\n  - [x] B\n  - [ ] C\n")
        let support = try TempFolder()
        let (session, _) = try await session(folder, support)
        defer { session.stop() }
        #expect(session.completedTaskCount(inNote: "Kept.md") == 0)
        #expect(try await session.deleteCompletedTasks(inNote: "Kept.md") == 0)
        #expect(try bytes(folder, "Kept.md") == Data("- [x] A\n  - [x] B\n  - [ ] C\n".utf8))
        #expect(session.completedTaskCount(inNote: "Open.md") == 1)
    }

    @Test func itIsNotOfferedForWhatIsNoMarkdownNoteOrIsLocked() async throws {
        let folder = try TempFolder()
        try folder.write("flow.puml", "- [x] a\n")
        try folder.write("Secret.n62lock", "sealed")
        let support = try TempFolder()
        let (session, _) = try await session(folder, support)
        defer { session.stop() }
        #expect(session.completedTaskCount(inNote: "flow.puml") == nil)
        #expect(session.completedTaskCount(inNote: "Secret.n62lock") == nil)
        #expect(session.completedTaskCount(inNote: "Missing.md") == nil)
        #expect(try await session.deleteCompletedTasks(inNote: "Secret.n62lock") == 0)
    }

    @Test(arguments: [false, true])
    func aLockingThatStartsDuringTheReadGetsNoPlainTextIntoTheHistory(isDone: Bool) async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", Self.note)
        let support = try TempFolder()
        let (session, directory) = try await session(folder, support)
        defer { session.stop() }
        defer { session.pathsBeingLocked = [] }
        let deleted = try await session.deleteCompletedTasks(inNote: "Plan.md") {
            // The note was read and nothing is written yet: the locking begins now, or it is over already.
            if isDone { try? folder.write("Plan.md.n62lock", "sealed") } else { session.pathsBeingLocked = ["Plan.md"] }
        }
        #expect(deleted == 0)
        let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
        #expect(try await history.versions(of: "Plan.md").isEmpty)
        #expect(try bytes(folder, "Plan.md") == Data(Self.note.utf8))
    }

    @Test func aLockingThatStartsDuringTheCleanupWaitsForItsHistoryWrites() async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", Self.note)
        let support = try TempFolder()
        let (session, directory) = try await session(folder, support)
        defer { session.stop() }
        let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
        let cleanup = Task { try await session.deleteCompletedTasks(inNote: "Plan.md") }
        // As soon as the cleanup has handed its writes over, the locking forgets the saved versions.
        var polls = 0
        while try await history.versions(of: "Plan.md").isEmpty, polls < 2_000 { polls += 1 }
        let recorder = SaveVersionRecorder(history: history)
        try await recorder.forgetVersions(of: ["Plan.md"])
        _ = try await cleanup.value
        #expect(try await history.versions(of: "Plan.md").isEmpty)
    }

    @Test func anOpenNoteChangesInItsEditorAsOneEdit() async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", "# Plan\n- [ ] Buy milk\n- [x] Call Anna\n")
        let support = try TempFolder()
        let (session, _) = try await session(folder, support)
        defer { session.stop() }
        session.select("Plan.md")
        #expect(await eventually { session.openNote != nil })
        let editor = try #require(session.openNote?.editor)
        let buffer = EditCountingBuffer()
        editor.attach(buffer)
        defer { editor.detach(buffer) }
        let before = buffer.text
        #expect(session.completedTaskCount(inNote: "Plan.md") == 1)
        #expect(try await session.deleteCompletedTasks(inNote: "Plan.md") == 1)
        #expect(buffer.edits == 1)
        #expect(buffer.text == before.replacingOccurrences(of: "- [x] Call Anna\n", with: ""))
        #expect(editor.text == buffer.text)
    }
}

/// A buffer that counts the edits the app makes (each one is one step of Undo in the text view).
@MainActor
private final class EditCountingBuffer: EditorBuffer {
    var text = ""
    var edits = 0

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyAppEdit(_ edit: TextEdit) {
        edits += 1
        replace(edit.range, with: edit.replacement)
    }
}
