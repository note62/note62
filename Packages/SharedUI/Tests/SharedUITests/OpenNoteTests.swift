import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A text view stand-in: the text of the editor.
@MainActor
final class FakeBuffer: EditorBuffer {
    var text = ""

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    /// What the user types: the buffer changes and the session is told.
    func type(_ added: String, in note: OpenNote) {
        text += added
        note.editor.userDidEdit()
    }
}

@MainActor
private func openNote(
    _ folder: TempFolder, _ path: String, delay: Duration = .milliseconds(40)
) throws -> (OpenNote, FakeBuffer) {
    let vault = try Vault.open(at: folder.url)
    let note = OpenNote(vault: vault, path: path, text: try vault.readNote(at: path), autosaveDelay: delay)
    let buffer = FakeBuffer()
    note.editor.attach(buffer)
    return (note, buffer)
}

private func onDisk(_ folder: TempFolder, _ path: String) throws -> String {
    try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
}

@MainActor
@Suite struct OpenNoteTests {
    @Test func typingIsSavedToDiskAfterTheDelay() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try openNote(folder, "A.md")
        buffer.type("more", in: note)
        #expect(note.status == .unsaved)
        #expect(note.text == "# A\nmore")
        #expect(await eventually { note.status == .saved })
        #expect(try onDisk(folder, "A.md") == "# A\nmore\n")
    }

    @Test func closingWritesUnsavedChangesAtOnce() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("!", in: note)
        note.close()
        #expect(try onDisk(folder, "A.md") == "# A\n!\n")
    }

    @Test func aFlushLeavesNoAutosaveThatCouldWriteOverTheFileAgain() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .milliseconds(40))
        buffer.type("!", in: note)
        note.flushNow()
        #expect(!note.isDirty)
        // Somebody else (a rename that rewrites links) changes the file; the editor must not write over it later.
        try folder.write("A.md", "# A\nrewritten\n")
        try await Task.sleep(for: .milliseconds(200))
        #expect(try onDisk(folder, "A.md") == "# A\nrewritten\n")
    }

    @Test func closingAnUnchangedNoteLeavesTheFileAlone() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "no newline")
        let (note, _) = try openNote(folder, "A.md")
        note.close()
        #expect(try onDisk(folder, "A.md") == "no newline")
    }

    @Test func theEchoOfOwnWriteIsNoConflict() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\r\n")
        let (note, buffer) = try openNote(folder, "A.md")
        buffer.type("x", in: note)
        #expect(await eventually { note.status == .saved })
        // The file has LF endings and a final newline now; the editor still holds what the user typed.
        buffer.type("y", in: note)
        note.diskDidChange(try onDisk(folder, "A.md"))
        #expect(note.conflict == nil)
        #expect(buffer.text == "# A\r\nxy")
    }

    @Test func aSaveThatIsStillWaitingNeverLandsAfterTheClosingWrite() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("a", in: note)
        note.saveNow()
        buffer.type("b", in: note)
        note.close()
        // The write of the older text has to be in the queue before the closing write, so it cannot come after it.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try onDisk(folder, "A.md") == "# A\nab\n")
    }

    @Test func anOlderVersionRestoredOnDiskIsNotTakenForTheEchoOfAWrite() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md")
        buffer.type("A", in: note)
        #expect(await eventually { note.status == .saved })
        let versionA = try onDisk(folder, "A.md")
        note.diskDidChange(versionA)  // the watcher reports the write
        buffer.type("B", in: note)
        #expect(await eventually { note.status == .saved && (try? onDisk(folder, "A.md")) != versionA })
        note.diskDidChange(try onDisk(folder, "A.md"))
        // Another app restores the first version: that is a change, not an echo.
        note.diskDidChange(versionA)
        #expect(buffer.text == versionA)
        #expect(note.text == versionA)
    }

    @Test func aChangeOnDiskIsMergedWhenNothingIsUnsaved() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md")
        note.diskDidChange("one\ntwo\n")
        #expect(buffer.text == "one\ntwo\n")
        #expect(note.text == "one\ntwo\n")
        #expect(note.conflict == nil)
        #expect(note.status == .saved)
    }

    @Test func aChangeOnDiskWithUnsavedChangesIsAConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("mine", in: note)
        note.diskDidChange("one\ntheirs\n")
        let conflict = try #require(note.conflict)
        #expect(conflict.local == "one\nmine")
        #expect(conflict.disk == "one\ntheirs\n")
        // Nothing is written while the conflict is open.
        #expect(note.close())
        #expect(try onDisk(folder, "A.md") == "one\n")
        // What was typed is not lost: it is beside the file.
        #expect(try onDisk(folder, "A (local copy).md") == "one\nmine\n")
    }

    @Test func keepingMineSavesTheEditorText() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md")
        buffer.type("mine", in: note)
        note.diskDidChange("theirs\n")
        note.resolveConflict(.keepLocal)
        #expect(note.conflict == nil)
        #expect(await eventually { note.status == .saved })
        #expect(try onDisk(folder, "A.md") == "one\nmine\n")
    }

    @Test func loadingFromDiskDropsTheEditorText() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("mine", in: note)
        note.diskDidChange("theirs\n")
        note.resolveConflict(.useDisk)
        #expect(buffer.text == "theirs\n")
        #expect(note.text == "theirs\n")
        #expect(!note.isDirty)
        note.close()
        #expect(try onDisk(folder, "A.md") == "one\n")
    }

    @Test func aNoteWhoseLastWriteFailedStaysOpenWhenItIsClosed() throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "one\n")
        let (note, buffer) = try openNote(folder, "Sub/A.md", delay: .seconds(60))
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type("x", in: note)
        #expect(!note.close())
        #expect(note.isDirty)
        if case .failed = note.status {} else { Issue.record("not failed") }
        try folder.remove("Sub")
        try folder.write("Sub/A.md", "one\n")
        #expect(note.close())
        #expect(try onDisk(folder, "Sub/A.md") == "one\nx\n")
    }

    @Test func aFailedWriteIsReportedAndRetried() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "one\n")
        let (note, buffer) = try openNote(folder, "Sub/A.md")
        // A file where the folder was makes the write fail.
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type("x", in: note)
        #expect(await eventually { if case .failed = note.status { true } else { false } })
        try folder.remove("Sub")
        try folder.write("Sub/A.md", "one\n")
        #expect(await eventually(timeout: 10) { note.status == .saved })
        #expect(try onDisk(folder, "Sub/A.md") == "one\nx\n")
    }
}
