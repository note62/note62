import EditorKit
import Foundation
import IndexKit
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

/// Every way the app creates a note gives it a new stable ID at once (docs/02, "New notes"): a new note, a note from a
/// template (never the ID of the template), the daily note, a capture, a note a task line creates, a Markdown file
/// copied in. The vault is generated with thousands of notes, which no creation touches.
@MainActor
@Suite struct NewNoteStableIDTests {
    private static let templateID = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"
    private static let generated = 2_000

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func id(_ folder: TempFolder, _ path: String) throws -> UUID? {
        guard case .valid(let id) = NoteIdentity.state(in: try text(folder, path)) else { return nil }
        return id
    }

    private func generatedVault() async throws -> TempFolder {
        let folder = try TempFolder()
        try await folder.writeMany(Self.generated, path: { "Generated/Note \($0).md" }, text: "# Note\n")
        try folder.write(
            "Templates/Meeting.md",
            "---\nnote62-id: \(Self.templateID)\ntags: [meeting]\n---\n# {{title}}\n{{cursor}}\n")
        try folder.write(".note62/settings.json", #"{"dailyTemplate": "Meeting"}"#)
        return folder
    }

    @Test func everyCreationPathGivesTheNewNoteItsOwnID() async throws {
        let folder = try await generatedVault()
        let session = try await makeSession(folder)
        defer { session.stop() }
        var created: [String] = []
        created.append(try #require(await session.createNote(named: "Plain", text: "# Plain\n")))
        created.append(try #require(await session.createNote(fromTemplate: "Templates/Meeting.md", named: "Sync")))
        created.append(try #require(await session.openDailyNote(reveal: false)))
        created.append(try await session.captureToInbox("Idea\nmore", fallbackTitle: "Capture").path)
        created.append(try await session.captureTask("call the bank"))
        let outside = try TempFolder()
        try outside.write("Dropped.md", "---\nnote62-id: \(Self.templateID)\n---\nDropped\n")
        created += session.importFiles([outside.url.appendingPathComponent("Dropped.md")], intoFolder: "")
        #expect(created.count == 6)
        var ids = Set<UUID>()
        for path in created {
            let id = try #require(try id(folder, path), "\(path) has no stable ID")
            ids.insert(id)
        }
        // All different, and none took the ID of the template or of the file copied in.
        #expect(ids.count == created.count)
        #expect(!ids.contains(try #require(UUID(uuidString: Self.templateID))))
        // The generated notes are not touched.
        #expect(try text(folder, "Generated/Note 0.md") == "# Note\n")
        #expect(try text(folder, "Generated/Note \(Self.generated - 1).md") == "# Note\n")
    }

    @Test func theDeskNeitherShowsNorAssignsTheIDButANoteItCreatesGetsOne() async throws {
        let folder = try TempFolder()
        try folder.write("Areas/Ideas.md", "ideas\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        // A new note: its first save creates it with a random ID, which the desk does not show and keeps.
        let note = try await session.openCaptureDeskNote()
        #expect(note.text.isEmpty)
        #expect(note.editor.applyTextChange(to: "first\n"))
        note.flushNow()
        let created = try #require(try id(folder, note.path))
        #expect(created != StableNoteID.derived(path: note.path))
        #expect(note.text == "first\n")
        #expect(note.editor.applyTextChange(to: "first\nsecond\n"))
        note.flushNow()
        #expect(
            try text(folder, note.path) == "---\nnote62-id: \(created.uuidString.lowercased())\n---\nfirst\nsecond\n")
        // A note that is there without an ID gets none from the desk.
        #expect(session.setQuickNote("Areas/Ideas.md"))
        let ideas = try await session.openCaptureDeskNote()
        #expect(ideas.text == "ideas\n")
        #expect(ideas.editor.applyTextChange(to: "ideas\nmore\n"))
        ideas.flushNow()
        #expect(try text(folder, "Areas/Ideas.md") == "ideas\nmore\n")
    }

    @Test func theEmptyNoteOfTheDeskOpenedInTheWindowGetsAnID() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        // Nothing typed: the desk writes nothing, the window makes the note.
        let path = try #require(model.finishForOpening())
        #expect(!folder.exists(path))
        await session.openAfterRefresh(path)
        #expect(try id(folder, path) != nil)
        #expect(try text(folder, path).hasSuffix("\n---\n"))
    }

    @Test func theCaretLineOfATemplateMovesPastTheIDTheNoteGets() async throws {
        let folder = try TempFolder()
        try folder.write("Templates/T.md", "# {{title}}\n\n{{cursor}}\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let path = try #require(await session.createNote(fromTemplate: "Templates/T.md", named: "N"))
        let written = try text(folder, path)
        #expect(written.hasPrefix("---\nnote62-id: "))
        #expect(written.hasSuffix("---\n# N\n"))
        // The cursor line of the template (2) is line 5 of the file: three lines of the frontmatter come before it.
        #expect(session.pendingReveal?.line == .disk(DiskLine(5)))
    }

    @Test func theLineAfterTheIDOfANewNoteIsCounted() {
        let id = UUID()
        #expect(StableNoteID.line(1, inNewNote: "# A\nB\n", id: id) == 4)
        #expect(StableNoteID.line(0, inNewNote: "---\ntitle: A\n---\nB\n", id: id) == 0)
        #expect(StableNoteID.line(3, inNewNote: "---\ntitle: A\n---\nB\n", id: id) == 4)
        #expect(StableNoteID.line(3, inNewNote: "---\nnote62-id: \(Self.templateID)\n---\nB\n", id: id) == 3)
    }
}
