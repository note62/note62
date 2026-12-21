import EditorKit
import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

/// The save repairs the stable ID (docs/02, "Stable note ID"): an ID the user deleted, made invalid or pasted from
/// another note is written valid, and the editor shows what the disk has. A text that undo or redo made is saved as it
/// is, so ⌘Z of the repair stays undone and redo is not lost.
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

    private func derived(_ path: String) -> String { StableNoteID.derived(path: path).uuidString.lowercased() }

    private static let own = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

    @Test func aDeletedLineIsWrittenAgainBySave() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nnote62-id: \(Self.own)\ntitle: A\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        edit("---\ntitle: A\n---\nBody\n", in: note, buffer)
        note.flushNow()
        // The ID is gone from the text: the save takes the one derived from the path.
        let expected = "---\nnote62-id: \(derived("A.md"))\ntitle: A\n---\nBody\n"
        #expect(try onDisk(folder, "A.md") == expected)
        #expect(buffer.text == expected)
        #expect(!note.isDirty)
    }

    @Test func anInvalidValueIsRepairedBySave() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nnote62-id: \(Self.own)\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        edit("---\nnote62-id: not an id\n---\nBody\n", in: note, buffer)
        note.flushNow()
        let expected = "---\nnote62-id: \(derived("A.md"))\n---\nBody\n"
        #expect(try onDisk(folder, "A.md") == expected)
        #expect(buffer.text == expected)
    }

    @Test func aPastedDuplicateIsReplacedAfterTheSave() async throws {
        let folder = try TempFolder()
        let other = UUID()
        try folder.write("b.md", "---\nnote62-id: \(Self.own)\n---\nBody\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "b.md", text: try vault.readNote(at: "b.md"), autosaveDelay: .seconds(60),
            maxDelay: .seconds(60), assignsStableID: true)
        let buffer = AppEditBuffer()
        buffer.session = note.editor
        note.editor.attach(buffer)
        let pasted = other.uuidString.lowercased()
        note.resolveStableID { id in id == other ? ["a.md", "b.md"] : ["b.md"] }
        buffer.text = "---\nnote62-id: \(pasted)\n---\nBody\n"
        note.editor.userDidEdit()
        // The save writes what the user pasted (a valid ID); then the index is asked about it.
        note.flushNow()
        #expect(try onDisk(folder, "b.md") == "---\nnote62-id: \(pasted)\n---\nBody\n")
        try await waitForCheck(of: other, in: note)
        // a.md sorts first and keeps the ID: the editor takes the one derived for a copy as an edit of the app (a
        // step of undo; replacing the text as from disk would drop the undo history), and the save writes it.
        let copy = StableNoteID.derived(replacing: other, path: "b.md").uuidString.lowercased()
        #expect(buffer.text == "---\nnote62-id: \(copy)\n---\nBody\n")
        #expect(buffer.appEdits == 1)
        #expect(buffer.replacedFromDisk == 0)
        #expect(note.isDirty)
        note.flushNow()
        #expect(try onDisk(folder, "b.md") == "---\nnote62-id: \(copy)\n---\nBody\n")
    }

    /// The answer of the index comes while a save is being written: it is kept and shown after that save, so the note
    /// does not stay clean with the duplicate.
    @Test func aDuplicateAnsweredWhileASaveIsWrittenIsShownAfterIt() async throws {
        let folder = try TempFolder()
        try folder.write("b.md", "---\nnote62-id: \(Self.own)\n---\nBody\n")
        let vault = try Vault.open(at: folder.url)
        let url = folder.url.appendingPathComponent("b.md")
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let note = OpenNote(
            vault: vault, path: "b.md", text: try vault.readNote(at: "b.md"), autosaveDelay: .seconds(60),
            maxDelay: .seconds(60),
            writer: { text in
                started.signal()
                release.wait()
                try Data(text.utf8).write(to: url)
                return text
            }, assignsStableID: true)
        let buffer = AppEditBuffer()
        buffer.session = note.editor
        note.editor.attach(buffer)
        buffer.text += "!"
        note.editor.userDidEdit()
        note.editor.flush()
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                started.wait()
                done.resume()
            }
        }
        note.resolveStableID { _ in ["a.md", "b.md"] }
        await note.stableID?.pendingCheck?.value
        #expect(note.stableID?.deferred == true)
        // One permit for the save under way, one for the save of the new ID.
        release.signal()
        release.signal()
        let own = try #require(UUID(uuidString: Self.own))
        let copy = StableNoteID.derived(replacing: own, path: "b.md").uuidString.lowercased()
        #expect(await eventually { buffer.text == "---\nnote62-id: \(copy)\n---\nBody\n!" })
        #expect(buffer.appEdits == 1)
        #expect(note.stableID?.deferred == false)
        note.flushNow()
        // The writer of the test stores the text as it gets it.
        #expect(try onDisk(folder, "b.md") == "---\nnote62-id: \(copy)\n---\nBody\n!")
    }

    @Test func aDuplicateFoundBeforeAnyEditIsShownWithoutAnEdit() async throws {
        let folder = try TempFolder()
        try folder.write("b.md", "---\nnote62-id: \(Self.own)\n---\nBody\n")
        let (note, buffer) = try open(folder, "b.md")
        let own = try #require(UUID(uuidString: Self.own))
        note.resolveStableID { _ in ["a.md", "b.md"] }
        try await waitForCheck(of: own, in: note)
        let copy = StableNoteID.derived(replacing: own, path: "b.md").uuidString.lowercased()
        #expect(buffer.text == "---\nnote62-id: \(copy)\n---\nBody\n")
        #expect(!note.isDirty)
        #expect(try onDisk(folder, "b.md") == "---\nnote62-id: \(Self.own)\n---\nBody\n")
    }

    /// Waits until a save asked the index about `id` and the answer came.
    private func waitForCheck(of id: UUID, in note: OpenNote) async throws {
        for _ in 0..<200 where note.stableID?.asked.contains(id) != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(note.stableID?.asked.contains(id) == true)
        await note.stableID?.pendingCheck?.value
    }

    @Test func aValidIDTheUserTypedIsKept() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nnote62-id: \(Self.own)\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        note.resolveStableID { _ in ["A.md"] }
        let typed = UUID().uuidString.lowercased()
        let text = "---\nnote62-id: \(typed)\n---\nBody\n"
        edit(text, in: note, buffer)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == text)
        try await waitForCheck(of: try #require(UUID(uuidString: typed)), in: note)
        #expect(buffer.text == text)
    }

    @Test func undoOfTheRepairStaysAndRedoIsKept() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try open(folder, "A.md")
        let repaired = "---\nnote62-id: \(derived("A.md"))\n---\n# A\n!\n"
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
        let again = "---\nnote62-id: \(derived("A.md"))\n---\n# A\n!?\n"
        #expect(try onDisk(folder, "A.md") == again)
        #expect(buffer.text == again)
    }
}

/// A text view stand-in that tells the session about an edit, as the real one does, and counts how the text changed:
/// an edit of the app keeps the undo history, a replace from disk drops it.
@MainActor
private final class AppEditBuffer: EditorBuffer {
    var text = ""
    weak var session: EditorSession?
    private(set) var appEdits = 0
    private(set) var replacedFromDisk = 0

    func replace(_ range: NSRange, with replacement: String) {
        replacedFromDisk += 1
        apply(range, replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyUserEdit(_ edit: TextEdit) {
        apply(edit.range, edit.replacement)
        session?.userDidEdit()
    }

    func applyAppEdit(_ edit: TextEdit) {
        appEdits += 1
        applyUserEdit(edit)
    }

    private func apply(_ range: NSRange, _ replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }
}
