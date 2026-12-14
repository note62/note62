import Foundation
import Testing
import VaultKit

@testable import IndexKit

struct ReplacedDatabaseTests {
    /// A second open of the same directory must not delete the database under the first one.
    @Test func openingTwiceSharesOneInstance() async throws {
        let env = try TestVault()
        let first = try env.openIndex()
        try env.write("a.md", "# A\n")
        try await VaultIndexer(vault: env.vault, index: first).sync()
        let second = try env.openIndex()
        #expect(first === second)
        #expect(!second.isReplacedOnDisk)
        #expect(try await second.stats().notes == 1)
    }

    /// The open index of one vault is never handed to another vault that names the same directory.
    @Test func theOpenIndexOfAnotherVaultIsNotShared() async throws {
        let env = try TestVault()
        let other = try TestVault()
        let first = try env.openIndex()
        #expect(throws: IndexError.self) {
            try VaultIndex.open(vault: other.vault, directory: env.indexDirectory)
        }
        withExtendedLifetime(first) {}
    }

    @Test func aDatabaseThatWasDeletedAndCreatedAgainIsReplaced() async throws {
        let env = try TestVault()
        let first = try env.openIndex()
        try env.write("a.md", "# A\n")
        try await VaultIndexer(vault: env.vault, index: first).sync()
        #expect(!first.isReplacedOnDisk)

        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: first.databaseURL.path + suffix)
        }
        #expect(first.isReplacedOnDisk)  // gone
        let second = try env.openIndex()
        #expect(first !== second)  // a replaced instance is not handed out again
        #expect(first.isReplacedOnDisk)
        #expect(!second.isReplacedOnDisk)
        #expect(try await second.stats().notes == 0)
        try await VaultIndexer(vault: env.vault, index: second).sync()
        #expect(try await second.stats().notes == 1)
    }

    @Test func aClosedIndexFailsToRead() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try index.close()
        await #expect(throws: IndexError.self) { _ = try await index.stats() }
    }
}
