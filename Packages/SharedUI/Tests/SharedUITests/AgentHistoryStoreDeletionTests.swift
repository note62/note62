import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import SharedUI

/// A conversation that was deleted is not written again, by any window over the folder (docs/08).
extension AgentHistoryStoreTests {
    @Test func aDeletedConversationIsRefusedByEveryWrite() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let gone = record(title: "Gone")
        let kept = record(title: "Kept")
        try store.prepare()
        AgentHistoryStore.noteDeleted([gone.id], for: store.directory)
        #expect(throws: AgentHistoryStore.StoreError.deleted) { try store.writePlain(gone) }
        #expect(throws: AgentHistoryStore.StoreError.deleted) { try store.writeLocked(gone, key: publicKey) }
        let header = ConversationHeader.plain(of: gone, evidence: ConversationEvidence(), started: [])
        #expect(throws: AgentHistoryStore.StoreError.deleted) { try store.writeHeader(header) }
        #expect(store.list().isEmpty)
        // Another conversation of the folder is not affected.
        try store.writePlain(kept)
        try store.writeLocked(record(title: "Sealed"), key: publicKey)
        #expect(store.list().count == 2)
    }
}
