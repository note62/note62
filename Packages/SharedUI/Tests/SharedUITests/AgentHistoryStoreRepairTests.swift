import AgentKit
import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import SharedUI

/// The store after a crash or a failed write (docs/08): what is left behind never names a note that is protected, and
/// never costs a conversation that was encrypted.
extension AgentHistoryStoreTests {
    @Test func theHeaderIsWrittenBeforeTheConversationSoAFailedWriteNeverUnderstatesTheNotes() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let id = UUID()
        try store.prepare()
        // The conversation cannot be written (a folder is where its file goes), the header is.
        try FileManager.default.createDirectory(
            at: store.directory.appendingPathComponent("\(id).json"), withIntermediateDirectories: false)
        var evidence = ConversationEvidence()
        evidence.add("Garden.md")
        #expect(throws: (any Error).self) { try store.writePlain(record(id), evidence: evidence, started: []) }
        let header = try #require(readMeta(store, id))
        #expect(header.evidence?.paths.contains("Garden.md") == true)
    }

    func readMeta(_ store: AgentHistoryStore, _ id: UUID) -> ConversationHeader? {
        let url = store.directory.appendingPathComponent("\(id).meta")
        return (try? Data(contentsOf: url)).flatMap {
            try? ConversationRecord.makeDecoder().decode(ConversationHeader.self, from: $0)
        }
    }

    @Test func aReadableHeaderNextToAnEncryptedConversationShrinksToTheDate() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let original = record(title: marker)
        var evidence = ConversationEvidence()
        evidence.add("Garden.md")
        try store.writePlain(original, evidence: evidence, started: [])
        try store.writeLocked(original, key: publicKey)
        // A sealing that was interrupted (or another window) left the header of the plain conversation behind.
        try store.writeHeader(.plain(of: original, evidence: evidence, started: []))
        guard case .locked(_, let modified)? = store.list().first else {
            Issue.record("expected an encrypted conversation")
            return
        }
        #expect(modified == original.updatedAt)
        #expect(readMeta(store, original.id)?.isLocked == true)
        #expect(filesContaining("Garden.md", below: store.directory).isEmpty)
        #expect(filesContaining(marker, below: store.directory).isEmpty)
    }

    @Test func aHeaderThatCannotBeReadNextToAnEncryptedConversationIsRemoved() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let original = record()
        try store.writeLocked(original, key: publicKey)
        try Data("{\"version\":99,\"note\":\"\(marker)\"}".utf8)
            .write(to: store.directory.appendingPathComponent("\(original.id).meta"))
        _ = store.list()
        #expect(filesContaining(marker, below: store.directory).isEmpty)
    }

    @Test func aHeaderThatCannotBeWrittenDoesNotCostTheEncryptedConversation() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, key) = try lockKey()
        let original = record()
        try store.prepare()
        try FileManager.default.createDirectory(
            at: store.directory.appendingPathComponent("\(original.id).meta"), withIntermediateDirectories: false)
        try store.writeLocked(original, key: publicKey)
        #expect(try key.decrypt(try store.readLocked(original.id)).isEmpty == false)
    }

    @Test func purgeNeverRemovesAFileWhoseVersionItDoesNotKnow() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        try store.prepare()
        let id = UUID()
        let url = store.directory.appendingPathComponent("\(id).json")
        try Data("{\"version\":99}".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: url.path)
        #expect(store.purge(before: Date()) == 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// A note that was protected a while ago is not newly protected any more (it was unlocked for good, or renamed).
    @Test func theRegistryOfNewlyProtectedNotesForgetsWithTime() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let now = AgentHistoryStore.clock()
        AgentHistoryStore.noteProtected(["Old.md.n62lock"], for: store.directory, at: now - 120)
        AgentHistoryStore.noteProtected(["New.md.n62lock"], for: store.directory, at: now)
        #expect(AgentHistoryStore.newlyProtected(for: store.directory, now: now) == ["New.md.n62lock"])
    }
}
