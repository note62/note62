import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct NotesTreeTests {
    private func makeSession() async throws -> (VaultSession, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-tree-\(UUID().uuidString)")
        for folder in ["A/B", "Empty"] {
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["A/one.md", "A/B/two.md", "A/photo.png", "root.md"] {
            try Data("x".utf8).write(to: url.appendingPathComponent(file))
        }
        let session = VaultSession(vault: Vault(rootURL: url), workspaceStore: nil, indexLocation: .none)
        await session.reload()
        return (session, url)
    }

    @Test func countsTheFilesDirectlyInAFolder() async throws {
        let (session, url) = try await makeSession()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(session.root.item(at: "A")?.documentCount == 2)
        #expect(session.root.item(at: "Empty")?.documentCount == 0)
    }

    @Test func expandsTheFolderAndTheOnesAboveIt() async throws {
        let (session, url) = try await makeSession()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!session.rows.map(\.id).contains("A/B/two.md"))
        session.expandFolders(through: "A/B")
        #expect(session.expanded == ["A", "A/B"])
        #expect(session.rows.map(\.id).contains("A/B/two.md"))
        #expect(session.selection == nil)
    }

    @Test func expandingNothingKnownChangesNothing() async throws {
        let (session, url) = try await makeSession()
        defer { try? FileManager.default.removeItem(at: url) }
        session.expandFolders(through: "")
        session.expandFolders(through: "Missing")
        session.expandFolders(through: "root.md")
        #expect(session.expanded.isEmpty)
    }

    @Test func newNoteGoesBesideTheMarkedNote() async throws {
        let (session, url) = try await makeSession()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(session.treeNewNoteFolder == "")
        session.open("A/B/two.md")
        #expect(session.treeNewNoteFolder == "A/B")
        session.open("root.md")
        #expect(session.treeNewNoteFolder == "")
    }

    @Test func pickedItemsAreInTheOrderOfTheRows() async throws {
        let (session, url) = try await makeSession()
        defer { try? FileManager.default.removeItem(at: url) }
        session.expandFolders(through: "A")
        let picked = session.pickedInTree(["root.md", "A/one.md", "A/B/two.md", "gone.md"])
        #expect(picked == ["A/one.md", "root.md", "A/B/two.md"])
    }
}
