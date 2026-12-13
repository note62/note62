import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

private func onDisk(_ folder: TempFolder, _ path: String) throws -> String {
    try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
}

/// What the editor does with files that other parts of the app or other programs write (merges, restored versions).
@MainActor
@Suite struct OpenNoteMergeTests {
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

    /// Codex finding (PR 269): a read that began before a later own save finished and returns an earlier save of the
    /// editor is stale, also after a merge cleared the echo filter: it changes nothing and asks nothing.
    @Test func aStaleReadOfAnEarlierSaveArrivingAfterAMergeIsIgnored() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "l1\nl2\nl3\nl4\nl5\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(60))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)
        note.flushNow()
        let earlier = try onDisk(folder, "A.md")
        let readStarted = Date()  // the watcher read the file here and found the earlier save
        buffer.type("y", in: note)
        let theirs = "L1\nl2\nl3\nl4\nl5\nx\n"
        try vault.replaceNote(theirs, at: "A.md", ifUnchangedFrom: earlier)
        note.diskDidChange(theirs)
        note.flushNow()
        let merged = try onDisk(folder, "A.md")
        #expect(merged == "L1\nl2\nl3\nl4\nl5\nxy\n")
        buffer.type("z", in: note)
        // The result of that read arrives now.
        #expect(note.diskDidChange(earlier, readStartedAt: readStarted) == false)
        #expect(note.conflict == nil)
        #expect(buffer.text == "L1\nl2\nl3\nl4\nl5\nxyz")
        // A fresh read of the same earlier text is a restore by somebody else.
        note.diskDidChange(earlier)
        #expect(note.conflict?.disk == earlier)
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

    /// Codex finding (PR 269): a stale read of an earlier save of the editor, arriving after a newer state that equals
    /// the text of the editor was acknowledged, changes nothing; a fresh read of the same text is a restore.
    @Test func aStaleReadOfAnEarlierSaveArrivingAfterAnAcknowledgedStateIsIgnored() throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(60))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("a", in: note)
        let readStarted = Date()  // the watcher starts to read the file; the save A finishes meanwhile and is found
        note.flushNow()
        let saveA = try onDisk(folder, "A.md")
        buffer.type("b", in: note)
        // Another writer stores the text that the editor has; it is acknowledged before the editor saves again.
        note.diskDidChange("one\nab\n")
        buffer.type("c", in: note)
        // The result of the read of A arrives now.
        #expect(note.diskDidChange(saveA, readStartedAt: readStarted) == false)
        #expect(note.conflict == nil)
        #expect(buffer.text == "one\nabc")
        // A fresh read of A is a restore by somebody else.
        note.diskDidChange(saveA)
        #expect(note.conflict?.disk == saveA)
    }
}
