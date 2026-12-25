import EditorKit
import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

/// The editor of the desk shows the body of the note only (docs/09, "Ikona v menubaru"): the frontmatter is never in
/// its text, and every save puts back the frontmatter the file has at that moment, byte for byte.
@MainActor @Suite struct CaptureDeskFrontmatterTests {
    private static let id = "6f1c2a9e-3b4d-4c5e-8f70-1a2b3c4d5e6f"
    private static let front = "---\nid: \(id)\ntitle: Inbox\ntags: [work, home]\n---\n"

    private func bytes(_ folder: TempFolder, _ path: String) throws -> Data {
        try Data(contentsOf: folder.url.appendingPathComponent(path))
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func readyNote(_ model: CaptureDeskModel) -> OpenNote? {
        if case .ready(let note) = model.state { return note }
        return nil
    }

    @Test func theDeskShowsTheBodyAndASaveKeepsTheFrontmatter() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.text == "first\n")
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(note.status == .saved)
        #expect(try text(folder, defaultDeskNote) == Self.front + "first\nsecond\n")
        // A second save starts from what the first one wrote.
        #expect(note.editor.applyTextChange(to: "first\nsecond\nthird\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == Self.front + "first\nsecond\nthird\n")
    }

    @Test func theFrontmatterKeepsItsBytesWithWindowsLineEndings() async throws {
        let folder = try TempFolder()
        let front = "---\r\nid: \(Self.id)\r\nstatus:   draft   \r\n---\r\n"
        try folder.write(defaultDeskNote, front + "first\r\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.text == "first\n")
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(try bytes(folder, defaultDeskNote) == Data((front + "first\r\nsecond\r\n").utf8))
    }

    @Test func aNoteWithOnlyAFrontmatterShowsAnEmptyDesk() async throws {
        let folder = try TempFolder()
        // The closing line has no line break: the text typed goes to a line of its own.
        try folder.write(defaultDeskNote, "---\nid: \(Self.id)\n---")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.text.isEmpty)
        #expect(note.editor.applyTextChange(to: "typed\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == "---\nid: \(Self.id)\n---\ntyped\n")
    }

    @Test func aChangeOfTheFrontmatterWhileTheDeskIsOpenIsKept() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        // Another device adds a property; the watcher reports it while the desk is open.
        let changed = "---\nid: \(Self.id)\ntitle: Inbox\ntags: [work, home]\npriority: high\n---\n"
        try folder.write(defaultDeskNote, changed + "first\n")
        await session.handle([.changed(defaultDeskNote)])
        try await Task.sleep(for: .milliseconds(200))
        #expect(note.text == "first\n")
        #expect(note.conflict == nil)
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == changed + "first\nsecond\n")
    }

    @Test func aChangeOfTheFrontmatterNobodyReportedIsKeptByTheNextSave() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        // The frontmatter changes on disk and the watcher has not said so yet: the body is what the desk knows, so
        // the save goes on and keeps the new frontmatter.
        let changed = "---\nid: \(Self.id)\nstatus: done\n---\n"
        try folder.write(defaultDeskNote, changed + "first\n")
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(note.conflict == nil)
        #expect(try text(folder, defaultDeskNote) == changed + "first\nsecond\n")
    }

    /// Deleted elsewhere while the desk is open: the file is made again with its frontmatter (#1252).
    @Test func aDeletedNoteIsMadeAgainWithItsFrontmatter() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        try folder.remove(defaultDeskNote)
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == Self.front + "first\nsecond\n")
    }

    @Test func aDeletedNoteWithoutFrontmatterIsMadeAgainWithoutOne() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        try folder.remove(defaultDeskNote)
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == "first\nsecond\n")
    }

    @Test func aDeletedNoteGetsTheFrontmatterThatWasReportedLast() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        let changed = "---\nid: \(Self.id)\nstatus: done\n---\n"
        try folder.write(defaultDeskNote, changed + "first\n")
        await session.handle([.changed(defaultDeskNote)])
        try await Task.sleep(for: .milliseconds(200))
        try folder.remove(defaultDeskNote)
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == changed + "first\nsecond\n")
    }

    @Test func aChangeOfTheBodyIsShownWithoutTheFrontmatter() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        try folder.write(defaultDeskNote, Self.front + "first\nfrom sync\n")
        await session.handle([.changed(defaultDeskNote)])
        for _ in 0..<100 where note.text != "first\nfrom sync\n" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(note.text == "first\nfrom sync\n")
        #expect(note.editor.applyTextChange(to: "first\nfrom sync\ntyped\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == Self.front + "first\nfrom sync\ntyped\n")
    }

    @Test func aChangeOfAnotherPartOfTheAppIsMergedUnderTheFrontmatter() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "- [ ] call\n\nnotes\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.editor.applyTextChange(to: "- [ ] call\n\nnotes\ntyped\n"))
        // The app ticks the task (a notification) while the user types: merged, no question, no frontmatter shown.
        try session.vault.writeNote(Self.front + "- [x] call\n\nnotes\n", to: defaultDeskNote)
        #expect(note.diskDidChange(try session.vault.readNote(at: defaultDeskNote)))
        #expect(note.conflict == nil)
        #expect(note.text == "- [x] call\n\nnotes\ntyped\n")
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == Self.front + "- [x] call\n\nnotes\ntyped\n")
    }

    @Test func aChangeOfTheBodyWhileTypingAsksAndShowsNoFrontmatter() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "first\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        try folder.write(defaultDeskNote, Self.front + "changed elsewhere\n")
        #expect(note.editor.applyTextChange(to: "first\ntyped\n"))
        note.flushNow()
        // The file is not overwritten, and the question shows the bodies the user knows.
        #expect(try text(folder, defaultDeskNote) == Self.front + "changed elsewhere\n")
        let conflict = try #require(note.conflict)
        #expect(conflict.base == "first\n")
        #expect(conflict.local == "first\ntyped\n")
        #expect(conflict.disk == "changed elsewhere\n")
        // The user keeps the text of the desk: the frontmatter of the file stays.
        note.resolveConflict(.keepLocal)
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == Self.front + "first\ntyped\n")
    }

    @Test func aFrontmatterTypedInTheDeskStaysTheBody() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "plain\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        let typed = "---\ntags: [pasted]\n---\nplain\n"
        #expect(note.editor.applyTextChange(to: typed))
        note.flushNow()
        // An empty frontmatter keeps the typed block in the body: the file shows the editor what it saved.
        let file = try text(folder, defaultDeskNote)
        #expect(file == "---\n---\n" + typed)
        #expect(!note.diskDidChange(file))
        #expect(note.conflict == nil)
        #expect(note.text == typed)
        #expect(note.editor.applyTextChange(to: typed + "more\n"))
        note.flushNow()
        #expect(note.conflict == nil)
        #expect(try text(folder, defaultDeskNote) == "---\n---\n" + typed + "more\n")
    }

    @Test func aBodyWhoseUnicodeCompositionChangedIsAConflict() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, Self.front + "caf\u{00E9}\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        // Another program writes the same word decomposed and the watcher has not said so yet.
        let decomposed = Self.front + "cafe\u{0301}\n"
        try folder.write(defaultDeskNote, decomposed)
        #expect(note.editor.applyTextChange(to: "caf\u{00E9}\ntyped\n"))
        note.flushNow()
        #expect(try bytes(folder, defaultDeskNote) == Data(decomposed.utf8))
        #expect(note.conflict != nil)
    }

    @Test func aNoteTheDeskCreatesGetsARandomIDTheDeskDoesNotShow() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.editor.applyTextChange(to: "idea\n"))
        note.flushNow()
        let created = try text(folder, note.path)
        guard case .valid(let id) = NoteIdentity.state(in: created) else {
            Issue.record("no stable ID in \(created)")
            return
        }
        #expect(UUID(uuidString: id) != nil)
        #expect(created == "---\nid: \(id)\n---\nidea\n")
        #expect(note.text == "idea\n")
    }
}
