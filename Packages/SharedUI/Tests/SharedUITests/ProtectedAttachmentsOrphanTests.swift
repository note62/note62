import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct ProtectedAttachmentsOrphanTests {
    private let pic = "Private/attachments/pic.png.n62lock"

    /// One links to the picture, Two cannot be read (its container is damaged). One is unlocked on its own, as a
    /// batch with Two would leave it.
    private func unlockedBatch() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n![](attachments/pic.png)\n")
        try folder.write("Private/Two.md", "# Two\n\nnothing\n")
        try folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        // The notes stay locked, the folder mark goes: in a folder that stays protected nothing is released.
        try LockedFolderStorage(vaultRoot: folder.url).unmark("Private")
        try await session.locks.unlock(password: "pw")
        try Data("not a container".utf8).write(to: folder.url.appendingPathComponent("Private/Two.md.n62lock"))
        await session.reload()
        _ = try await session.unlockNotePermanently("Private/One.md.n62lock")
        return (folder, session)
    }

    private func writeTwo(_ text: String, _ folder: TempFolder, _ session: VaultSession) async throws {
        try LockedFile.encrypt(Data(text.utf8), to: try session.locks.publicKey())
            .write(to: folder.url.appendingPathComponent("Private/Two.md.n62lock"))
        await session.reload()
    }

    @Test func anOrphanedAttachmentIsOfferedAndReleasedOnceEveryProtectedNoteIsReadable() async throws {
        let (folder, session) = try await unlockedBatch()
        defer { session.stop() }
        #expect(folder.exists("Private/One.md"), "the readable note of the batch is unlocked")
        #expect(folder.exists(pic), "its attachment stays encrypted: Two may link to it")
        #expect(await session.orphanedProtectedAttachments().isEmpty, "nothing is offered while Two is unreadable")
        try await writeTwo("# Two\n", folder, session)
        #expect(await session.orphanedProtectedAttachments() == [pic])
        let report = try await session.releaseOrphanedAttachments()
        #expect(report.released == ["Private/attachments/pic.png"])
        #expect(folder.exists("Private/attachments/pic.png") && !folder.exists(pic))
        #expect(await session.orphanedProtectedAttachments().isEmpty)
    }

    @Test func anAttachmentAProtectedNoteLinksToIsNotOffered() async throws {
        let (folder, session) = try await unlockedBatch()
        defer { session.stop() }
        try await writeTwo("# Two\n\n![](attachments/pic.png)\n", folder, session)
        #expect(await session.orphanedProtectedAttachments().isEmpty)
        let report = try await session.releaseOrphanedAttachments()
        #expect(report.released.isEmpty)
        #expect(folder.exists(pic))
    }

    @Test func aLinkAddedAfterTheOfferKeepsTheAttachmentEncrypted() async throws {
        let (folder, session) = try await unlockedBatch()
        defer { session.stop() }
        try await writeTwo("# Two\n", folder, session)
        let unlocked = try #require(session.locks.currentSession)
        let plan = AttachmentProtection.planOrphans(vault: session.vault, tree: session.root, session: unlocked)
        #expect(plan.release == [pic])
        try LockedFile.encrypt(Data("# Two\n\n![](attachments/pic.png)\n".utf8), to: try session.locks.publicKey())
            .write(to: folder.url.appendingPathComponent("Private/Two.md.n62lock"))
        let input = VaultSession.UnlockJobInput(
            vault: session.vault, paths: [], release: plan.release, owners: plan.owners, issues: plan.issues,
            session: unlocked, device: "mac-test")
        guard case .done(_, let report) = VaultSession.runUnlock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(report.released.isEmpty)
        #expect(folder.exists(pic) && !folder.exists("Private/attachments/pic.png"))
    }

    @Test func theDialogStaysDoneAfterTheOrphansAreReleased() async throws {
        let (folder, session) = try await unlockedBatch()
        defer { session.stop() }
        try await writeTwo("# Two\n", folder, session)
        let flow = LockFlowModel(
            session: session, flow: .unlockForGood(path: "Private/Two.md.n62lock", isFolder: false))
        #expect(await flow.perform() == false, "the orphan is offered, the dialog stays open")
        #expect(flow.orphans == [pic])
        await flow.releaseOrphans()
        #expect(flow.error == nil)
        #expect(flow.orphans.isEmpty)
        #expect(flow.isDone, "the dialog shows Done, not the first action again")
        #expect(folder.exists("Private/attachments/pic.png"))
    }
}
