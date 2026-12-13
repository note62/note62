import Foundation
import Testing

@testable import VaultKit

/// The assertions hold on file systems with and without case sensitivity.
struct VaultSupportFolderTests {
    private let vault = UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789")!

    @Test func theNameIsLowercase() {
        #expect(VaultSupportFolder.name(for: vault) == "abcdef01-2345-6789-abcd-ef0123456789")
        let root = VaultSupportFolder.root(
            applicationSupport: URL(fileURLWithPath: "/nonexistent-support"), vaultID: vault)
        #expect(root.path == "/nonexistent-support/Note62/abcdef01-2345-6789-abcd-ef0123456789")
    }

    @Test func aFolderOfTheOldNameKeepsItsData() throws {
        let folder = try TempFolder("support")
        defer { folder.cleanup() }
        try folder.write("Note62/\(vault.uuidString)/history/index.json", "data\n")
        let root = VaultSupportFolder.root(applicationSupport: folder.url, vaultID: vault)
        let file = root.appendingPathComponent("history/index.json")
        #expect(try String(contentsOf: file, encoding: .utf8) == "data\n")
    }

    @Test func aFolderOfTheNewNameIsLeftAlone() throws {
        let folder = try TempFolder("support")
        defer { folder.cleanup() }
        try folder.write("Note62/\(VaultSupportFolder.name(for: vault))/sync/state.json", "new\n")
        let root = VaultSupportFolder.root(applicationSupport: folder.url, vaultID: vault)
        #expect(try String(contentsOf: root.appendingPathComponent("sync/state.json"), encoding: .utf8) == "new\n")
    }

    @Test func nothingIsCreatedWhenThereIsNoFolder() throws {
        let folder = try TempFolder("support")
        defer { folder.cleanup() }
        _ = VaultSupportFolder.root(applicationSupport: folder.url, vaultID: vault)
        #expect(!FileManager.default.fileExists(atPath: folder.path("Note62")))
    }
}

/// The merge of two folders with different names, so that it runs the same on every file system.
struct VaultSupportFolderMergeTests {
    private func read(_ folder: TempFolder, _ relative: String) -> String? {
        try? String(contentsOfFile: folder.path(relative), encoding: .utf8)
    }

    @Test func missingItemsMoveAndNothingIsOverwritten() throws {
        let folder = try TempFolder("merge")
        defer { folder.cleanup() }
        try folder.write("old/agent-history.noindex/1.json", "conversation\n")
        try folder.write("old/index/index.sqlite", "old index\n")
        try folder.write("old/history/index.json", "old history\n")
        try folder.write("old/history/extra.json", "extra\n")
        try folder.write("new/index/index.sqlite", "new index\n")
        try folder.write("new/history/index.json", "new history\n")
        VaultSupportFolder.merge(
            folder.url.appendingPathComponent("old"), into: folder.url.appendingPathComponent("new"))
        #expect(read(folder, "new/agent-history.noindex/1.json") == "conversation\n")
        #expect(read(folder, "new/history/extra.json") == "extra\n")
        #expect(read(folder, "new/index/index.sqlite") == "new index\n")
        #expect(read(folder, "new/history/index.json") == "new history\n")
        // The colliding files stay in the old folder, which is therefore not removed.
        #expect(read(folder, "old/index/index.sqlite") == "old index\n")
        #expect(read(folder, "old/history/index.json") == "old history\n")
    }

    @Test func anEmptiedOldFolderIsRemoved() throws {
        let folder = try TempFolder("merge")
        defer { folder.cleanup() }
        try folder.write("old/agent-history.noindex/1.json", "conversation\n")
        try folder.write("new/sync/state.json", "state\n")
        VaultSupportFolder.merge(
            folder.url.appendingPathComponent("old"), into: folder.url.appendingPathComponent("new"))
        #expect(read(folder, "new/agent-history.noindex/1.json") == "conversation\n")
        #expect(read(folder, "new/sync/state.json") == "state\n")
        #expect(!FileManager.default.fileExists(atPath: folder.path("old")))
    }
}
