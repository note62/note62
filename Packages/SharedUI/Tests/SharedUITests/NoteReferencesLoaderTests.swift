import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct NoteReferencesLoaderTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write(
            "Inbox.md", "# Inbox\n\n[[Garden]] [[Nowhere]] [site](https://example.com)\n\n## Later\n")
        try folder.write("Garden.md", "# Garden\n\n[[Inbox]]\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        return try await makeIndexedSession(folder)
    }

    private func open(_ path: String, in session: VaultSession) async throws -> OpenNote {
        session.open(path)
        #expect(await eventually { session.openNote?.path == path })
        return try #require(session.openNote)
    }

    @Test func readsTheSectionsOfTheOpenNote() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await open("Inbox.md", in: session)
        let found = await NoteReferencesReader().read(session)
        #expect(found?.notes.map(\.title) == ["Garden", "Nowhere"])
        #expect(found?.notes.map(\.isBroken) == [false, true])
        #expect(found?.web.map(\.domain) == ["example.com"])
        #expect(await session.backlinks(for: "Inbox.md").linked.map(\.path) == ["Garden.md"])
        #expect(session.backlinksNotice(for: "Inbox.md", loaded: true) == nil)
    }

    @Test func followsTheTextThatIsNotSaved() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let note = try await open("Inbox.md", in: session)
        let reader = NoteReferencesReader()
        _ = await reader.read(session)
        let before = NoteReferencesReader.Key(session)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text = "[[Typed]]\n"
        note.editor.userDidEdit()
        #expect(await eventually { note.text == "[[Typed]]\n" })
        #expect(NoteReferencesReader.Key(session) != before)
        #expect(await reader.read(session)?.notes.map(\.title) == ["Typed"])
    }

    @Test func aLockedNoteHasNoLinksAndNoOutline() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.note == .locked(path: "Secret.md.n62lock") })
        #expect(await NoteReferencesReader().read(session) == NoteReferences())
        let text = session.openNote?.text ?? ""
        #expect(OutlineModel.items(in: text).isEmpty)
        #expect(await session.backlinks(for: "Secret.md.n62lock").linked.isEmpty)
        #expect(session.backlinksNotice(for: "Secret.md.n62lock", loaded: true) == .lockedNote)
    }

    @Test func aNoteClosedWhileItIsReadChangesNothing() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await open("Inbox.md", in: session)
        let found = await NoteReferencesReader().read(session) { _, _ in
            session.closeOpenNote()
            return NoteReferences(web: [])
        }
        #expect(found == nil)
    }

    @Test func aTapOnAHeadingShowsItInTheEditor() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let note = try await open("Inbox.md", in: session)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.load(note.text)
        let heading = try #require(OutlineModel.items(in: note.text).last)
        var scrolled: [Double] = []
        revealInNote(line: EditorLine(heading.line), session: session, mode: .editor) { scrolled.append($0) }
        let range = try #require(buffer.revealed.last)
        #expect((buffer.text as NSString).substring(with: range).hasPrefix("## Later"))
        #expect(scrolled.isEmpty)
    }

    @Test func aTapOnAHeadingScrollsThePreview() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let note = try await open("Inbox.md", in: session)
        let heading = try #require(OutlineModel.items(in: note.text).last)
        for mode in [ViewMode.preview, .split] {
            var scrolled: [Double] = []
            revealInNote(line: EditorLine(heading.line), session: session, mode: mode) { scrolled.append($0) }
            #expect(scrolled == [Double(heading.line)])
        }
    }
}
