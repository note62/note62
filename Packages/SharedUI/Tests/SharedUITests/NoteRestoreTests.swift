import EditorKit
import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// "Restore This Version" (#1189): the whole text of a note is replaced with an earlier version, the present text is
/// kept in the history first, and the `id` of the note stays.
@MainActor
@Suite struct NoteRestoreTests {
    private static let old = "---\nid: note-1\ntitle: Old\n---\nfirst\n"
    private static let new = "---\nid: note-1\ntitle: New\n---\nsecond\n"

    private func session(_ folder: TempFolder, _ directory: URL) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .none,
            versionHistoryDirectory: directory, dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    private func versions(of path: String, in directory: URL) async throws -> [String] {
        let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
        var result: [String] = []
        for version in try await history.versions(of: path) {
            result.append(String(bytes: try await history.data(for: version), encoding: .utf8) ?? "")
        }
        return result
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        String(bytes: try Data(contentsOf: folder.url.appendingPathComponent(path)), encoding: .utf8) ?? ""
    }

    private func open(_ path: String, in session: VaultSession) async throws -> (OpenNote, ReportingBuffer) {
        session.select(path)
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = ReportingBuffer(note.editor)
        note.editor.attach(buffer)
        return (note, buffer)
    }

    @Test func aClosedNoteIsReplacedKeepingItsFormAndTakenBack() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let present = "\u{FEFF}" + Self.new.replacingOccurrences(of: "\n", with: "\r\n")
        try folder.write("A.md", present)
        let session = try await session(folder, support.url)
        defer { session.stop() }

        try await session.restoreNote(at: "A.md", to: Self.old)
        let restored = "\u{FEFF}" + Self.old.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(try Data(contentsOf: folder.url.appendingPathComponent("A.md")) == Data(restored.utf8))
        let kept = try await versions(of: "A.md", in: support.url)
        #expect(kept.count == 1)
        #expect(kept.first.map { NoteText.withLineFeeds($0) } == Self.new)

        try await session.restoreNote(at: "A.md", to: try #require(kept.first))
        #expect(try Data(contentsOf: folder.url.appendingPathComponent("A.md")) == Data(present.utf8))
    }

