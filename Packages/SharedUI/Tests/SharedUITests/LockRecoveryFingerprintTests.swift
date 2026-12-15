import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The recovery of an interrupted unlock takes the readable file back only when it still is what the transition wrote.
@MainActor
@Suite struct LockRecoveryFingerprintTests {
    private let plainPath = "attachments/pic.png"
    private let lockedPath = "attachments/pic.png.n62lock"

    struct Crash {
        let folder: TempFolder
        let journal: LockJournalStorage
        let locked: Data
    }

    /// A vault whose attachment is protected, then a crash after the unlock published the readable file.
    private func crashedUnlock(stamped: Bool, editedAfter: Bool) async throws -> Crash {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n\(secret)\n\n![[pic.png]]\n")
        try folder.writeBytes(plainPath, imageBytes("a"))
        let first = try await makeLockSession(folder, services: lockServices())
        first.lockDeviceID = "mac-test"
        _ = try await first.locks.setUp(password: "pw", withRecovery: false)
        try await first.lockNote("Secret.md")
        first.stop()
        let locked = try fileBytes(folder, lockedPath)
        try folder.writeBytes(plainPath, imageBytes("a"))
        let journal = LockJournalStorage(vaultRoot: folder.url)
        let record = try LockJournalRecord.transition(
            .unlock, items: [.init(from: lockedPath, to: plainPath, isAttachment: true)], device: "mac-test")
        try journal.beginPending(record)
        if stamped {
            journal.recordPublished(id: record.id, path: plainPath, file: folder.url.appendingPathComponent(plainPath))
        }
        if editedAfter {
            let handle = try FileHandle(forWritingTo: folder.url.appendingPathComponent(plainPath))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("edited by another app".utf8))
            try handle.close()
        }
        return Crash(folder: folder, journal: journal, locked: locked)
    }

    @Test func aPublishedFileThatIsUnchangedIsTakenBackWithoutTheKey() async throws {
        let crash = try await crashedUnlock(stamped: true, editedAfter: false)
        let (folder, journal, locked) = (crash.folder, crash.journal, crash.locked)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(!folder.exists(plainPath))
        #expect(try fileBytes(folder, lockedPath) == locked)
        #expect(journal.pending().isEmpty)
    }

    @Test func aPublishedFileChangedAfterwardsIsNeverDeleted() async throws {
        let crash = try await crashedUnlock(stamped: true, editedAfter: true)
        let (folder, journal, locked) = (crash.folder, crash.journal, crash.locked)
        let edited = try fileBytes(folder, plainPath)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(try fileBytes(folder, plainPath) == edited, "the edit survives the recovery")
        #expect(try fileBytes(folder, lockedPath) == locked, "the encrypted source stays as well")
        #expect(!journal.pending().isEmpty, "without the key the decision waits")
    }

    @Test func aChangedFileIsKeptAlsoWhenTheKeyIsThere() async throws {
        let crash = try await crashedUnlock(stamped: true, editedAfter: true)
        let (folder, journal, locked) = (crash.folder, crash.journal, crash.locked)
        let edited = try fileBytes(folder, plainPath)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")
        await session.recoverLockTransitions()
        #expect(try fileBytes(folder, plainPath) == edited)
        #expect(try fileBytes(folder, lockedPath) == locked)
        #expect(journal.pending().isEmpty, "the transition is settled: nothing is left to guess about")
    }

    @Test func aMarkWithoutAStampNeverDeletesTheReadableFile() async throws {
        let crash = try await crashedUnlock(stamped: false, editedAfter: true)
        let (folder, journal, locked) = (crash.folder, crash.journal, crash.locked)
        let edited = try fileBytes(folder, plainPath)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(try fileBytes(folder, plainPath) == edited)
        #expect(try fileBytes(folder, lockedPath) == locked)
    }

    @Test func aMarkWrittenBeforeStampsExistStillDecodes() throws {
        let record = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "a.n62lock", to: "a", isAttachment: true)], device: "d")
        let mark = LockPendingMark(record: record, existingTargets: [], operation: "op", part: 0)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mark)) as? [String: Any])
        json.removeValue(forKey: "published")
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(LockPendingMark.self, from: data).published == nil)
    }
}
