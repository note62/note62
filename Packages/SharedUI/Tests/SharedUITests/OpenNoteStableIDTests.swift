import EditorKit
import Foundation
import IndexKit
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

/// The stable ID of an open note (docs/02, "Stable note ID"): the editor shows it from the start, not as an
/// edit, so opening, a change from disk and switching notes never write; the first save after an edit carries it.
@MainActor
@Suite struct OpenNoteStableIDTests {
    private func open(_ folder: TempFolder, _ path: String) throws -> (OpenNote, FakeBuffer) {
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: path, text: try vault.readNote(at: path), autosaveDelay: .milliseconds(20),
            maxDelay: .milliseconds(40), assignsStableID: true)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    private func onDisk(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    /// Longer than every timer of the editor: a save would have happened.
    private func waitPastAutosave() async throws { try await Task.sleep(for: .milliseconds(150)) }

    /// The ID the open note took for the case that it has none.
    private func id(_ note: OpenNote) -> String { note.stableID?.id ?? "<none>" }

    /// A header whose dashes became em dashes (#1378) is no frontmatter any more, but a save must not put another one
    /// above it. Opening changes nothing, and nothing repairs it on its own.
    @Test func aDamagedHeaderGetsNoSecondOne() async throws {
        let folder = try TempFolder()
        let damaged = [
            "\u{2014}\ntype: a\nsource: b\nid: c\n\u{2014}\nBody\n", "\u{2014}\nid: c\n\u{2014}\nBody\n",
            "---\nid: c\n\u{2014}\nBody\n", "\u{2014}\nid: c\n---\nBody\n", "\u{2014}-\nid: c\n\u{2013}\nBody\n",
        ]
        for text in damaged {
            try folder.write("A.md", text)
            let (note, buffer) = try open(folder, "A.md")
            #expect(buffer.text == text)
            buffer.type("more\n", in: note)
            note.flushNow()
            #expect(try onDisk(folder, "A.md") == text + "more\n")
            note.close()
        }
    }

    @Test func aHeaderDamagedWhileTheNoteIsOpenIsNotAddedAgain() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "Body\n")
        let (note, buffer) = try open(folder, "A.md")
        buffer.type("one\n", in: note)
        note.flushNow()
        for round in 1...3 {
            buffer.text = buffer.text.replacingOccurrences(of: "---", with: "\u{2014}")
            buffer.type("\(round)\n", in: note)
            note.flushNow()
            #expect(try onDisk(folder, "A.md") == buffer.text)
            #expect(buffer.text.components(separatedBy: "id: ").count == 2, "\(buffer.text)")
        }
    }

    /// A header closed by `...` is whole; the dash further down is text.
    @Test func aHeaderClosedByDotsStillGetsItsID() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid:\n...\nBody\n\u{2014}\n")
        let (note, buffer) = try open(folder, "A.md")
        #expect(buffer.text == "---\nid: \(id(note))\n...\nBody\n\u{2014}\n")
        note.close()
    }

    /// A rule of dashes that opens a text is not a header.
    @Test func aTextThatOnlyStartsWithDashesStillGetsItsID() async throws {
        let folder = try TempFolder()
        for text in ["\u{2014} said nobody\nBody\n", "\u{2014}\nBody\n\u{2014}\n", "- id: c\n- two\n"] {
            try folder.write("A.md", text)
            let (note, buffer) = try open(folder, "A.md")
            #expect(buffer.text == "---\nid: \(id(note))\n---\n" + text)
            note.close()
        }
    }

    @Test func openingShowsTheIDAndWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try open(folder, "A.md")
        #expect(buffer.text == "---\nid: \(id(note))\n---\n# A\n")
        #expect(note.text == buffer.text)
        #expect(!note.isDirty)
        #expect(note.status == .saved)
        note.flushNow()
        try await waitPastAutosave()
        note.close()
        #expect(try onDisk(folder, "A.md") == "# A\n")
    }

    @Test func theFirstSaveAfterAnEditWritesIt() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\ntitle: A\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        buffer.type("more", in: note)
        #expect(await eventually { note.status == .saved })
        let disk = try onDisk(folder, "A.md")
        #expect(disk == "---\nid: \(id(note))\ntitle: A\n---\nBody\nmore\n")
        #expect(UUID(uuidString: id(note)) != nil)
        // The echo of the write is no change.
        #expect(!note.diskDidChange(disk))
        #expect(!note.isDirty)
    }

    @Test func anEmptyIDIsFilledOnlyWithAnEdit() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\nid:\n---\nBody\n")
        let (note, buffer) = try open(folder, "A.md")
        #expect(buffer.text == "---\nid: \(id(note))\n---\nBody\n")
        try await waitPastAutosave()
        #expect(try onDisk(folder, "A.md") == "---\nid:\n---\nBody\n")
        buffer.type("!", in: note)
        note.flushNow()
        #expect(try onDisk(folder, "A.md") == "---\nid: \(id(note))\n---\nBody\n!\n")
    }

    @Test func anIDThatIsNoUUIDSurvivesAnEditAndASaveByteForByte() async throws {
        let folder = try TempFolder()
        for value in ["42", "meeting-notes # mine", "3F2B8C1E-4D5A-4E6F-8A9B-0C1D2E3F4A5B", "[a, b]", "\"Plan: 7\""] {
            let text = "---\ntitle: A\nid: \(value)\n---\nBody\n"
            try folder.write("A.md", text)
            let (note, buffer) = try open(folder, "A.md")
            #expect(buffer.text == text)
            buffer.type("!", in: note)
            note.flushNow()
            #expect(try onDisk(folder, "A.md") == text + "!\n", "\(value)")
            note.close()
        }
    }

    @Test func twoNotesWithTheSameIDStayAsTheyAreAfterEdits() async throws {
        let folder = try TempFolder()
        let text = "---\nid: shared\n---\nBody\n"
        try folder.write("a.md", text)
        try folder.write("b.md", text)
        for path in ["b.md", "a.md"] {
            let (note, buffer) = try open(folder, path)
            buffer.type("!", in: note)
            note.flushNow()
            note.close()
        }
        #expect(try onDisk(folder, "a.md") == text + "!\n")
        #expect(try onDisk(folder, "b.md") == text + "!\n")
    }

    @Test func aChangeFromDiskIsShownWithTheIDAndWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (note, buffer) = try open(folder, "A.md")
        try folder.write("A.md", "# A changed\n")
        _ = note.diskDidChange("# A changed\n")
        #expect(buffer.text == "---\nid: \(id(note))\n---\n# A changed\n")
        #expect(!note.isDirty)
        try await waitPastAutosave()
        note.close()
        #expect(try onDisk(folder, "A.md") == "# A changed\n")
    }

    @Test func switchingNotesWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let (first, _) = try open(folder, "A.md")
        try await waitPastAutosave()
        first.close()
        let (second, buffer) = try open(folder, "B.md")
        #expect(buffer.text.contains(id(second)))
        #expect(id(first) != id(second))
        try await waitPastAutosave()
        second.close()
        #expect(try onDisk(folder, "A.md") == "# A\n")
        #expect(try onDisk(folder, "B.md") == "# B\n")
    }

    @Test func aDiagramSourceGetsNoID() throws {
        let folder = try TempFolder()
        try folder.write("flow.mermaid", "graph TD\n")
        let (_, buffer) = try open(folder, "flow.mermaid")
        #expect(buffer.text == "graph TD\n")
    }
}

