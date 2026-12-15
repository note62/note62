import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The same vault in two windows (two sessions, each with its own lock model) or in another process: a transition
/// that runs in one is never taken for an interrupted one by the recovery of the other.
@MainActor
@Suite struct LockTransitionsAcrossWindowsTests {
    struct Windows {
        let folder: TempFolder
        let first: VaultSession
        let second: VaultSession
    }

    private func vaultInTwoWindows() async throws -> Windows {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let first = try await makeLockSession(folder, services: lockServices())
        first.lockDeviceID = "mac-test"
        _ = try await first.locks.setUp(password: "pw", withRecovery: false)
        let second = try await makeLockSession(folder, services: lockServices())
        second.lockDeviceID = "mac-test"
        return Windows(folder: folder, first: first, second: second)
    }

    private func mark(_ journal: LockJournalStorage, _ direction: LockJournalRecord.Direction) throws {
        let item: LockJournalRecord.Item =
            direction == .lock
            ? .init(from: "attachments/pic.png", to: "attachments/pic.png.n62lock", isAttachment: true)
            : .init(from: "attachments/pic.png.n62lock", to: "attachments/pic.png", isAttachment: true)
        let record = try LockJournalRecord.transition(
            direction, items: [item], device: "mac-test", time: Date(timeIntervalSince1970: 1_800_000_000))
        try journal.beginPending(record)
    }

    @Test func aTransitionRunningInAnotherWindowIsNotRecovered() async throws {
        let windows = try await vaultInTwoWindows()
        let (folder, first, second) = (windows.folder, windows.first, windows.second)
        defer {
            first.stop()
            second.stop()
        }
        // A readable target and an encrypted source that a recovery without the key would turn around.
        try folder.writeBytes("attachments/pic.png.n62lock", Array("N62LOCK 1\ntruncated".utf8))
        try mark(first.lockJournal, .unlock)
        // The unlock has written the readable file and remembered how it looked.
        let id = try #require(first.lockJournal.pending().first?.record.id)
        first.lockJournal.recordPublished(
            id: id, path: "attachments/pic.png", file: folder.url.appendingPathComponent("attachments/pic.png"))
        let hold = try #require(first.lockJournal.holdTransition())  // the first window is in the middle of the unlock
        await second.recoverLockTransitions()
        #expect(second.lockJournal.pending().count == 1, "the mark of the other window stays")
        #expect(folder.exists("attachments/pic.png") && folder.exists("attachments/pic.png.n62lock"))
        hold.release()
        // Nobody runs it any more: now it is a leftover and the recovery settles it.
        await second.recoverLockTransitions()
        #expect(second.lockJournal.pending().isEmpty)
    }

    @Test func aRecoveryInAnotherWindowBlocksANewTransitionUntilItIsDone() async throws {
        let windows = try await vaultInTwoWindows()
        let (folder, first, second) = (windows.folder, windows.first, windows.second)
        defer {
            first.stop()
            second.stop()
        }
        let recovery = try #require(second.lockJournal.holdRecovery())
        let locking = Task { try await first.lockNote("Secret.md") }
        for _ in 0..<50 { await Task.yield() }
        #expect(!folder.exists("Secret.md.n62lock"), "the lock waits for the recovery of the other window")
        recovery.release()
        _ = try await locking.value
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
    }

    @Test func aRunningTransitionAndARecoveryExcludeEachOtherAlsoBetweenProcessesLikeHolders() throws {
        let folder = try TempFolder()
        let one = LockJournalStorage(vaultRoot: folder.url)
        let other = LockJournalStorage(vaultRoot: folder.url)  // another instance, as another process would be
        let transition = try #require(one.holdTransition())
        #expect(other.holdRecovery() == nil)
        let second = try #require(other.holdTransition(), "transitions run side by side")
        second.release()
        transition.release()
        let recovery = try #require(other.holdRecovery())
        #expect(one.holdRecovery() == nil, "one recovery at a time")
        recovery.release()
        #expect(one.holdRecovery() != nil)
    }
}
