import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
private func editingSession(_ folder: TempFolder) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60))
    await session.start()
    return session
}

@MainActor
private func openAndAttach(_ session: VaultSession, _ path: String) async -> (OpenNote, FakeBuffer)? {
    session.select(path)
    guard await eventually({ session.openNote?.path == path }), let note = session.openNote else { return nil }
    let buffer = FakeBuffer()
    note.editor.attach(buffer)
    return (note, buffer)
}

@MainActor
@Suite struct VaultSessionEditingTests {
    @Test func selectingANoteCreatesTheEditorModel() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        #expect(buffer.text == withID("# A\n"))
        #expect(note.text == withID("# A\n"))
    }

    @Test func aNoteThatCannotBeSavedWhenItIsLeftIsKeptUntilItIsWritten() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "Sub/A.md"))
        // A file where the folder was makes the write fail.
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type(" edited", in: note)
        session.select("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(session.unsavedClosedNotes.count == 1)
        #expect(note.isDirty)
        // The disk is fine again: the text that was typed is written, nothing was lost.
        try folder.remove("Sub")
        try folder.write("Sub/A.md", "# A\n")
        session.saveOpenNote()
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Sub/A.md"), encoding: .utf8)
                == withID("# A\n edited\n", path: "Sub/A.md"))
        #expect(session.unsavedClosedNotes.isEmpty)
    }

    @Test func aTaskChangeGoesThroughANoteThatIsKeptAfterAFailedSave() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "- [ ] one\n")
        try folder.write("B.md", "# B\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "Sub/A.md"))
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type(" x", in: note)
        session.select("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(session.unsavedClosedNotes.count == 1)
        // The change is made in the kept editor, not on disk behind its back: the retry cannot overwrite it.
        let kept = try #require(session.unsavedClosedNotes.first)
        // The kept editor starts with the stable ID's frontmatter; the task is the first line of the file.
        let keptLines: [Substring] = kept.editor.text.split(separator: "\n")
        let firstLine: Substring = try #require(keptLines.first { $0.hasPrefix("- [ ]") })
        let source = String(firstLine)
        let edited = try session.editTask(
            inNote: "Sub/A.md", line: .disk(DiskLine(0)), source: source, change: .setText("two"))
        #expect(edited)
        #expect(kept.editor.text.contains("two"))
        try folder.remove("Sub")
        try folder.write("Sub/A.md", "- [ ] one\n")
        session.saveOpenNote()
        let written = try String(contentsOf: folder.url.appendingPathComponent("Sub/A.md"), encoding: .utf8)
        #expect(written.contains("two"))
    }

    @Test func switchingNotesSavesTheChangesOfTheFirst() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        buffer.type(" edited", in: note)
        session.select("B.md")
        // Written before the other note is even loaded.
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8)
                == withID("# A\n edited\n"))
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(session.openNote !== note)
    }

    @Test func stoppingTheSessionSavesTheChanges() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .seconds(60))
        await session.start()
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        buffer.type("!", in: note)
        session.stop()
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8) == withID("# A\n!\n"))
    }

    @Test func aChangeFromOutsideReachesTheEditor() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        try folder.write("A.md", "# A\nfrom outside\n")
        #expect(await eventually { buffer.text == withID("# A\nfrom outside\n") })
        #expect(note.conflict == nil)
    }

    @Test func aChangeFromOutsideDuringEditingIsAConflict() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .seconds(60))
        await session.start()
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        buffer.type("mine", in: note)
        try folder.write("A.md", "# A\ntheirs\n")
        #expect(await eventually { note.conflict != nil })
        note.resolveConflict(.useDisk)
        #expect(buffer.text == withID("# A\ntheirs\n"))
    }

    @Test func ourOwnSaveDoesNotComeBackAsAConflict() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        buffer.type("one", in: note)
        #expect(await eventually { note.status == .saved })
        buffer.type("two", in: note)
        try await Task.sleep(for: .milliseconds(500))
        #expect(note.conflict == nil)
        #expect(await eventually { note.status == .saved })
        #expect(buffer.text == withID("# A\nonetwo"))
    }

    @Test func aDeletedNoteWithUnsavedChangesKeepsItsEditor() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .seconds(60))
        await session.start()
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        buffer.type("keep me", in: note)
        try folder.remove("A.md")
        #expect(await eventually { session.note == .failed(path: "A.md", .notFound) })
        #expect(session.openNote === note)
    }

    @Test func aDeletedCleanNoteLosesItsEditor() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        _ = try #require(await openAndAttach(session, "A.md"))
        try folder.remove("A.md")
        #expect(await eventually { session.openNote == nil })
    }
}

@MainActor
@Suite struct TaskToggleInOpenNoteTests {
    @Test func theOpenNoteChangesInItsEditorAndIsSavedLater() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n- [ ] Zavolat\n- [ ] Napsat\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        #expect(try session.toggleTask(inNote: "A.md", line: .disk(DiskLine(2)), source: "- [ ] Napsat"))
        #expect(buffer.text.hasPrefix(withID("# A\n- [ ] Zavolat\n- [x] Napsat done:")))
        note.editor.userDidEdit()  // what the text view reports after an edit of the user
        #expect(note.isDirty, "an edit of the user: the note is saved by the usual autosave")
        #expect(await eventually { !note.isDirty })
        #expect(try session.vault.readNote(at: "A.md").contains("- [x] Napsat done:"))
    }

    @Test func theOpenNoteWithoutATextViewIsNotWrittenBehindItsEditor() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n- [ ] Zavolat\n- [ ] Napsat\n")
        let session = try await editingSession(folder)
        defer { session.stop() }
        let (note, _) = try #require(await openAndAttach(session, "A.md"))
        note.editor.detach()
        #expect(try session.toggleTask(inNote: "A.md", line: .disk(DiskLine(2)), source: "- [ ] Napsat"))
        #expect(note.editor.text.contains("- [x] Napsat done:"))
        #expect(note.isDirty, "the editor owns the change; nothing else wrote the file")
        #expect(await eventually { !note.isDirty })
        #expect(try session.vault.readNote(at: "A.md") == note.editor.text)
    }
}
