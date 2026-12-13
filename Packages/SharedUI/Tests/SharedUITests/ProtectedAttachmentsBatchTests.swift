import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct ProtectedAttachmentsBatchTests {
    private func start(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return session
    }

    @Test func aNoteOfTheBatchThatStayedProtectedStillHoldsTheAttachmentEncrypted() async throws {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n![](attachments/pic.png)\n")
        try folder.write("Private/Two.md", "# Two\n\nnothing\n")
        try folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        let unlocked = try #require(session.locks.currentSession)
        let notes = ["Private/One.md.n62lock", "Private/Two.md.n62lock"]
        let release = AttachmentProtection.planRelease(
            vault: session.vault, tree: session.root, notes: notes, session: unlocked)
        #expect(release.release == ["Private/attachments/pic.png.n62lock"])
        #expect(release.owners["Private/attachments/pic.png.n62lock"] == ["Private/One.md.n62lock"])
        // Two links to the attachment now (added after the plan), and its unlock fails: the readable name is taken.
        let text = Data("# Two\n\n![](attachments/pic.png)\n".utf8)
        try LockedFile.encrypt(text, to: try session.locks.publicKey())
            .write(to: folder.url.appendingPathComponent("Private/Two.md.n62lock"))
        try folder.write("Private/Two.md", "# Two, a newer text\n")
        let input = VaultSession.UnlockJobInput(
            vault: session.vault, paths: notes, release: release.release, owners: release.owners,
            issues: release.issues, session: unlocked, device: "mac-test")
        guard case .done(let outcomes, let report) = VaultSession.runUnlock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(outcomes.contains { (try? $0.1.get()) != nil }, "One is unlocked")
        #expect(folder.exists("Private/Two.md.n62lock"), "Two stays protected")
        #expect(report.released.isEmpty)
        #expect(folder.exists("Private/attachments/pic.png.n62lock") && !folder.exists("Private/attachments/pic.png"))
    }

    @Test func aWikilinkWithAPathProtectsTheFileThePreviewDraws() async throws {
        let folder = try TempFolder()
        try folder.write("Folder/Secret.md", "# Secret\n\n![[attachments/pic.png]]\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("root"))
        try folder.writeBytes("Folder/attachments/pic.png", imageBytes("folder"))
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Folder/Secret.md"])
        #expect(plan.exclusive == ["attachments/pic.png"])
    }
}
