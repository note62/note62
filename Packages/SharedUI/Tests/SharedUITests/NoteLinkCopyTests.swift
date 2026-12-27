import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Copy Link (docs/09, #1030): the link carries the `id` of the note; a note without one gets a random UUID written
/// into that one note first, through the save path of the note, keeping the rest of the file byte for byte.
@MainActor
@Suite struct NoteLinkCopyTests {
    private func session(_ folder: TempFolder, autosave: Duration = .milliseconds(60)) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            autosaveDelay: autosave, dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    private func bytes(_ folder: TempFolder, _ path: String) throws -> Data {
        try Data(contentsOf: folder.url.appendingPathComponent(path))
    }

    private func put(_ folder: TempFolder, _ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.url.appendingPathComponent(path))
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        // Decoded by hand: Foundation drops the BOM, which the test checks.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: try bytes(folder, path), as: UTF8.self)
    }

    private func noteID(_ result: Result<NoteLink, NoteLinkCopyFailure>) -> String? {
        guard case .success(let link) = result else { return nil }
        return link.noteID
    }

    @Test func aNoteWithAnIDGivesItsLinkAndIsNotWritten() async throws {
        let folder = try TempFolder()
        try put(folder, "Plan.md", "---\nid: plan 1\n---\n# Plan\n")
        let before = try bytes(folder, "Plan.md")
        let session = try await session(folder)
        defer { session.stop() }
        let result = await session.linkForCopy("Plan.md")
        guard case .success(let link) = result else {
            Issue.record("no link: \(result)")
            return
        }
        #expect(link.urlString == "note62://open?vault=\(session.vault.id.uuidString.lowercased())&note=plan%201")
        #expect(try bytes(folder, "Plan.md") == before)
    }

    @Test func aClosedNoteWithoutAnIDGetsOneAndNothingElseChanges() async throws {
        let folder = try TempFolder()
        let plain = "\u{FEFF}# Plan\r\nBody\r\n"
        let withFrontmatter = "\u{FEFF}---\r\ntitle: Plan\r\n---\r\nBody\r\n"
        try put(folder, "Plain.md", plain)
        try put(folder, "Titled.md", withFrontmatter)
        try put(folder, "Other.md", "# Other\n")
        let other = try bytes(folder, "Other.md")
        let session = try await session(folder)
        defer { session.stop() }

        let first = try #require(noteID(await session.linkForCopy("Plain.md")))
        #expect(UUID(uuidString: first) != nil)
        let plainNow = try text(folder, "Plain.md")
        #expect(plainNow.hasPrefix("\u{FEFF}---\r\n"))
        #expect(plainNow.replacingOccurrences(of: "---\r\nid: \(first)\r\n---\r\n", with: "") == plain)

        let second = try #require(noteID(await session.linkForCopy("Titled.md")))
        #expect(second != first)
        let titledNow = try text(folder, "Titled.md")
        #expect(titledNow.replacingOccurrences(of: "id: \(second)\r\n", with: "") == withFrontmatter)

        // Copying again gives the same link and writes nothing.
        #expect(noteID(await session.linkForCopy("Plain.md")) == first)
        #expect(try text(folder, "Plain.md") == plainNow)
        #expect(try bytes(folder, "Other.md") == other)
    }

    @Test func theOpenNoteWritesTheIDItShowsAndStaysSaved() async throws {
        let folder = try TempFolder()
        try put(folder, "A.md", "# A\n")
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let note = try #require(session.openNote)
        let shown = try #require(note.stableID?.id)

        #expect(noteID(await session.linkForCopy("A.md")) == shown)
        #expect(try text(folder, "A.md") == "---\nid: \(shown)\n---\n# A\n")
        #expect(note.text == "---\nid: \(shown)\n---\n# A\n")
        #expect(!note.isDirty)
        #expect(note.status == .saved)
    }

    @Test func unsavedTextOfTheOpenNoteIsSavedWithTheID() async throws {
        let folder = try TempFolder()
        try put(folder, "A.md", "# A\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .seconds(30),
            maxDelay: .seconds(60), assignsStableID: true)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("more", in: note)
        #expect(note.isDirty)

        let id = try #require(try? note.savedStableID().get())
        #expect(try text(folder, "A.md") == "---\nid: \(id)\n---\n# A\nmore\n")
        #expect(!note.isDirty)
        note.close()
    }

    /// A damaged header (#1378) takes no ID: nothing is written and no ID is handed out, closed or open.
    @Test func aDamagedHeaderGivesNoLinkAndIsNotWritten() async throws {
        let folder = try TempFolder()
        let damaged = "\u{2014}\nid: c\n\u{2014}\nBody\n"
        try put(folder, "Closed.md", damaged)
        try put(folder, "Open.md", damaged)
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Open.md")
        for path in ["Closed.md", "Open.md"] {
            #expect(await session.linkForCopy(path) == .failure(.noUsableID), "\(path)")
            #expect(try text(folder, path) == damaged, "\(path)")
        }
    }

    @Test func anIDThatCannotBeReadIsReportedAndNothingIsWritten() async throws {
        let folder = try TempFolder()
        try put(folder, "List.md", "---\nid:\n  - a\n  - b\n---\nBody\n")
        try put(folder, "Twice.md", "---\nid: a\nid: b\n---\nBody\n")
        let before = try bytes(folder, "List.md")
        let twice = try bytes(folder, "Twice.md")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(await session.linkForCopy("List.md") == .failure(.noUsableID))
        #expect(await session.linkForCopy("Twice.md") == .failure(.noUsableID))
        #expect(try bytes(folder, "List.md") == before)
        #expect(try bytes(folder, "Twice.md") == twice)
    }

    @Test func onlyNotesThatAreNotLockedHaveALink() async throws {
        let folder = try TempFolder()
        try put(folder, "A.md", "# A\n")
        try put(folder, "Secret.md.n62lock", "locked bytes")
        try put(folder, "data.csv", "a,b\n")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.canCopyLink("A.md"))
        #expect(session.canCopyLink("Work/B.MD"))
        #expect(!session.canCopyLink("Secret.md.n62lock"))
        #expect(!session.canCopyLink("data.csv"))
        #expect(await session.linkForCopy("Secret.md.n62lock") == .failure(.notANote))
        #expect(await session.linkForCopy("data.csv") == .failure(.notANote))
        #expect(try text(folder, "data.csv") == "a,b\n")
    }

    @Test func trailingBlankLinesOfAClosedNoteAreKept() async throws {
        let folder = try TempFolder()
        try put(folder, "Plan.md", "# Plan\n\n\n")
        try put(folder, "Titled.md", "\u{FEFF}---\r\ntitle: T\r\n---\r\nBody\r\n\r\n\r\n")
        let session = try await session(folder)
        defer { session.stop() }

        let plan = try #require(noteID(await session.linkForCopy("Plan.md")))
        #expect(try text(folder, "Plan.md") == "---\nid: \(plan)\n---\n# Plan\n\n\n")
        let titled = try #require(noteID(await session.linkForCopy("Titled.md")))
        #expect(try text(folder, "Titled.md") == "\u{FEFF}---\r\nid: \(titled)\r\ntitle: T\r\n---\r\nBody\r\n\r\n\r\n")
    }

    @Test func anEditInAnotherWindowIsSavedBeforeTheIDIsTaken() async throws {
        let folder = try TempFolder()
        try put(folder, "A.md", "---\nid: old\n---\n# A\n")
        let first = try await session(folder)
        let second = try await session(folder, autosave: .seconds(30))
        defer {
            first.stop()
            second.stop()
        }
        second.open("A.md")
        #expect(await eventually { second.openNote?.path == "A.md" })
        let note = try #require(second.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text = "---\nid: new\n---\n# A\nmore\n"
        note.editor.userDidEdit()
        #expect(note.isDirty)

        #expect(noteID(await first.linkForCopy("A.md")) == "new")
        #expect(try text(folder, "A.md") == "---\nid: new\n---\n# A\nmore\n")
        #expect(!note.isDirty)
    }

    @Test func theNoteOpenInBothWindowsGivesTheIDTheOtherWindowSaved() async throws {
        let folder = try TempFolder()
        try put(folder, "A.md", "---\nid: old\n---\n# A\n")
        let first = try await session(folder)
        let second = try await session(folder, autosave: .seconds(30))
        defer {
            first.stop()
            second.stop()
        }
        first.open("A.md")
        #expect(await eventually { first.openNote?.path == "A.md" })
        second.open("A.md")
        #expect(await eventually { second.openNote?.path == "A.md" })
        let note = try #require(second.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text = "---\nid: new\n---\n# A\n"
        note.editor.userDidEdit()

        #expect(noteID(await first.linkForCopy("A.md")) == "new")
        #expect(try text(folder, "A.md") == "---\nid: new\n---\n# A\n")
    }

    @Test func aConflictInAnotherWindowGivesNoLink() async throws {
        let folder = try TempFolder()
        try put(folder, "A.md", "---\nid: a\n---\n# A\n")
        let first = try await session(folder)
        let second = try await session(folder, autosave: .seconds(30))
        defer {
            first.stop()
            second.stop()
        }
        second.open("A.md")
        #expect(await eventually { second.openNote?.path == "A.md" })
        let note = try #require(second.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text = "---\nid: a\n---\n# A\nmine\n"
        note.editor.userDidEdit()
        try put(folder, "A.md", "---\nid: a\n---\n# A\ntheirs\n")
        #expect(await eventually { note.editor.conflict != nil })

        #expect(await first.linkForCopy("A.md") == .failure(.notSaved))
        #expect(try text(folder, "A.md") == "---\nid: a\n---\n# A\ntheirs\n")
    }

    @Test func aMissingNoteIsAnError() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        guard case .failure(.failed) = await session.linkForCopy("Gone.md") else {
            Issue.record("a missing note gave no error")
            return
        }
    }
}
