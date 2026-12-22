import Foundation
import Testing
import VaultKit

@testable import IndexKit

@Suite struct NotDownloadedIndexTests {
    @Test func aPlaceholderKeepsTheRecordOfItsNote() async throws {
        let vault = try TestVault()
        try vault.write("Note.md", "# Note\n\nfindable\n")
        let index = try vault.openIndex()
        let indexer = VaultIndexer(vault: vault.vault, index: index)
        try await indexer.sync()
        try vault.move("Note.md", ".Note.md.icloud")

        let whole = try await indexer.sync()
        let event = try await indexer.apply([.changed("Note.md"), .changed(".Note.md.icloud")])

        #expect(whole.removed == 0 && whole.updated == 0 && whole.added == 0)
        #expect(event.removed == 0 && event.updated == 0)
        #expect(try await index.note(atPath: "Note.md") != nil)

        try vault.remove(".Note.md.icloud")
        #expect(try await indexer.sync().removed == 1)
    }
}
