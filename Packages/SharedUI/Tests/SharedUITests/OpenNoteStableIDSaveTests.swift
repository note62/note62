import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The save and the stable ID (docs/02, "Stable note ID"): an ID the user deleted or emptied is written again, and the
/// editor shows what the disk has; an ID the user changed is saved as it is. A text that undo or redo made is saved as
/// it is, so ⌘Z of the repair stays undone and redo is not lost.
@MainActor
@Suite struct OpenNoteStableIDSaveTests {
    private func open(_ folder: TempFolder, _ path: String) throws -> (OpenNote, FakeBuffer) {
        let vault = try Vault.open(at: folder.url)
        // Long timers: the tests save with `flushNow()`.
        let note = OpenNote(
            vault: vault, path: path, text: try vault.readNote(at: path), autosaveDelay: .seconds(60),
            maxDelay: .seconds(60), assignsStableID: true)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    private func onDisk(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    /// An edit of the user that leaves the buffer with `text`; `undoing` when undo or redo made it.
    private func edit(_ text: String, in note: OpenNote, _ buffer: FakeBuffer, undoing: Bool = false) {
        buffer.text = text
        note.editor.userDidEdit(undoing: undoing)
    }

    private static let own = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

    @Test func aDeletedLineIsWrittenAgainBySave() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid: Plan 7\ntitle: A\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        edit("---\ntitle: A\n---\nBody\n", in: note, buffer)
        note.flushNow()
        // The ID is gone from the text: the save puts back the one the note had.
        let expected = "---\nid: Plan 7\ntitle: A\n---\nBody\n"
        #expect(try onDisk(folder, "A.md") == expected)
        #expect(buffer.text == expected)
        #expect(!note.isDirty)
    }

    @Test func anEmptiedValueIsFilledBySave() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid: \(Self.own)\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        edit("---\nid: \"\"\n---\nBody\n", in: note, buffer)
        note.flushNow()
        let expected = "---\nid: \(Self.own)\n---\nBody\n"
        #expect(try onDisk(folder, "A.md") == expected)
        #expect(buffer.text == expected)
    }

    @Test func anIDThatUndoBroughtBackIsTheOneASaveRestores() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid: first\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        edit("---\nid: second\n---\nBody\n", in: note, buffer)
        note.flushNow()
        // ⌘Z brings the first ID back and it is saved; deleting the line afterwards restores that one.
        edit("---\nid: first\n---\nBody\n", in: note, buffer, undoing: true)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == "---\nid: first\n---\nBody\n")
        edit("Body\n", in: note, buffer)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == "---\nid: first\n---\nBody\n")
    }

    @Test func aSaveThatANewerOneOvertookLeavesItsID() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid: first\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        // ⌘S queues a write of `second`; before its result comes back, closing writes `third` at once.
        edit("---\nid: second\n---\nBody\n", in: note, buffer)
        note.saveNow()
        edit("---\nid: third\n---\nBody\n", in: note, buffer)
        note.flushNow()
        // The result of the older write arrives on the main thread now.
        try await Task.sleep(for: .milliseconds(200))
        edit("Body\n", in: note, buffer)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == "---\nid: third\n---\nBody\n")
    }

    @Test func anIDTheUserChangedIsKept() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid: \(Self.own)\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        for value in ["not an id", "[a, b]", UUID().uuidString] {
            let text = "---\nid: \(value)\n---\nBody\n"
            edit(text, in: note, buffer)
            note.flushNow()
            #expect(try onDisk(folder, "A.md") == text)
            #expect(buffer.text == text)
        }
    }

    @Test func undoOfTheRepairStaysAndRedoIsKept() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try open(folder, "A.md")
        let id = try #require(note.stableID?.id)
        let repaired = "---\nid: \(id)\n---\n# A\n!\n"
        // A real edit deletes the frontmatter the editor showed and types: the save puts the ID back.
        edit("# A\n!\n", in: note, buffer)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == repaired)
        #expect(buffer.text == repaired)

        // ⌘Z of the repair: the line is gone, and the save that follows does not put it back.
        edit("# A\n!\n", in: note, buffer, undoing: true)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == "# A\n!\n")
        #expect(buffer.text == "# A\n!\n")
        // While the editor shows no ID, its lines are those of the file.
        #expect(note.editor.editorLine(DiskLine(1)) == 1)

        // ⌘⇧Z: the line is back and saved as it is.
        edit(repaired, in: note, buffer, undoing: true)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == repaired)
        #expect(buffer.text == repaired)

        // ⌘Z again, then a real edit: the save repairs again.
        edit("# A\n!\n", in: note, buffer, undoing: true)
        note.flushNow()
        edit("# A\n!?\n", in: note, buffer)
        note.flushNow()
        let again = "---\nid: \(id)\n---\n# A\n!?\n"
        #expect(try onDisk(folder, "A.md") == again)
        #expect(buffer.text == again)
    }
}