    @Test func anOpenNoteWithUnsavedTextChangesInItsEditorAndKeepsThatText() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }
        let (note, buffer) = try await open("A.md", in: session)
        buffer.type("unsaved")
        let present = note.editor.text

        try await session.restoreNote(at: "A.md", to: Self.old)
        #expect(note.editor.text == Self.old)
        #expect(try text(folder, "A.md") == Self.old)
        #expect(try await versions(of: "A.md", in: support.url).contains(present))
    }

    @Test func theIDOfTheNoteStays() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }

        try await session.restoreNote(at: "A.md", to: "from before the link\n")
        #expect(try text(folder, "A.md") == "---\nid: note-1\n---\nfrom before the link\n")
        try await session.restoreNote(at: "A.md", to: "---\nid: other\n---\nbody\n")
        #expect(try text(folder, "A.md") == "---\nid: note-1\n---\nbody\n")
        // A version that cannot take the ID is not restored.
        await #expect(throws: NoteRestoreFailure.noteID) {
            try await session.restoreNote(at: "A.md", to: "---\nid: [a, b]\n---\n")
        }
        #expect(try text(folder, "A.md") == "---\nid: note-1\n---\nbody\n")
    }

    @Test func aChangeMeanwhileReplacesNothing() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }

        await #expect(throws: NoteRestoreFailure.changed) {
            try await session.restoreNote(at: "A.md", to: Self.old) {
                try? folder.write("A.md", "written by somebody else\n")
            }
        }
        #expect(try text(folder, "A.md") == "written by somebody else\n")
    }

    @Test func nothingIsReplacedWhenThePresentTextCannotBeKept() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        try support.write("blocked", "a file where the history folder should be")
        let session = try await session(folder, support.url.appendingPathComponent("blocked"))
        defer { session.stop() }

        await #expect(throws: NoteRestoreFailure.historyNotStored) {
            try await session.restoreNote(at: "A.md", to: Self.old)
        }
        #expect(try text(folder, "A.md") == Self.new)

        let (note, _) = try await open("A.md", in: session)
        await #expect(throws: NoteRestoreFailure.historyNotStored) {
            try await session.restoreNote(at: "A.md", to: Self.old)
        }
        #expect(note.editor.text == Self.new)
    }

    @Test func aNoteLockedWhileTheQuestionWasShownIsNotWritten() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }

        session.pathsBeingLocked = ["A.md"]
        await #expect(throws: NoteRestoreFailure.unavailable) {
            try await session.restoreNote(at: "A.md", to: Self.old)
        }
        session.pathsBeingLocked = []
        await #expect(throws: NoteRestoreFailure.unavailable) {
            try await session.restoreNote(at: "A.md", to: Self.old) { session.pathsBeingLocked = ["A.md"] }
        }
        session.pathsBeingLocked = []
        #expect(try text(folder, "A.md") == Self.new)
        try folder.write("A.md.n62lock", "sealed")
        await #expect(throws: NoteRestoreFailure.unavailable) {
            try await session.restoreNote(at: "A.md", to: Self.old)
        }
        #expect(try text(folder, "A.md") == Self.new)
    }

    @Test func aNoteThatCannotBeWrittenIsNotOffered() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }
        #expect(session.canRestoreNote(at: "A.md"))

        let file = folder.url.appendingPathComponent("A.md").path
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file)
        #expect(!session.canRestoreNote(at: "A.md"))
        await #expect(throws: NoteRestoreFailure.readOnly) {
            try await session.restoreNote(at: "A.md", to: Self.old)
        }
    }

    @Test func aVersionThatDiffersOnlyInTheCompositionOfLettersIsRestored() async throws {
        let (composed, decomposed) = ("caf\u{E9}\n", "cafe\u{301}\n")
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", composed)
        try folder.write("B.md", composed)
        let session = try await session(folder, support.url)
        defer { session.stop() }

        try await session.restoreNote(at: "A.md", to: decomposed)
        #expect(Array(try text(folder, "A.md").utf8) == Array(decomposed.utf8))
        let (note, _) = try await open("B.md", in: session)
        try await session.restoreNote(at: "B.md", to: decomposed)
        // The editor shows the note with an ID, which a version without one does not take away.
        #expect(Array(try text(folder, "B.md").utf8).suffix(decomposed.utf8.count) == Array(decomposed.utf8)[...])
        #expect(note.editor.text.utf8.suffix(decomposed.utf8.count).elementsEqual(decomposed.utf8))

        let model = NoteHistoryModel(path: "A.md", currentText: composed, historyDirectory: support.url)
        let history = SharedVersionHistories.history(directory: support.url, deviceName: "Phone")
        try await history.preserve(path: "A.md", data: Data(decomposed.utf8), reason: .saved)
        await model.load()
        model.selection = model.shownEntries.first?.id
        #expect(await eventually { model.versionText != nil })
        #expect(model.changesNote)
    }

    @Test func aRestoredTextThatCannotBeSavedIsNotReportedAsRestored() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }
        let (note, _) = try await open("A.md", in: session)
        let root = folder.url.path
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }

        await #expect(throws: NoteRestoreFailure.notStored) {
            try await session.restoreNote(at: "A.md", to: Self.old) {
                try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root)
            }
        }
        #expect(note.editor.text == Self.old)
        #expect(try text(folder, "A.md") == Self.new)
    }

    @Test func aChangeOfTheFileOfAnOpenNoteMeanwhileReplacesNothing() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }
        _ = try await open("A.md", in: session)

        await #expect(throws: NoteRestoreFailure.changed) {
            try await session.restoreNote(at: "A.md", to: Self.old) {
                try? folder.write("A.md", "written by somebody else\n")
            }
        }
        #expect(try text(folder, "A.md") == "written by somebody else\n")
    }

    @Test func aLockingThatEndsDuringTheReadGetsNoPlainTextIntoTheHistory() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", Self.new)
        let session = try await session(folder, support.url)
        defer { session.stop() }

        let restore = Task { try await session.restoreNote(at: "A.md", to: Self.old) }
        await Task.yield()  // the restore now reads the note off the main thread
        try folder.write("A.md.n62lock", "sealed")
        await #expect(throws: NoteRestoreFailure.unavailable) { try await restore.value }
        #expect(try await versions(of: "A.md", in: support.url).isEmpty)
    }

    @Test func restoringAnOpenNoteWithAPreparedIDIsOneEdit() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", "now\n")
        let session = try await session(folder, support.url)
        defer { session.stop() }
        let (note, buffer) = try await open("A.md", in: session)
        // The editor shows an ID that the file does not have yet.
        let prepared = note.editor.text
        #expect(prepared != "now\n")

        try await session.restoreNote(at: "A.md", to: "before\n")
        #expect(buffer.edits == 1)
        #expect(note.editor.text == prepared.replacingOccurrences(of: "now\n", with: "before\n"))
        #expect(try text(folder, "A.md") == note.editor.text)
    }

    @Test func theModelSaysWhetherAVersionWouldChangeTheNote() async throws {
        let support = try TempFolder()
        let history = SharedVersionHistories.history(directory: support.url, deviceName: "Phone")
        try await history.preserve(path: "A.md", data: Data("body\n".utf8), reason: .saved)
        // The version differs only by the ID, which a restore would keep: nothing would change.
        let same = NoteHistoryModel(path: "A.md", currentText: "---\nid: n\n---\nbody\n", historyDirectory: support.url)
        let other = NoteHistoryModel(path: "A.md", currentText: "else\n", historyDirectory: support.url)
        for (model, changes) in [(same, false), (other, true)] {
            await model.load()
            model.selection = model.shownEntries.first?.id
            #expect(await eventually { model.versionText != nil })
            #expect(model.changesNote == changes)
        }
    }
}

/// A buffer that reports every change to the session, as the text view of the platform does.
@MainActor
private final class ReportingBuffer: EditorBuffer {
    var text = ""
    private(set) var edits = 0
    private weak var session: EditorSession?

    init(_ session: EditorSession) { self.session = session }

    func replace(_ range: NSRange, with replacement: String) {
        edits += 1
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
        session?.userDidEdit()
    }

    func load(_ text: String) { self.text = text }

    func type(_ added: String) {
        text += added
        session?.userDidEdit()
    }
}
