import Foundation
import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// The synchronization compares and replaces a journal file while the lock journal of this process writes none
/// (docs/16): an editor save carrying rewrite stamps over in between would otherwise be lost.
@Suite struct JournalWriteSerializationTests {
    @Test func aJournalWriteWaitsWhileTheLockJournalWritesAnAcknowledgement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VaultLocalStore(vault: try Vault.open(at: directory), syncsLockJournal: true)
        let path = ".note62/lock-journal/acks/mac.json"
        let done = Finished()

        let writing: Task<Bool, any Error> = LockJournalStorage.whileAcknowledgementsWait {
            let task = Task.detached {
                let written = try await store.write(Data("{}".utf8), to: path, expectedHash: nil)
                done.mark()
                return written
            }
            Thread.sleep(forTimeInterval: 0.3)
            #expect(!done.value, "the journal file is written while the lock journal writes its own")
            return task
        }

        #expect(try await writing.value)
        #expect(done.value)
    }
}

private final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    var value: Bool { lock.withLock { finished } }
    func mark() { lock.withLock { finished = true } }
}
