import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import SyncKit

/// The conversion copies the lock state and the journal as they are and does not replay the transitions in them
/// against the empty new place (issue #631).
@Suite struct VaultConversionLockTests {
    let base: LockJournalSyncTests
    let clock = TestClock()
    let options = SyncOptions(deviceName: "Mac", timeZone: TimeZone(identifier: "UTC") ?? .gmt)

    init() throws {
        base = try LockJournalSyncTests()
    }

    /// A vault whose note was locked and unlocked again by another device, which this Mac has already synchronized:
    /// the readable file is here, and both records are in the journal.
    private func vaultWithAFinishedUnlock() async throws -> InMemoryLocalStore {
        let local = InMemoryLocalStore(clock: clock)
        await local.put("Secret.md", "two\n")
        let locking = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Secret.md", to: "Secret.md.n62lock", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: 1_800_000_000))
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: 1_800_000_100))
        await local.put(locking.relativePath, try base.encoded(locking))
        await local.put(unlocking.relativePath, try base.encoded(unlocking))
        return local
    }

    @Test func aNoteUnlockedByAnotherDeviceAndAlreadySynchronizedDoesNotBlockTheConversion() async throws {
        let local = try await vaultWithAFinishedUnlock()
        let server = InMemoryRemoteServer()
        let target = PlaintextGuardAdapter(InMemorySyncAdapter(server: server))

        let outcome = try await VaultConversion.transfer(
            local: local, destination: target, options: options, lock: base.support("mac"),
            storage: InMemoryStateStorage())

        #expect(outcome.fileCount == 3)
        #expect(await server.text("Secret.md") == "two\n")
        #expect(await server.paths().filter { $0.hasPrefix(".note62/lock-journal/") }.count == 2)
        #expect(await local.text("Secret.md") == "two\n")

        // Another device that joins the new place finishes the locks correctly: the note stays readable, nothing waits.
        let phone = TestDevice(
            "Phone", clock: clock, adapter: InMemorySyncAdapter(server: server), hooks: AdapterHooks(),
            lock: base.support("phone"))
        let report = try await phone.sync()
        #expect(report.lockDeferred.isEmpty && report.failed.isEmpty && report.lockErased.isEmpty)
        #expect(await phone.local.text("Secret.md") == "two\n")
    }
}
