import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A save of the editor is checked against the file at the moment of the write (issue 223): a change nobody has
/// reported yet is a conflict, not an overwrite. The watcher is made so slow (`pollInterval`) that it never reports in
/// time, which is the window made long. Nothing sleeps for a fixed time; the tests wait for the state they expect.
@MainActor
@Suite struct ConditionalSaveTests {
    private struct Opened {
        let session: VaultSession
        let note: OpenNote
        let buffer: FakeBuffer
    }

    private func open(
        _ folder: TempFolder, text: String = "# A\nbefore\n"
    ) async throws -> Opened {
        try folder.write("A.md", text)
        let session = try await scenarioSession(folder, pollInterval: 3600)
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        return Opened(session: session, note: note, buffer: buffer)
    }

    // MARK: - What the user chooses

    @Test(.timeLimit(.minutes(1)))
    func keepingMineAfterTheSaveFoundAChangeWritesTheEditorText() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs\n")
        note.saveNow()
        #expect(await eventually { note.conflict != nil })

        note.resolveConflict(.keepLocal)
        #expect(note.conflict == nil)
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        #expect(try folder.readText("A.md") == withID("# A\nbefore\nmine\n"))
    }

    @Test(.timeLimit(.minutes(1)))
    func loadingTheirsAfterTheSaveFoundAChangeDropsTheEditorTextAndWritesNothing() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try folder.replaceByRename("A.md", "# A\r\ntheirs\r\n")
        note.saveNow()
        #expect(await eventually { note.conflict != nil })

        note.resolveConflict(.useDisk)
        // The editor holds `\n` only; the file keeps its CRLF.
        #expect(buffer.text == withID("# A\ntheirs\n"))
        #expect(!note.isDirty)
        #expect(try folder.read("A.md") == Data("# A\r\ntheirs\r\n".utf8))
    }

    /// "Both versions": closing with the question open keeps the file as the other program wrote it and the typed
    /// text beside it.
    @Test(.timeLimit(.minutes(1)))
    func closingWithTheConflictOpenKeepsBothVersions() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs\n")
        note.saveNow()
        #expect(await eventually { note.conflict != nil })

        #expect(note.close())
        #expect(try folder.readText("A.md") == "# A\ntheirs\n")
        #expect(try folder.readText("A (local copy).md") == withID("# A\nbefore\nmine\n"))
    }

    // MARK: - Closing and quitting (the synchronous path)

    @Test(.timeLimit(.minutes(1)))
    func closingNeverOverwritesAChangeTheWatcherHasNotReportedAndKeepsTheTypedText() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs\n")

        // No save was asked for and the watcher has not reported anything: the write happens in `close()`.
        #expect(note.close())
        #expect(try folder.readText("A.md") == "# A\ntheirs\n")
        #expect(try folder.readText("A (local copy).md") == withID("# A\nbefore\nmine\n"))
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTheSessionKeepsTheTypedTextWhenTheFileChangedUnnoticed() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        buffer.type("mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs\n")
        session.stop()
        #expect(try folder.readText("A.md") == "# A\ntheirs\n")
        #expect(try folder.readText("A (local copy).md") == withID("# A\nbefore\nmine\n"))
    }

    @Test(.timeLimit(.minutes(1)))
    func flushingWhenNothingChangedOnDiskWritesTheText() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        note.flushNow()
        #expect(note.status == .saved)
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == withID("# A\nbefore\nmine\n"))
    }

    // MARK: - The file is gone or something else

    /// What the editor does today: a note that was deleted or renamed away is written again under its name (the
    /// text is not lost); the watcher's report of the removal is what tells the user.
    @Test(.timeLimit(.minutes(1)))
    func aNoteThatWasRemovedIsWrittenAgainWithoutAConflict() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try folder.remove("A.md")
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == withID("# A\nbefore\nmine\n"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderInPlaceOfTheNoteIsNotReplacedAndTheTextStaysInTheEditor() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try folder.remove("A.md")
        try folder.makeFolder("A.md")
        note.saveNow()
        #expect(
            await eventually {
                if case .failed = note.status { return true }
                return false
            })
        #expect(note.isDirty)
        #expect(buffer.text.hasSuffix("mine"))
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.absolute("A.md").path, isDirectory: &isFolder))
        #expect(isFolder.boolValue)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkInPlaceOfTheNoteIsNotFollowed() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        try folder.write("Target.md", "target\n")
        buffer.type("mine", in: note)
        try folder.remove("A.md")
        try FileManager.default.createSymbolicLink(
            atPath: folder.absolute("A.md").path, withDestinationPath: folder.absolute("Target.md").path)
        note.saveNow()
        #expect(
            await eventually {
                if case .failed = note.status { return true }
                return false
            })
        #expect(try folder.readText("Target.md") == "target\n")
        #expect(note.isDirty)
    }

    // MARK: - The editor's own writes are no conflict

    /// Saves that follow each other (a write that has not finished when the next is asked for) expect what the one
    /// before stored, not the text the editor was opened with.
    @Test(.timeLimit(.minutes(1)))
    func savesInARowDoNotConflictWithEachOther() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder)
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        for number in 1...25 {
            buffer.type(" \(number)", in: note)
            note.saveNow()
        }
        #expect(await eventually { note.status == .saved && !note.isDirty })
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == withID("# A\nbefore\n" + (1...25).map { " \($0)" }.joined() + "\n"))
    }

    /// A write that takes longer than the editor remembers its own echoes for is still the editor's own.
    @Test(.timeLimit(.minutes(1)))
    func aSaveAfterALongWriteIsNoConflictWithTheWriteBefore() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let release = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let note = OpenNote(
            vault: vault, path: "A.md", text: "one\n", autosaveDelay: .seconds(3600), maxDelay: .seconds(3600),
            access: OpenNote.Access(
                writer: { text, expected in
                    started.signal()
                    release.wait()  // a slow disk
                    return try vault.writeNote(text, to: "A.md", ifUnchangedFrom: expected)
                },
                reader: { OpenNote.DiskRead(try vault.readNote(at: "A.md")) }))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)
        note.saveNow()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                started.wait()
                done.resume()
            }
        }
        buffer.type("y", in: note)
        note.saveNow()  // waits for the first write to finish
        release.signal()
        release.signal()
        #expect(await eventually { note.status == .saved && !note.isDirty })
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == "one\nxy\n")
    }

    /// Another part of the app (a view, a link refactor, a task button) wrote the note while the user was typing and
    /// the save came before the watcher reported it: the two changes are merged, nobody is asked.
    @Test(.timeLimit(.minutes(1)))
    func aWriteOfAnotherPartOfTheAppIsMergedWhenTheSaveFindsIt() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "first\nsecond\nthird\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try session.vault.replaceNote("FIRST\nsecond\nthird\n", at: "A.md", ifUnchangedFrom: "first\nsecond\nthird\n")
        note.saveNow()
        #expect(await eventually { buffer.text == withID("FIRST\nsecond\nthird\nmine") })
        #expect(note.conflict == nil)
        note.saveNow()
        #expect(await eventually { note.status == .saved && !note.isDirty })
        #expect(try folder.readText("A.md") == withID("FIRST\nsecond\nthird\nmine\n"))
    }

    /// What the other program writes is something the editor wrote itself a while ago (a restored version): it is still
    /// a change of somebody else, the filter for echoes of the editor's writes does not hide it.
    @Test(.timeLimit(.minutes(1)))
    func anOldVersionThatComesBackIsAConflictNotAnEcho() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "one\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type(" two", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved && !note.isDirty })
        buffer.type(" three", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved && !note.isDirty })
        // Somebody puts back the first version the editor saved; the watcher is not told.
        try folder.replaceByRename("A.md", "one\n two\n")
        buffer.type(" four", in: note)
        note.saveNow()
        #expect(await eventually { note.conflict != nil })
        #expect(try folder.readText("A.md") == "one\n two\n")
    }

    // MARK: - A late result of an older write

    /// An autosave is out, the note is closed or flushed by a write of its own, and then the result of the autosave
    /// comes back: it must not make the baseline the older text, or the next save conflicts with the editor itself.
    @Test(.timeLimit(.minutes(1)))
    func theLateResultOfAnOlderWriteDoesNotMakeTheNextSaveConflict() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "one\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type(" two", in: note)
        note.saveNow()  // queued, its result comes back to the main thread after the next line
        buffer.type(" three", in: note)
        note.flushNow()  // writes everything, synchronously, behind the first write
        #expect(try folder.readText("A.md") == withID("one\n two three\n"))
        #expect(await eventually { note.status == .saved })
        buffer.type(" four", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved && !note.isDirty })
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == withID("one\n two three four\n"))
    }

    /// The file a read shows is the editor's own write (reported late) or a state of its own: only the second is a
    /// new state for the locked note to remember.
    @Test(.timeLimit(.minutes(1)))
    func aReportOfTheEditorsOwnWriteIsNotANewStateOfTheFile() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "one\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type(" two", in: note)
        note.flushNow()
        let written = try folder.readText("A.md")
        #expect(withoutNewID(written) == "one\n two\n")
        #expect(note.diskDidChange(written) == false)
        #expect(note.diskDidChange("one\n somebody else\n", readStartedAt: Date().addingTimeInterval(60)))
    }
}
