import EditorKit
import Foundation
import IndexKit
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

/// The stable ID of an open note (docs/02, "Stable note ID"): the editor shows it from the start, not as an
/// edit, so opening, a change from disk and switching notes never write; the first save after an edit carries it.
@MainActor
@Suite struct OpenNoteStableIDTests {
    private func open(_ folder: TempFolder, _ path: String) throws -> (OpenNote, FakeBuffer) {
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: path, text: try vault.readNote(at: path), autosaveDelay: .milliseconds(20),
            maxDelay: .milliseconds(40), assignsStableID: true)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    private func onDisk(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    /// Longer than every timer of the editor: a save would have happened.
    private func waitPastAutosave() async throws { try await Task.sleep(for: .milliseconds(150)) }

    private func id(_ path: String) -> String { StableNoteID.derived(path: path).uuidString.lowercased() }

    @Test func openingShowsTheIDAndWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try open(folder, "A.md")
        #expect(buffer.text == "---\nnote62-id: \(id("A.md"))\n---\n# A\n")
        #expect(note.text == buffer.text)
        #expect(!note.isDirty)
        #expect(note.status == .saved)
        note.flushNow()
        try await waitPastAutosave()
        note.close()
        #expect(try onDisk(folder, "A.md") == "# A\n")
    }

    @Test func theFirstSaveAfterAnEditWritesIt() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\ntitle: A\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        buffer.type("more", in: note)
        #expect(await eventually { note.status == .saved })
        let disk = try onDisk(folder, "A.md")
        #expect(disk == "---\nnote62-id: \(id("A.md"))\ntitle: A\n---\nBody\nmore\n")
        // The echo of the write is no change.
        #expect(!note.diskDidChange(disk))
        #expect(!note.isDirty)
    }

    @Test func anInvalidIDIsRepairedOnlyWithAnEdit() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nnote62-id: 42\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        #expect(buffer.text == "---\nnote62-id: \(id("A.md"))\n---\nBody\n")
        try await waitPastAutosave()
        #expect(try onDisk(folder, "A.md") == "---\nnote62-id: 42\n---\nBody\n")
        buffer.type("!", in: note)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == "---\nnote62-id: \(id("A.md"))\n---\nBody\n!\n")
    }

    @Test func aValidIDStaysAsItIs() throws {
        let folder = try TempFolder()
        let text = "---\nnote62-id: 3F2B8C1E-4D5A-4E6F-8A9B-0C1D2E3F4A5B\n---\nBody\n"
        try folder.write("A.md", text)
        let (_, buffer) = try open(folder, "A.md")
        #expect(buffer.text == text)
    }

    @Test func aChangeFromDiskIsShownWithTheIDAndWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try open(folder, "A.md")
        try folder.write("A.md", "# A changed\n")
        _ = note.diskDidChange("# A changed\n")
        #expect(buffer.text == "---\nnote62-id: \(id("A.md"))\n---\n# A changed\n")
        #expect(!note.isDirty)
        try await waitPastAutosave()
        note.close()
        #expect(try onDisk(folder, "A.md") == "# A changed\n")
    }

    @Test func switchingNotesWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let (first, _) = try open(folder, "A.md")
        try await waitPastAutosave()
        first.close()
        let (second, buffer) = try open(folder, "B.md")
        #expect(buffer.text.contains(id("B.md")))
        try await waitPastAutosave()
        second.close()
        #expect(try onDisk(folder, "A.md") == "# A\n")
        #expect(try onDisk(folder, "B.md") == "# B\n")
    }

    @Test func aDiagramSourceGetsNoID() throws {
        let folder = try TempFolder()
        try folder.write("flow.mermaid", "graph TD\n")
        let (_, buffer) = try open(folder, "flow.mermaid")
        #expect(buffer.text == "graph TD\n")
    }

    @Test func aCopyWhosePathSortsLaterTakesAnotherID() async throws {
        let folder = try TempFolder()
        let shared = UUID()
        let text = "---\nnote62-id: \(shared.uuidString.lowercased())\n---\nBody\n"
        try folder.write("b.md", text)
        let (note, buffer) = try open(folder, "b.md")
        note.resolveStableID { _ in ["a.md", "b.md"] }
        let copy = StableNoteID.derived(replacing: shared, path: "b.md").uuidString.lowercased()
        #expect(await eventually { buffer.text.contains(copy) })
        #expect(!note.isDirty)
        try await waitPastAutosave()
        #expect(try onDisk(folder, "b.md") == text)
        buffer.type("!", in: note)
        note.flushNow()
        #expect(try onDisk(folder, "b.md") == "---\nnote62-id: \(copy)\n---\nBody\n!\n")
    }

    @Test func theNoteWhosePathSortsFirstKeepsItsID() async throws {
        let folder = try TempFolder()
        let text = "---\nnote62-id: \(UUID().uuidString.lowercased())\n---\nBody\n"
        try folder.write("a.md", text)
        let (note, buffer) = try open(folder, "a.md")
        note.resolveStableID { _ in ["a.md", "b.md"] }
        try await waitPastAutosave()
        #expect(buffer.text == text)
    }

    @Test func anAnswerAfterAnEditIsWrittenByTheSave() async throws {
        let folder = try TempFolder()
        let shared = UUID()
        try folder.write("b.md", "---\nnote62-id: \(shared.uuidString.lowercased())\n---\nBody\n")
        let (note, buffer) = try open(folder, "b.md")
        buffer.type("!", in: note)
        note.resolveStableID { $0 == shared ? ["a.md", "b.md"] : ["b.md"] }
        let copy = StableNoteID.derived(replacing: shared, path: "b.md").uuidString.lowercased()
        // The edit is not touched by the answer; the save writes the new ID, and the editor shows what the disk has.
        #expect(await eventually { (try? onDisk(folder, "b.md")) == "---\nnote62-id: \(copy)\n---\nBody\n!\n" })
        #expect(buffer.text == "---\nnote62-id: \(copy)\n---\nBody\n!")
    }
}
