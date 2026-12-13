import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

// Locking a note with many attachments replaces many paths at once: that is not a mass deletion.
extension LockJournalSyncTests {
    @Test func lockingANoteWithManyAttachmentsIsNotAMassDeletionOnTheOtherDevice() async throws {
        let mac = device("Mac")
        let names = ["Secret.md"] + (1...10).map { "attachments/a\($0).png" }
        for name in names { await mac.local.put(name, "plain \(name)\n") }
        try await mac.sync()
        // The other device encrypted everything in place: eleven readable paths became eleven encrypted ones.
        let items = names.map { LockJournalRecord.Item(from: $0, to: $0 + ".n62lock", mode: .inPlace) }
        let locking = try LockJournalRecord.transition(
            .lock, items: items, device: "phone", time: Date(timeIntervalSince1970: 1_800_000_000))
        await server.put(locking.relativePath, try encoded(locking))
        for name in names {
            await server.put(name + ".n62lock", cipher)
            await server.remove(name)
        }

        let report = try await mac.sync()
        #expect(Set(report.lockErased) == Set(names))
        #expect(report.failed.isEmpty)
        #expect(await mac.local.data("Secret.md") == nil)
    }

    @Test func realDeletionsOfManyFilesAreStillAMassDeletion() async throws {
        let mac = device("Mac")
        let names = (1...12).map { "n\($0).md" }
        for name in names { await mac.local.put(name, "text \(name)\n") }
        try await mac.sync()
        for name in names { await server.remove(name) }
        await #expect(throws: SyncError.suspiciousRemoteDeletion(missing: 12, known: 12)) {
            try await mac.sync()
        }
    }
}
