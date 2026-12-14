import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// An attachment is released only after a complete look at the vault: a folder that cannot be listed may hold a
/// protected note that still links to it. The unreadable folder is injected, no permissions are touched.
@MainActor
@Suite struct LockIncompleteScanTests {
    private let hidden: Set<String> = ["Private/Hidden"]

    private func vault() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n![[pic.png]]\n")
        try folder.write("Private/Hidden/Two.md", "# Two\n\n![[pic.png]]\n")
        try folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (folder, session)
    }

    @Test func nothingIsReleasedWhenAFolderCannotBeListed() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        VaultSession.ScanIO.setUnreadable(hidden, in: session.vault)
        defer { VaultSession.ScanIO.setUnreadable([], in: session.vault) }
        await session.reload()
        let report = try await session.unlockNotePermanently("Private/One.md.n62lock")
        #expect(report.released.isEmpty, "\(report)")
        #expect(folder.exists("Private/attachments/pic.png.n62lock") && !folder.exists("Private/attachments/pic.png"))
        #expect(folder.exists("Private/One.md") && folder.exists("Private/Hidden/Two.md.n62lock"))
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    @Test func theAttachmentIsReleasedOnceTheWholeVaultIsSeen() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        // Without the unreadable folder the other note is seen and the attachment stays for it as well.
        let report = try await session.unlockNotePermanently("Private/One.md.n62lock")
        #expect(report.released.isEmpty)
        let last = try await session.unlockNotePermanently("Private/Hidden/Two.md.n62lock")
        #expect(last.released == ["Private/attachments/pic.png"])
        #expect(folder.exists("Private/attachments/pic.png"))
    }

    @Test func theRecoveryDoesNotReleaseWhatItCannotCheck() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        let unlocked = try #require(session.locks.currentSession)
        let item = LockJournalRecord.Item(
            from: "Private/attachments/pic.png.n62lock", to: "Private/attachments/pic.png", isAttachment: true)
        let whole = VaultSession.releaseCoverage(of: item, operation: [], vault: session.vault, session: unlocked)
        VaultSession.ScanIO.setUnreadable(hidden, in: session.vault)
        defer { VaultSession.ScanIO.setUnreadable([], in: session.vault) }
        let partial = VaultSession.releaseCoverage(of: item, operation: [], vault: session.vault, session: unlocked)
        #expect(whole == .uncovered, "the other protected note still links to it")
        #expect(partial == .unknown, "the folder that cannot be listed may hold more of them")
        #expect(folder.exists("Private/attachments/pic.png.n62lock"))
    }
}
