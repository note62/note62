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
