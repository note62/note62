import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Two overlaps that could leave a deferred rewrite that no pass applies (docs/16, issue 231): the stamps of a note
/// that was not locked, and a rename during the permanent unlocking.
@MainActor
@Suite struct LockedNotesDeferredRewriteGateTests {
    private func lockedVault(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("A.md", "# A\n")
        try folder.write("Secret.md", "See [[A]].\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        session.lockNotes()
        return session
    }

    private func renameAToB(_ session: VaultSession) async throws {
        let preview = try await session.planRefactor(.rename(path: "A.md", name: "B"))
        try await session.applyRefactor(preview)
    }

    @Test func aPlainNoteThatCannotBeLockedDoesNotStampTheEncryptedNoteAtItsDestination() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)

        // No pass runs until the stamps are written.
        await session.refactorGate.acquire()
        try await session.locks.unlock(password: "pw")
        try folder.write("Secret.md", "Another note.\n")  // a plain note next to the encrypted one
        await session.reload()
        #expect(session.root.item(at: "Secret.md")?.kind == .note, "the plain note is in the tree")
        await #expect(throws: Error.self) { try await session.lockNote("Secret.md") }
        #expect(folder.exists("Secret.md"), "the locking failed: its destination exists")
        session.refactorGate.release()

        let progress = session.lockJournal.rewriteProgress()
        #expect(progress.values.allSatisfy { $0["Secret.md.n62lock"] == nil }, "the encrypted note is not stamped")
    }

    @Test func aRenameWaitsUntilThePermanentUnlockingHasConvertedTheNote() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")
        await session.applyDeferredRewrites()

        var renaming: Task<Void, Error>?
        session.beforeUnlockConversion = {
            // The pending rewrites are checked and the note is still encrypted.
            renaming = Task { try await self.renameAToB(session) }
            try? await Task.sleep(for: .milliseconds(400))
            #expect(folder.exists("A.md") && !folder.exists("B.md"), "no move before the note is plain")
        }
        _ = try await session.unlockNotePermanently("Secret.md.n62lock")
        session.beforeUnlockConversion = nil
        try await #require(renaming).value

        #expect(folder.exists("B.md") && !folder.exists("A.md"))
        #expect(folder.exists("Secret.md") && !folder.exists("Secret.md.n62lock"))
    }
}
