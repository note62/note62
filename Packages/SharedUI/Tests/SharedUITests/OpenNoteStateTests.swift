import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Transitions of the open note after a refused save (issue 223, review of the pull request): typed text is never
/// dropped by a close, and the result of an old read of the file never overwrites what a later write stored.
@MainActor
@Suite struct OpenNoteStateTests {
    private struct Opened {
        let session: VaultSession
        let note: OpenNote
        let buffer: FakeBuffer
    }

    private func open(_ folder: TempFolder, text: String) async throws -> Opened {
        try folder.write("A.md", text)
        let session = try await scenarioSession(folder, pollInterval: 3600)
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        return Opened(session: session, note: note, buffer: buffer)
    }

    /// The close finds the file changed by another part of the app: the change is merged into the text, and the
    /// merged text is written before the note is dropped. Without the second write the typed text was lost.
    @Test(.timeLimit(.minutes(1)))
    func closingAfterAMergeWritesTheMergedTextBeforeTheNoteIsDropped() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "first\nsecond\nthird\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try session.vault.replaceNote("FIRST\nsecond\nthird\n", at: "A.md", ifUnchangedFrom: "first\nsecond\nthird\n")

        #expect(note.close())
        #expect(!note.isDirty)
        #expect(try folder.readText("A.md") == withID("FIRST\nsecond\nthird\nmine\n"))
    }

    /// The same for the other callers of `flushNow` (a note switch, a refactor, a notification action): after it
    /// nothing is left unsaved when the merge succeeded.
    @Test(.timeLimit(.minutes(1)))
    func flushingAfterAMergeLeavesNothingUnsaved() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "first\nsecond\nthird\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("mine", in: note)
        try session.vault.replaceNote("FIRST\nsecond\nthird\n", at: "A.md", ifUnchangedFrom: "first\nsecond\nthird\n")

        note.flushNow()
        #expect(!note.isDirty)
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == withID("FIRST\nsecond\nthird\nmine\n"))
    }

    /// A write that cannot be done is never reported as closed: the note stays open with its text, unless the
    /// session ends (`finally`), when the text goes to a copy beside the note.
    @Test(.timeLimit(.minutes(1)))
    func aNoteThatCannotBeWrittenIsNotClosedButKeptInACopyAtTheEnd() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "one\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        let vault = session.vault
        note.use(
            OpenNote.Access(
                writer: { _, _ in throw VaultError.invalidPath("A.md") },
                reader: { "one\n" },
                copy: { text, path in _ = try vault.writeNote(text, to: path) }))
        buffer.type(" two", in: note)

        #expect(!note.close())
        #expect(note.isDirty)
        #expect(note.close(finally: true))
        #expect(try folder.readText("A (local copy).md") == withID("one\n two\n"))
    }

    /// An autosave was refused and its read of the file is on its way; a write of the editor stores the text
    /// meanwhile. The old read must not replace the buffer or be taken for the state of the file.
    @Test(.timeLimit(.minutes(1)))
    func aReadThatWasOvertakenByAWriteIsDiscarded() async throws {
        let folder = try TempFolder()
        let opened = try await open(folder, text: "one\n")
        let (session, note, buffer) = (opened.session, opened.note, opened.buffer)
        defer { session.stop() }
        let vault = session.vault
        let gate = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let first = FirstCall()
        note.use(
            OpenNote.Access(
                writer: { text, expected in
                    if first.take() { throw VaultError.conflict("A.md") }
                    return try vault.writeNote(text, to: "A.md", ifUnchangedFrom: expected)
                },
                reader: {
                    started.signal()
                    gate.wait()
                    defer { finished.signal() }
                    return "old version\n"
                }))
        buffer.type(" two", in: note)
        note.saveNow()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                started.wait()
                done.resume()
            }
        }
        note.flushNow()
        #expect(try folder.readText("A.md") == withID("one\n two\n"))
        gate.signal()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                finished.wait()
                done.resume()
            }
        }
        // The result of the read is applied on the main thread a little later: let it run.
        for _ in 0..<50 { await Task.yield() }
        #expect(note.status == .saved)
        #expect(note.conflict == nil)
        #expect(!note.isDirty)
        #expect(buffer.text == withID("one\n two"))
        #expect(try folder.readText("A.md") == withID("one\n two\n"))
    }
}

private final class FirstCall: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    func take() -> Bool {
        lock.withLock {
            defer { value = false }; return value
        }
    }
}
