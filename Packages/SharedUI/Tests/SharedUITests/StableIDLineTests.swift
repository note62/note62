import EditorKit
import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

/// Lines of the file and the index reach the right line of the editor while it shows a stable ID the file does not
/// have yet (docs/02, "Stable note ID"): without a frontmatter the editor has 3 lines more at the top, with one it has
/// 1 more. A task changed by its line in the file is the same task in the editor, never its neighbour.
@MainActor
@Suite struct StableIDLineTests {
    struct Fixture: CustomTestStringConvertible, Sendable {
        let name: String
        let text: String
        /// The lines the editor adds at the top.
        let shift: Int
        var testDescription: String { name }
    }

    nonisolated static let fixtures = [
        Fixture(name: "no frontmatter", text: "# A\n- [ ] one\n- [ ] two\n", shift: 3),
        Fixture(name: "frontmatter", text: "---\ntitle: A\n---\n# A\n- [ ] one\n- [ ] two\n", shift: 1),
    ]

    /// The 0-based line of `content` in `text`.
    private func line(of content: String, in text: String) throws -> Int {
        try #require(text.components(separatedBy: "\n").firstIndex(of: content))
    }

    /// The range of the 0-based `line` of `text` with its line break, as the editor selects it.
    private func range(ofLine line: Int, in text: String) -> NSRange {
        let text = text as NSString
        var range = text.lineRange(for: NSRange(location: 0, length: 0))
        for _ in 0..<line { range = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0)) }
        return range
    }

    private func openSession(_ fixture: Fixture) async throws -> (VaultSession, TempFolder) {
        let folder = try TempFolder()
        try folder.write("A.md", fixture.text)
        let session = try await makeIndexedSession(folder)
        return (session, folder)
    }

    @Test(arguments: fixtures) func openingAtALineOfTheFileRevealsThatLine(_ fixture: Fixture) async throws {
        let (session, folder) = try await openSession(fixture)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let disk = try line(of: "- [ ] two", in: fixture.text)
        // A search result, a backlink, a task of a view or a notification: a line of the file.
        session.open("A.md", line: .disk(DiskLine(disk)))
        #expect(await eventually { session.openNote?.path == "A.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        #expect(note.editor.editorLine(DiskLine(disk)).value == disk + fixture.shift)
        #expect(buffer.revealed == [range(ofLine: disk + fixture.shift, in: note.editor.text)])
        // The note is open already: the same.
        session.open("A.md", line: .disk(DiskLine(disk)))
        #expect(buffer.revealed.last == range(ofLine: disk + fixture.shift, in: note.editor.text))
        // A line of the editor text (Outline, Inspector) is not moved.
        session.open("A.md", line: .editor(EditorLine(disk)))
        #expect(buffer.revealed.last == range(ofLine: disk, in: note.editor.text))
    }

    @Test(arguments: fixtures) func aTaskChangedByItsLineInTheFileIsTheSameTask(_ fixture: Fixture) async throws {
        let (session, folder) = try await openSession(fixture)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let note = try #require(session.openNote)
        note.editor.attach(FakeBuffer())
        let disk = try line(of: "- [ ] one", in: fixture.text)
        // A view or a preview block toggles "one" by its line in the file.
        #expect(try session.toggleTask(inNote: "A.md", line: .disk(DiskLine(disk)), source: "- [ ] one"))
        let lines = note.editor.text.components(separatedBy: "\n")
        #expect(lines[disk + fixture.shift].hasPrefix("- [x] one done:"))
        #expect(lines.contains("- [ ] two"))
        // A notification sets the date of "two" by its line in the file.
        let two = try line(of: "- [ ] two", in: fixture.text)
        #expect(
            try session.editTask(
                inNote: "A.md", line: .disk(DiskLine(two)), source: "- [ ] two", change: .setText("two later")))
        #expect(note.editor.text.components(separatedBy: "\n")[two + fixture.shift] == "- [ ] two later")
    }

    @Test(arguments: fixtures) func aStaleLineFailsInsteadOfTogglingANeighbour(_ fixture: Fixture) async throws {
        let (session, folder) = try await openSession(fixture)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let note = try #require(session.openNote)
        note.editor.attach(FakeBuffer())
        let before = note.editor.text
        // The editor line of "two" holds "two", but the caller expected "one" there.
        let two = note.editor.editorLine(DiskLine(try line(of: "- [ ] two", in: fixture.text)))
        #expect(!note.editor.toggleTask(atLine: two, expecting: "- [ ] one"))
        #expect(note.editor.text == before)
    }
}
