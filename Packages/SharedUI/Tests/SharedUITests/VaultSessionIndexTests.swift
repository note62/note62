import EditorKit
import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct VaultSessionIndexTests {
    private func folderWithNotes() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n")
        try folder.write("Garden.md", "---\ntitle: Zahrada plán\naliases: [Sad, Zelenina]\n---\n# Garden\n")
        try folder.write("Sub/Deep.md", "# Deep\n")
        return folder
    }

    @Test func indexIsBuiltInTheBackground() async throws {
        let folder = try folderWithNotes()
        let vault = try Vault.open(at: folder.url)
        let location = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(vault: vault, indexLocation: .directory(location))
        #expect(session.indexState == .disabled)
        await session.start()
        defer { session.stop() }
        // start() returns after the tree scan; the index follows.
        await session.waitForIndex()
        #expect(session.indexState == .ready)
        #expect(session.indexRevision > 0)
        let notes = try await #require(session.index).notes()
        #expect(notes.count == 3)
    }

    @Test func quickOpenListsNotesAndNoAttachments() async throws {
        let folder = try folderWithNotes()
        try folder.write("attachments/photo.png", "png")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let paths = await session.quickOpenCandidates().map(\.path)
        #expect(Set(paths) == ["Inbox.md", "Garden.md", "Sub/Deep.md"])
    }

    @Test func withoutALocationThereIsNoIndex() async throws {
        let folder = try folderWithNotes()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.index == nil)
        #expect(session.indexState == .disabled)
    }

    @Test func candidatesCarryIndexTitlesAndAliases() async throws {
        let folder = try folderWithNotes()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let candidates = await session.quickOpenCandidates()
        #expect(Set(candidates.map(\.path)) == ["Inbox.md", "Garden.md", "Sub/Deep.md"])
        let garden = try #require(candidates.first { $0.path == "Garden.md" })
        #expect(garden.title == "Zahrada plán")
        #expect(garden.aliases == ["Sad", "Zelenina"])
        // The model finds the note by an alias and by the title without diacritics.
        let model = QuickOpenModel(candidates: candidates)
        model.query = "zelen"
        #expect(model.results.map(\.path) == ["Garden.md"])
        model.query = "zahrada plan"
        #expect(model.results.map(\.path) == ["Garden.md"])
    }

    @Test func candidatesWorkWithoutAnIndex() async throws {
        let folder = try folderWithNotes()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let candidates = await session.quickOpenCandidates()
        #expect(candidates.map(\.title).sorted() == ["Deep", "Garden", "Inbox"])
    }

    @Test func newFilesAppearInQuickOpenAfterTheWatcher() async throws {
        let folder = try folderWithNotes()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let before = session.indexRevision
        try folder.write("Fresh.md", "# A fresh note\n")
        #expect(await eventually { session.root.item(at: "Fresh.md") != nil })
        #expect(await eventually { session.indexRevision > before })
        let candidates = await session.quickOpenCandidates()
        #expect(candidates.first { $0.path == "Fresh.md" }?.title == "A fresh note")
    }

    @Test func aliasesAreReadFromTheFrontmatter() {
        #expect(VaultSession.aliases(inFrontmatter: "{\"aliases\":[\"A\",\"\",\"B\"]}") == ["A", "B"])
        #expect(VaultSession.aliases(inFrontmatter: "{\"alias\":\"One\"}") == ["One"])
        #expect(VaultSession.aliases(inFrontmatter: "{\"tags\":[\"x\"]}").isEmpty)
        #expect(VaultSession.aliases(inFrontmatter: nil).isEmpty)
        #expect(VaultSession.aliases(inFrontmatter: "not json").isEmpty)
    }

    @Test func openedNotesAreRememberedNewestFirst() async throws {
        let folder = try folderWithNotes()
        let store = MemoryRecentsStore()
        let session = try await makeIndexedSession(folder, recents: store)
        defer { session.stop() }
        session.open("Inbox.md")
        session.open("Garden.md")
        session.open("Inbox.md")
        #expect(session.recentPaths == ["Inbox.md", "Garden.md"])
        #expect(store.stored[session.vault.id] == ["Inbox.md", "Garden.md"])
        // A new session of the vault starts with them.
        let again = VaultSession(vault: session.vault, recentsStore: store)
        #expect(again.recentPaths == ["Inbox.md", "Garden.md"])
    }

    @Test func openingAnUnknownPathDoesNothing() async throws {
        let folder = try folderWithNotes()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.open("Nope.md")
        session.open("Sub")
        #expect(session.selection == nil)
        #expect(session.recentPaths.isEmpty)
    }

    @Test func createNoteWritesAndOpensIt() async throws {
        let folder = try folderWithNotes()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let path = await session.createNote(named: "Fresh idea", text: "# Fresh idea\n")
        #expect(path == "Fresh idea.md")
        #expect(folder.exists("Fresh idea.md"))
        #expect(session.root.item(at: "Fresh idea.md") != nil)
        #expect(session.selection == "Fresh idea.md")
        #expect(await eventually { session.openNote?.path == "Fresh idea.md" })
        // The name is taken: a number is added, nothing is overwritten.
        let second = await session.createNote(named: "Fresh idea", text: "# Second\n")
        #expect(second == "Fresh idea 2.md")
        #expect(
            try withoutNewID(String(contentsOf: folder.url.appendingPathComponent("Fresh idea.md"), encoding: .utf8))
                == "# Fresh idea\n")
        // In a folder.
        let nested = await session.createNote(named: "Deeper", in: "Sub")
        #expect(nested == "Sub/Deeper.md")
    }

    @Test func createNoteCleansTheName() async throws {
        let folder = try folderWithNotes()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(VaultSession.fileName(forTitle: " a/b:c#d[e]|f ") == "abcdef")
        #expect(VaultSession.fileName(forTitle: "..hidden") == "hidden")
        #expect(VaultSession.fileName(forTitle: "///") == "")
        let none = await session.createNote(named: "///")
        #expect(none == nil)
        let ok = await session.createNote(named: "Plán: A/B")
        #expect(ok == "Plán AB.md")
    }

    @Test func openingWithALineRevealsItInTheEditor() async throws {
        let folder = try folderWithNotes()
        try folder.write("Long.md", "one\ntwo\nthree\nfour\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.open("Long.md", line: .disk(DiskLine(2)))
        #expect(await eventually { session.openNote?.path == "Long.md" })
        let buffer = RecordingBuffer()
        try #require(session.openNote).editor.attach(buffer)
        // Lines of the file: the editor shows the stable ID above them.
        let frontmatter = newIDFrontmatterLength
        #expect(buffer.revealed == [NSRange(location: frontmatter + 8, length: 6)])
        // The note is already open: the line is shown at once.
        session.open("Long.md", line: .disk(DiskLine(0)))
        #expect(buffer.revealed.last == NSRange(location: frontmatter, length: 4))
    }

    /// Duplicates are left alone (docs/02): a note whose ID another note has too keeps it when it is opened, edited and
    /// saved, and the lookup by the ID gives the note whose path sorts first.
    @Test func aDuplicateIDIsLeftAloneAndTheFirstPathWins() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "---\nid: shared\n---\nA\n")
        try folder.write("b.md", "---\nid: shared\n---\nB\n")
        let vault = try Vault.open(at: folder.url)
        let location = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(vault: vault, indexLocation: .directory(location))
        await session.start()
        defer { session.stop() }
        session.open("b.md")
        #expect(await eventually { session.openNote?.path == "b.md" })
        let note = try #require(session.openNote)
        await session.waitForIndex()
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("!", in: note)
        note.flushNow()
        #expect(try folder.readText("b.md") == "---\nid: shared\n---\nB\n!\n")
        #expect(try folder.readText("a.md") == "---\nid: shared\n---\nA\n")
        let index = try #require(session.index)
        #expect(try await index.note(stableID: "shared")?.path == "a.md")
    }
}
