import Foundation
import SwiftUI
import Testing

@testable import SharedUI

/// A window that goes away or to the background while a rename holds the key locks as soon as the key is released.
@MainActor
@Suite struct LockAfterKeyReleaseTests {
    @Test func theBackgroundLocksAfterARenameThatWasRunning() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: JournalFixture.entry)
        session.holdLockedKey()
        #expect(!session.scenePhaseDidChange(to: .background) && session.locks.state == .unlocked)
        session.releaseLockedKey()
        #expect(await eventually(timeout: 5) { session.locks.state == .locked })
        #expect(!session.canRead(JournalFixture.entry))
        #expect(!session.locks.lockBlocked)
    }

    @Test func aJournalDoesNotStayOpenAfterAWindowThatWasBusy() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        session.openJournal(containing: JournalFixture.entry)
        session.holdLockedKey()
        session.stop()
        session.releaseLockedKey()
        #expect(await eventually(timeout: 5) { session.locks.state == .locked })
        let next = try await journal.secondWindow()
        defer { next.stop() }
        #expect(!next.canRead(JournalFixture.entry))
    }

    /// Only the window that goes away is remembered: ⌘L that was refused is said to the person, who decides again.
    @Test func aRefusedManualLockIsNotDoneLater() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.holdLockedKey()
        #expect(!session.lockNotes())
        session.releaseLockedKey()
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.locks.state == .unlocked)
    }

    /// What was remembered is done once: a later release of the key does not lock notes that were unlocked again.
    @Test func aWindowThatCameBackAndLockedIsNotLockedAgain() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.holdLockedKey()
        session.scenePhaseDidChange(to: .background)
        session.releaseLockedKey()
        #expect(await eventually(timeout: 5) { session.locks.state == .locked })
        try await session.locks.unlock(password: "pw")
        session.holdLockedKey()
        session.releaseLockedKey()
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.locks.state == .unlocked)
    }
}
