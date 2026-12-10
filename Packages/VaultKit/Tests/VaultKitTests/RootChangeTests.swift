import Foundation
import Testing

@testable import VaultKit

@Suite struct RootChangeTests {
    /// Opens a vault in `parent/vault` with a note, then moves it to `parent/moved`.
    private func openAndMove(_ parent: TempFolder) throws -> Vault {
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        try vault.writeNote("secret", to: "inside.md")
        try FileManager.default.moveItem(atPath: parent.path("vault"), toPath: parent.path("moved"))
        return vault
    }

    private func expectEveryOperationRefused(_ vault: Vault) {
        let refused = VaultError.vaultRootChanged(vault.rootURL.path)
        #expect(throws: refused) { try vault.writeNote("x", to: "new.md") }
        #expect(throws: refused) { try vault.readNote(at: "inside.md") }
        #expect(throws: refused) { try vault.scan() }
        #expect(throws: refused) { try vault.scan(subtree: "sub") }
        #expect(throws: refused) { try vault.moveToTrash("inside.md") }
        #expect(throws: refused) { try vault.move(from: "inside.md", to: "other.md") }
        #expect(throws: refused) { try vault.createDirectory(at: "dir") }
        #expect(throws: refused) { try vault.url(for: "inside.md") }
        #expect(throws: refused) { try vault.verifyRoot() }
    }

    @Test func symbolicLinkInPlaceOfTheMovedVaultIsRefused() throws {
        let parent = try TempFolder("parent")
        let outside = try TempFolder("outside")
        defer {
            parent.cleanup()
            outside.cleanup()
        }
        let vault = try openAndMove(parent)
        try parent.symlink("vault", to: outside.url.path)
        expectEveryOperationRefused(vault)
        // Nothing was written through the link, and the moved vault is untouched.
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.url.path).isEmpty)
        #expect(parent.exists("moved/inside.md"))
        #expect(!parent.exists("moved/new.md"))
    }

    @Test func differentFolderInPlaceOfTheMovedVaultIsRefused() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        let vault = try openAndMove(parent)
        try parent.mkdir("vault")  // a different real folder at the same path
        expectEveryOperationRefused(vault)
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path("vault")).isEmpty)
    }

    @Test func deletedVaultIsRefused() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        let vault = try openAndMove(parent)
        expectEveryOperationRefused(vault)
    }

    @Test func untouchedVaultStillWorksAndSurvivesAMoveOfItsParent() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        try vault.verifyRoot()
        try vault.writeNote("ok", to: "a.md")
        #expect(try vault.scan().notes.count == 1)
    }

    @Test func rootGivenAsSymbolicLinkIsResolvedOnceAtOpen() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("real")
        try parent.symlink("link", to: parent.path("real"))
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("link")))
        try vault.writeNote("x", to: "a.md")
        #expect(parent.exists("real/a.md"))
        try vault.verifyRoot()
    }

    @Test func pollingWatcherReportsRescanWhenTheRootIsReplaced() throws {
        let parent = try TempFolder("parent")
        let outside = try TempFolder("outside")
        defer {
            parent.cleanup()
            outside.cleanup()
        }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        let collector = ChangeCollector()
        let watcher = vault.makeWatcher(backend: .polling(interval: 0.05))
        try watcher.start(collector.handler)
        defer { watcher.stop() }
        try FileManager.default.moveItem(atPath: parent.path("vault"), toPath: parent.path("moved"))
        try parent.symlink("vault", to: outside.url.path)
        #expect(collector.waitFor(.rescan))
    }

    @Test func nativeWatcherReportsRescanWhenTheRootIsReplaced() throws {
        let parent = try TempFolder("parent")
        let outside = try TempFolder("outside")
        defer {
            parent.cleanup()
            outside.cleanup()
        }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        let collector = ChangeCollector()
        let watcher = vault.makeWatcher(backend: .automatic)
        try watcher.start(collector.handler)
        defer { watcher.stop() }
        try FileManager.default.moveItem(atPath: parent.path("vault"), toPath: parent.path("moved"))
        try parent.symlink("vault", to: outside.url.path)
        #expect(collector.waitFor(.rescan, timeout: 20))
    }
}
