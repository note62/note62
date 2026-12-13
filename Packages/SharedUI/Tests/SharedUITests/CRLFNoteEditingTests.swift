import EditorKit
import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// An open note whose file has CRLF and a BOM (issue 252): the editor works with `\n` only, the file keeps its form,
/// and neither the save nor a change by another part of the app makes a false conflict.
@MainActor
@Suite struct CRLFNoteEditingTests {
    private static let original = "\u{FEFF}a\r\nb\r\nc\r\n"

    private struct Opened {
        let note: OpenNote
        let buffer: FakeBuffer
        let vault: Vault
    }

    private func open(_ folder: TempFolder, echoLifetime: TimeInterval = 10) throws -> Opened {
        try folder.writeBytes("A.md", Array(Self.original.utf8))
        let vault = try Vault.open(at: folder.url)
        let text = try vault.readNote(at: "A.md")
        let note = OpenNote(
            vault: vault, path: "A.md", text: text, autosaveDelay: .seconds(3600), echoLifetime: echoLifetime)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return Opened(note: note, buffer: buffer, vault: vault)
    }

    @Test(.timeLimit(.minutes(1)))
    func theEditorHoldsLineFeedsOnlyAndTheSaveKeepsTheFormOfTheFile() async throws {
        let folder = try TempFolder()
        let opened = try open(folder)
        let (note, buffer) = (opened.note, opened.buffer)
        #expect(note.text == "a\nb\nc\n")
        buffer.type("d\n", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        let after = try folder.read("A.md")
        #expect(after == Data("\u{FEFF}a\r\nb\r\nc\r\nd\r\n".utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeByAnotherPartOfTheAppIsMergedWithoutAQuestion() async throws {
        let folder = try TempFolder()
        let opened = try open(folder)
        let (note, buffer, vault) = (opened.note, opened.buffer, opened.vault)
        buffer.type("typed\n", in: note)
        #expect(note.isDirty)
        // A view changes the line `b` (the app's own write, in the form of the file).
        let edited = try vault.readNote(at: "A.md").replacingOccurrences(of: "b", with: "B")
        try vault.replaceNote("\u{FEFF}" + edited, at: "A.md")
        let disk = try vault.readNote(at: "A.md")
        _ = note.diskDidChange(disk)
        #expect(note.conflict == nil)
        #expect(note.editor.text == "a\nB\nc\ntyped\n")
        #expect(note.isDirty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theReportOfOurOwnSavedFileIsNoConflictAndNoReload() async throws {
        let folder = try TempFolder()
        // The memory of own writes is gone at once: the report is judged by the content alone.
        let opened = try open(folder, echoLifetime: 0)
        let (note, buffer, vault) = (opened.note, opened.buffer, opened.vault)
        buffer.type("d", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        let bytes = try folder.read("A.md")
        #expect(bytes == Data("\u{FEFF}a\r\nb\r\nc\r\nd\r\n".utf8))

        _ = note.diskDidChange(try vault.readNote(at: "A.md"))
        #expect(note.conflict == nil)
        #expect(note.text == "a\nb\nc\nd")
        #expect(buffer.text == "a\nb\nc\nd")
        #expect(note.status == .saved)
        let value1 = try folder.read("A.md")
        #expect(value1 == bytes)
        // A second report of the same file changes nothing either.
        _ = note.diskDidChange(try vault.readNote(at: "A.md"))
        #expect(note.conflict == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNoteWithoutAFinalNewlineStaysThatWayAndIsNoFalseChange() async throws {
        let folder = try TempFolder()
        try folder.writeBytes("B.md", Array("one\r\ntwo".utf8))
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "B.md", text: try vault.readNote(at: "B.md"), autosaveDelay: .seconds(3600),
            echoLifetime: 0)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("!", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        let value2 = try folder.read("B.md")
        #expect(value2 == Data("one\r\ntwo!".utf8))
        _ = note.diskDidChange(try vault.readNote(at: "B.md"))
        #expect(note.conflict == nil)
        #expect(note.text == "one\ntwo!")
        // Pressing Enter at the end is a change of the user and is kept.
        buffer.type("\n", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        let value3 = try folder.read("B.md")
        #expect(value3 == Data("one\r\ntwo!\r\n".utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeFromAViewIsMergedIntoANoteWithoutAFinalLineEnding() async throws {
        let folder = try TempFolder()
        try folder.writeBytes("C.md", Array("---\nstatus: a\n---\nbody".utf8))
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "C.md", text: try vault.readNote(at: "C.md"), autosaveDelay: .seconds(3600))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("!", in: note)
        let edit = ViewEdit.setProperty(notePath: "C.md", key: "status", value: .text("b"), expected: .any)
        let changed = try ViewEditor(vault: vault).apply(edit)
        #expect(changed)
        _ = note.diskDidChange(try vault.readNote(at: "C.md"))
        #expect(note.conflict == nil)
        #expect(note.editor.text == "---\nstatus: b\n---\nbody!")
    }
}