/// A header that lost a `---` line gets no second one, however often the note is saved, and keeps its ID.
extension OpenNoteStableIDTests {
    @Test func aHeaderThatLostAFenceStaysAsItIsAndKeepsItsID() async throws {
        let folder = try TempFolder()
        let whole = "---\ntype: a\nid: c\n---\nBody\n"
        for broken in ["---\ntype: a\nid: c\nBody\n", "type: a\nid: c\n---\nBody\n"] {
            try folder.write("A.md", whole)
            let vault = try Vault.open(at: folder.url)
            let note = OpenNote(
                vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"),
                autosaveDelay: .milliseconds(20), maxDelay: .milliseconds(40), assignsStableID: true)
            defer { note.close() }
            let buffer = FakeBuffer()
            note.editor.attach(buffer)
            buffer.text = broken
            for round in 1...3 {
                buffer.type("\(round)\n", in: note)
                note.flushNow()
                let saved = try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8)
                #expect(saved == buffer.text)
                #expect(buffer.text.components(separatedBy: "id: ").count == 2, "\(buffer.text)")
                #expect(buffer.text.hasPrefix(broken))
            }
            // The line comes back: the note has the ID it had.
            buffer.text = whole
            buffer.type("end\n", in: note)
            note.flushNow()
            let saved = try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8)
            #expect(saved == whole + "end\n")
            #expect(note.stableID?.id == "c")
        }
    }
}
