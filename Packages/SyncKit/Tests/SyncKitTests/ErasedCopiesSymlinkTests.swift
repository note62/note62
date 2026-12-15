import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// The clean-up of `.note62/lock-erased` never follows a symbolic link out of the vault.
@Suite struct ErasedCopiesSymlinkTests {
    @Test func aSymbolicLinkAsTheFolderOfTheBackupsIsNotCleanedUp() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("erased-\(UUID().uuidString)")
        let vaultFolder = base.appendingPathComponent("vault")
        let outside = base.appendingPathComponent("outside")
        defer { try? manager.removeItem(at: base) }
        try manager.createDirectory(
            at: vaultFolder.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        let old = Date(timeIntervalSince1970: 1_000_000)
        let name = ErasedCopyNames.fileName(for: "a.md", at: old)
        try Data("keep me".utf8).write(to: outside.appendingPathComponent(name))
        try manager.createSymbolicLink(
            at: vaultFolder.appendingPathComponent(ErasedCopyNames.folder), withDestinationURL: outside)

        let store = VaultLocalStore(vault: try Vault.open(at: vaultFolder))
        await #expect(throws: VaultError.self) { try await store.removeErasedCopies(olderThan: Date()) }
        #expect(manager.fileExists(atPath: outside.appendingPathComponent(name).path))

        // A real folder is cleaned up as before.
        try manager.removeItem(at: vaultFolder.appendingPathComponent(ErasedCopyNames.folder))
        let folder = vaultFolder.appendingPathComponent(ErasedCopyNames.folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folder.appendingPathComponent(name))
        try await store.removeErasedCopies(olderThan: Date())
        #expect(!manager.fileExists(atPath: folder.appendingPathComponent(name).path))
    }
}
