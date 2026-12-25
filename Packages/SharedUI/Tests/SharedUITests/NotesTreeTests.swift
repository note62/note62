import Testing

@testable import SharedUI

@MainActor
@Suite struct NotesTreeTests {
    private func makeFolder() throws -> TempFolder {
        let folder = try TempFolder()
        for file in ["A/one.md", "A/B/two.md", "A/photo.png", "Empty/.keep", "root.md"] { try folder.write(file) }
        return folder
    }

    @Test func countsTheFilesDirectlyInAFolder() async throws {
        let folder = try makeFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.root.item(at: "A")?.documentCount == 2)
        #expect(session.root.item(at: "Empty")?.documentCount == 0)
    }

    @Test func expandsTheFolderAndTheOnesAboveIt() async throws {
        let folder = try makeFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(!session.rows.map(\.id).contains("A/B/two.md"))
        session.expandFolders(through: "A/B")
        #expect(session.expanded == ["A", "A/B"])
        #expect(session.rows.map(\.id).contains("A/B/two.md"))
        #expect(session.selection == nil)
    }

    @Test func expandingNothingKnownChangesNothing() async throws {
        let folder = try makeFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.expandFolders(through: "")
        session.expandFolders(through: "Missing")
        session.expandFolders(through: "root.md")
        #expect(session.expanded.isEmpty)
    }

    @Test func newNoteGoesBesideTheMarkedNote() async throws {
        let folder = try makeFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.treeNewNoteFolder == "")
        session.open("A/B/two.md")
        #expect(session.treeNewNoteFolder == "A/B")
        session.open("root.md")
        #expect(session.treeNewNoteFolder == "")
    }

    @Test func theFolderOfTheMarkedNoteOpensAgain() async throws {
        let folder = try makeFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.open("A/B/two.md")
        #expect(session.expanded.isEmpty)
        session.expandFolderOfMarkedNote()
        #expect(session.expanded == ["A", "A/B"])
        session.toggle("A")
        session.expandFolderOfMarkedNote()
        #expect(session.expanded == ["A", "A/B"])
    }

    @Test func pickedItemsAreInTheOrderOfTheRows() async throws {
        let folder = try makeFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.expandFolders(through: "A")
        let picked = session.pickedInTree(["root.md", "A/one.md", "A/B/two.md", "gone.md"])
        #expect(picked == ["A/one.md", "root.md", "A/B/two.md"])
    }
}
