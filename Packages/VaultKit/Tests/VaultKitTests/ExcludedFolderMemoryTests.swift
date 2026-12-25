import Foundation
import Testing

@testable import VaultKit

@Suite struct ExcludedFolderMemoryTests {
    /// The folder is renamed and another one takes its name while its files are being listed (#1298).
    @Test func aRenameDuringTheListingDoesNotLoseTheFolder() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = folder.appendingPathComponent("vault", isDirectory: true)
        let excluded = root.appendingPathComponent("Private", isDirectory: true)
        let hidden = root.appendingPathComponent("Hidden", isDirectory: true)
        try manager.createDirectory(at: excluded, withIntermediateDirectories: true)
        try Data("# One".utf8).write(to: excluded.appendingPathComponent("One.md"))
        defer { try? manager.removeItem(at: folder) }
        let memory = ExcludedFolderMemory.attach(
            vault: try Vault.open(at: root), file: folder.appendingPathComponent("memory.json"))
        _ = memory.reconcile(listed: ["Private"], changed: nil, foldersChanged: true)

        memory.didList = {
            try? FileManager.default.moveItem(at: excluded, to: hidden)
            try? FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: true)
        }
        _ = memory.reconcile(listed: ["Private"], changed: ["Private/One.md"], foldersChanged: false)
        memory.didList = nil

        let moves = memory.reconcile(listed: ["Private"], changed: nil, foldersChanged: true)
        #expect(moves == [ExcludedFolderMemory.Move(from: "Private", to: "Hidden", guessed: false)])
    }
}
