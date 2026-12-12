import Foundation
import Testing

@testable import SyncKit

@Suite struct FolderReplacementTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func foldersWithoutFilesAreRemovedBottomUp() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("b/c"), withIntermediateDirectories: true)

        #expect(VaultLocalStore.removeFolderWithoutFiles(at: folder))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aFileSavedAfterTheListingIsNeverDeleted() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("b"), withIntermediateDirectories: true)
        let late = folder.appendingPathComponent("b/late.md")

        let removed = VaultLocalStore.removeFolderWithoutFiles(at: folder) {
            try? Data("typed meanwhile".utf8).write(to: late)
        }

        #expect(!removed)
        #expect((try? Data(contentsOf: late)) == Data("typed meanwhile".utf8))
    }

    @Test func aFolderWithAFileIsLeftAlone() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("x.md"))

        #expect(!VaultLocalStore.removeFolderWithoutFiles(at: folder))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("x.md").path))
    }

    @Test func finderJunkDoesNotKeepAFolderFromBeingReplaced() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("b"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("b/._note.md"))

        #expect(VaultLocalStore.removeFolderWithoutFiles(at: folder))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aNoteNextToFinderJunkIsLeftAlone() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("x.md"))

        #expect(!VaultLocalStore.removeFolderWithoutFiles(at: folder))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".DS_Store").path))
    }
}
