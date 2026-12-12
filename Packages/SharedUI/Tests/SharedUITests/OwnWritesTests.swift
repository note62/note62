import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The app's own writes must never come back as "the file changed on disk" (issue 132). Every test names a way
/// the watcher reports a write of the app itself.
@MainActor
@Suite struct OwnWritesTests {
    private func openNote(
        _ vault: Vault, _ path: String, writer: OpenNote.Writer? = nil
    ) throws -> (OpenNote, FakeBuffer) {
        let note = OpenNote(
            vault: vault, path: path, text: try vault.readNote(at: path), autosaveDelay: .seconds(3600),
            maxDelay: .seconds(3600), writer: writer)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    /// The same write is reported more than once (a temporary file and a rename are two events), and the second
    /// report can come when the user has typed on.
    @Test func aSecondReportOfOwnWriteAfterTypingOnIsNoConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(try Vault.open(at: folder.url), "A.md")
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange("one\nx\n")  // the echo of the write
        buffer.type("y", in: note)
        note.diskDidChange("one\nx\n")  // reported again, now the editor is dirty
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
    }

    /// The first report is read after a newer write started; the second one is read while the result of the
    /// write has not come back to the main thread yet.
    @Test(.timeLimit(.minutes(1)))
    func aDuplicateReportWhileTheResultOfTheWriteIsPendingIsNoConflict() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let release = DispatchSemaphore(value: 0)
        let written = DispatchSemaphore(value: 0)
        let (note, buffer) = try openNote(
            vault, "A.md",
            writer: { text in
                let result = try vault.writeNote(text, to: "A.md")
                written.signal()
                release.wait()  // the result is held back, as when the main thread is busy
                return result
            })
        buffer.type("x", in: note)
        note.saveNow()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                written.wait()
                done.resume()
            }
        }
        buffer.type("y", in: note)
        note.diskDidChange("one\nx\n")
        note.diskDidChange("one\nx\n")  // the same write once more
        #expect(note.conflict == nil)
        release.signal()
        let settled = await eventually { note.status == .unsaved }
        #expect(settled)
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
    }

    /// A write can take longer than own writes are remembered (a slow disk, a busy machine): while it has not
    /// finished, and right after it has, its echo is still the app's own write.
    @Test(.timeLimit(.minutes(1)))
    func theEchoOfAWriteThatTakesLongerThanWritesAreRememberedIsNoConflict() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let release = DispatchSemaphore(value: 0)
        let written = DispatchSemaphore(value: 0)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(3600),
            maxDelay: .seconds(3600), echoLifetime: 0.05,
            writer: { text in
                let result = try vault.writeNote(text, to: "A.md")
                written.signal()
                release.wait()
                return result
            })
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)
        note.saveNow()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                written.wait()
                done.resume()
            }
        }
        try await Task.sleep(for: .milliseconds(200))  // longer than the write is remembered
        buffer.type("y", in: note)
        note.diskDidChange("one\nx\n")
        #expect(note.conflict == nil)
        release.signal()
        let settled = await eventually { note.status == .unsaved }
        #expect(settled)
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
    }

    /// A read that started before a newer write of the app delivers the older text late.
    @Test func aLateReadOfAnOlderOwnWriteIsNoConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(try Vault.open(at: folder.url), "A.md")
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange("one\nx\n")
        buffer.type("y", in: note)
        note.flushNow()
        note.diskDidChange("one\nxy\n")
        buffer.type("z", in: note)
        note.diskDidChange("one\nx\n", readStartedAt: Date().addingTimeInterval(-60))  // read before the second write
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxyz")
    }

    /// The app changes the open note outside the editor (a view edits a property, a link is rewritten, a task
    /// notification is acted on) while the user has typed: that is the app's own change, merged into the text.
    @Test func anEditOfTheOpenNoteByTheAppIsMergedAndNotAskedAbout() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\nthree\n")
        let vault = try Vault.open(at: folder.url)
        let (note, buffer) = try openNote(vault, "A.md")
        buffer.type("!", in: note)
        try vault.replaceNote("ONE\ntwo\nthree\n", at: "A.md", ifUnchangedFrom: "one\ntwo\nthree\n")
        note.diskDidChange(try vault.readNote(at: "A.md"))
        #expect(note.conflict == nil)
        #expect(buffer.text == "ONE\ntwo\nthree\n!")
    }

    /// The same for a write that replaces the file as it is (no normalization), like a link refactor.
    @Test func anExactReplacementByTheAppIsMergedToo() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\nthree\nfour\n")
        let vault = try Vault.open(at: folder.url)
        let (note, buffer) = try openNote(vault, "A.md")
        buffer.type("!", in: note)
        try vault.replaceNote("one\ntwo\nTHREE\nfour\n", at: "A.md")
        note.diskDidChange(try vault.readNote(at: "A.md"))
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\ntwo\nTHREE\nfour\n!")
    }

    /// Both changed the same place: the app cannot merge that, and the user decides.
    @Test func anOwnEditThatCannotBeMergedIsAConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\n")
        let vault = try Vault.open(at: folder.url)
        let (note, buffer) = try openNote(vault, "A.md")
        buffer.replace(NSRange(location: 0, length: 3), with: "uno")
        note.editor.userDidEdit()
        try vault.replaceNote("ONE\ntwo\n", at: "A.md")
        note.diskDidChange(try vault.readNote(at: "A.md"))
        #expect(note.conflict != nil)
    }

    /// A write of somebody else is a change from outside, also when the app wrote the same file before.
    @Test func aChangeFromOutsideAfterOwnWritesIsStillAConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(try Vault.open(at: folder.url), "A.md")
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange("one\nx\n")
        buffer.type("y", in: note)
        note.diskDidChange("one\nx\nelsewhere\n")
        #expect(note.conflict != nil)
    }

    /// Old own text that comes back long after the write is a change from outside (another app restored it).
    @Test func anOwnTextThatReturnsAfterAnExternalChangeIsAConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(try Vault.open(at: folder.url), "A.md")
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange("one\nx\n")
        note.diskDidChange("one\nx\nelsewhere\n")  // merged into the clean editor
        buffer.type("y", in: note)
        note.diskDidChange("one\nx\n")  // somebody put the old text back
        #expect(note.conflict != nil)
    }

    /// Editor text and disk text that differ only in the form of a character (NFC and NFD) are different bytes:
    /// a change of that kind from outside is not an own write.
    @Test func aRecomposedCharacterFromOutsideIsNotTakenForAnOwnWrite() throws {
        let folder = try TempFolder()
        let decomposed = "cafe\u{301}\n"
        let composed = "caf\u{E9}\n"
        try folder.write("A.md", decomposed)
        let (note, buffer) = try openNote(try Vault.open(at: folder.url), "A.md")
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange(decomposed + "x\n")
        buffer.type("y", in: note)
        note.diskDidChange(composed + "x\n")
        #expect(note.conflict != nil)
    }

    /// The app wrote a version, somebody else changed the note, and then put the app's version back: that is a
    /// change from outside, also while the app's record of its write is still young.
    @Test func aRestoredVersionOfTheAppIsAConflictAfterAnExternalChange() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\nthree\n")
        let vault = try Vault.open(at: folder.url)
        let (note, buffer) = try openNote(vault, "A.md")
        try vault.replaceNote("one\ntwo\nTHREE\n", at: "A.md")  // the app's version
        note.diskDidChange("one\ntwo\nTHREE\n")  // clean editor: taken as it is
        note.diskDidChange("ONE\ntwo\nTHREE\n")  // another app, clean editor again
        buffer.type("!", in: note)
        note.diskDidChange("one\ntwo\nTHREE\n")  // the app's version comes back from outside
        #expect(note.conflict != nil)
    }

    /// Blank lines the user typed at the end stay when the app changes the note.
    @Test func trailingBlankLinesOfTheEditorSurviveAnOwnEdit() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] task\n")
        let vault = try Vault.open(at: folder.url)
        let (note, buffer) = try openNote(vault, "A.md")
        buffer.type("\n\n", in: note)
        try vault.replaceNote("- [x] task\n", at: "A.md", ifUnchangedFrom: "- [ ] task\n")
        note.diskDidChange(try vault.readNote(at: "A.md"))
        #expect(note.conflict == nil)
        #expect(buffer.text == "- [x] task\n\n\n")
    }
}
