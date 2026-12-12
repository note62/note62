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

    /// Codex finding (PR 62): taking in a newer state of the file drops the predictions of the writes that are over,
    /// so that an older text restored later by another app is a change, not the echo of an own write.
    @Test func aNewerDiskStateMakesTheEchoOfAnOlderOwnWriteObsolete() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("x", in: note)
        note.flushNow()
        let stored = try onDisk(folder, "A.md")
        #expect(stored == "one\nx\n")
        // The echo of that write is never reported. The user types on, and another writer stores the newer text.
        buffer.type("y", in: note)
        note.diskDidChange("one\nxy\n")
        #expect(note.conflict == nil)
        buffer.type("z", in: note)
        // Another app restores the first text: that is a change of the file, the user decides.
        note.diskDidChange("one\nx\n")
        #expect(note.conflict?.disk == "one\nx\n")
    }

    /// A write that is still running keeps its prediction when a newer state of the file is taken in: its echo that
    /// arrives later is still the editor's own write.
    @Test func aWriteThatIsStillRunningKeepsItsPredictionWhenANewerStateIsTakenIn() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("x", in: note)
        note.saveNow()  // queued; its result is handled on the main thread, which this test does not give up yet
        buffer.type("y", in: note)
        note.diskDidChange("one\nxy\n")  // a newer state: equals the text of the editor, normalized
        #expect(note.conflict == nil)
        #expect(note.diskDidChange("one\nx\n") == false)  // the echo of the running write
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
        await waitForStatus(note) { $0 != .saving }
    }

    /// Codex finding (PR 134): an older save of this editor that another app restores is no write of the app itself,
    /// so it is not merged into the unsaved text without a question.
    @Test func anOlderEditorSaveRestoredByAnotherAppIsAskedAbout() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("three\n", in: note)
        note.flushNow()
        let first = try onDisk(folder, "A.md")
        buffer.text = "ONE\ntwo\nthree\n"
        buffer.type("", in: note)
        note.flushNow()
        let second = try onDisk(folder, "A.md")
        #expect(second == "ONE\ntwo\nthree\n")
        buffer.type("!", in: note)
        #expect(note.isDirty)
        note.diskDidChange(first)
        #expect(note.conflict?.disk == first)
        #expect(buffer.text == "ONE\ntwo\nthree\n!")
    }

    /// The same when the save is older than the memory of the echoes (`echoLifetime`) but the vault still remembers it.
    @Test func anEditorSaveThatTheEchoFilterNoLongerKnowsIsStillNotAnEditOfTheApp() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(60),
            echoLifetime: 0)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("three\n", in: note)
        note.flushNow()
        let first = try onDisk(folder, "A.md")
        buffer.text = "ONE\ntwo\nthree\n"
        buffer.type("", in: note)
        note.flushNow()
        buffer.type("!", in: note)
        // The vault still remembers the save (so it could pass for an edit of the app), the echo filter of the editor
        // (`echoLifetime: 0`) does not.
        #expect(vault.ownWrites.contains(first, at: "A.md"))
        note.diskDidChange(first)
        #expect(note.conflict?.disk == first)
        #expect(buffer.text == "ONE\ntwo\nthree\n!")
    }

    /// After the change of another part of the app was merged, an older save of the editor that is restored is still
    /// a change of somebody else (not merged back, and not taken for an echo either).
    @Test func anEditorSaveRestoredAfterAMergeIsAskedAbout() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\ntwo\nthree\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(60))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("!", in: note)
        note.flushNow()
        let saved = try onDisk(folder, "A.md")
        buffer.type("?", in: note)
        // Another part of the app (a view) rewrites the first line while the editor has unsaved text.
        let view = "ONE\ntwo\nthree\n!\n"
        try vault.replaceNote(view, at: "A.md", ifUnchangedFrom: saved)
        note.diskDidChange(view)
        #expect(note.conflict == nil)
        #expect(buffer.text == "ONE\ntwo\nthree\n!?")
        note.diskDidChange(saved)
        #expect(note.conflict?.disk == saved)
        #expect(buffer.text == "ONE\ntwo\nthree\n!?")
    }

    /// What the app took in by a merge is not "another part of the app" any more: when somebody else writes it again
    /// after the editor saved on top of it, the unsaved text is asked about, not merged away.
    @Test func aStateTakenInByAMergeRestoredLaterByAnotherProgramIsAskedAbout() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "l1\nl2\nl3\nl4\nl5\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(60))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.text = "l1\nl2\nl3?\nl4\nl5\n"
        buffer.type("", in: note)
        // Another part of the app writes the first line; it is merged.
        let theirs = "L1\nl2\nl3\nl4\nl5\n"
        try vault.replaceNote(theirs, at: "A.md", ifUnchangedFrom: "l1\nl2\nl3\nl4\nl5\n")
        note.diskDidChange(theirs)
        #expect(note.conflict == nil)
        #expect(buffer.text == "L1\nl2\nl3?\nl4\nl5\n")
        // The editor saves the merged text and the user goes on typing.
        note.flushNow()
        let merged = try onDisk(folder, "A.md")
        #expect(merged == "L1\nl2\nl3?\nl4\nl5\n")
        buffer.type("z", in: note)
        // Another program writes the earlier text again.
        note.diskDidChange(theirs)
        #expect(note.conflict?.disk == theirs)
        #expect(buffer.text == "L1\nl2\nl3?\nl4\nl5\nz")
    }

    @Test func theSameStateReportedAgainRightAfterAMergeIsNoQuestion() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "l1\nl2\nl3\nl4\nl5\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(60))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.text = "l1\nl2\nl3?\nl4\nl5\n"
        buffer.type("", in: note)
        let theirs = "L1\nl2\nl3\nl4\nl5\n"
        try vault.replaceNote(theirs, at: "A.md", ifUnchangedFrom: "l1\nl2\nl3\nl4\nl5\n")
        note.diskDidChange(theirs)
        note.diskDidChange(theirs)
        #expect(note.conflict == nil)
        #expect(buffer.text == "L1\nl2\nl3?\nl4\nl5\n")
        #expect(note.isDirty)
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
        // The file is what the watcher reports; a save is checked against the file itself.
        try folder.write("A.md", "theirs\n")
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

    /// Waits for `note` to reach a status (see `waitUntil`).
    private func waitForStatus(_ note: OpenNote, _ matches: @MainActor (SaveStatus) -> Bool) async {
        await waitUntil(watching: { _ = note.status }, { matches(note.status) })
    }

    /// The writer, not the file system, fails, and the saves are asked for by `saveNow()` (the delay is far away),
    /// so nothing depends on timing: the state after each step is the only one it can be in.
    @Test(.timeLimit(.minutes(1)))
    func aFailedWriteIsReportedAndRetried() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let writer = FlakyWriter(vault: vault, path: "A.md", failures: 1)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(3600),
            maxDelay: .seconds(3600), writer: writer.write)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)

        note.saveNow()
        await waitForStatus(note) { if case .failed = $0 { true } else { false } }
        #expect(writer.attempts == 1)
        #expect(note.isDirty)
        #expect(try onDisk(folder, "A.md") == "one\n")

        // The retry is the next save: it stores the text that was kept.
        note.saveNow()
        await waitForStatus(note) { $0 == .saved }
        #expect(writer.attempts == 2)
        #expect(!note.isDirty)
        #expect(try onDisk(folder, "A.md") == "one\nx\n")
    }

    /// Nobody asks again after a failure: the session schedules the retry itself.
    @Test(.timeLimit(.minutes(1)))
    func aFailedWriteIsRetriedWithoutBeingAskedAgain() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let writer = FlakyWriter(vault: vault, path: "A.md", failures: 2)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .milliseconds(1),
            writer: writer.write)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)

        await waitForStatus(note) { $0 == .saved }
        #expect(writer.attempts == 3)
        #expect(try onDisk(folder, "A.md") == "one\nx\n")
    }

    /// The file can be reported (and read by the session) while its write still waits to report back to the main
    /// thread. That is our own write, not a change from outside, even when the user has typed on since.
    @Test(.timeLimit(.minutes(1)))
    func theEchoOfAWriteThatHasNotReportedBackYetIsNotAConflict() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let release = DispatchSemaphore(value: 0)
        let written = DispatchSemaphore(value: 0)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(3600),
            maxDelay: .seconds(3600),
            writer: { text in
                let result = try vault.writeNote(text, to: "A.md")
                written.signal()
                release.wait()  // the result is held back, as when the main thread is busy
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
        buffer.type("y", in: note)
        // What the session read from the disk after the write.
        note.diskDidChange("one\nx\n")
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
        release.signal()
        await waitForStatus(note) { $0 == .unsaved }
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
    }

    /// A write is reported more than once (the watcher reports it, and every read of the file that follows can be
    /// reported again). The editor has the text without the final newline the disk has: that is not a change.
    @Test func theSameTextReportedAgainDoesNotReloadTheEditor() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange("one\nx\n")  // the echo of the write
        note.diskDidChange("one\nx\n")  // reported again
        #expect(buffer.text == "one\nx")
        #expect(note.conflict == nil)
        #expect(!note.isDirty)
    }

    @Test func aRepeatedReportAfterTypingAgainIsNoConflict() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("x", in: note)
        note.flushNow()
        note.diskDidChange("one\nx\n")  // the echo of the write
        note.diskDidChange("one\nx\n")  // reported again while clean
        buffer.type("y", in: note)
        note.diskDidChange("one\nx\n")  // and once more after typing: still the saved file
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nxy")
        #expect(note.isDirty)
    }

    @Test func theDiskWithExactlyTheTextOfTheEditorMakesItClean() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let (note, buffer) = try openNote(folder, "A.md", delay: .seconds(60))
        buffer.type("x\n", in: note)
        #expect(note.isDirty)
        note.diskDidChange("one\nx\n")  // another app wrote exactly what the editor has
        #expect(!note.isDirty)
        note.diskDidChange("one\nx\nmore\n")  // a later change from outside merges into the clean editor
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nx\nmore\n")
    }
}
