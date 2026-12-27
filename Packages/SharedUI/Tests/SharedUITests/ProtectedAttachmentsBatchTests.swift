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
        // The notes stay locked, the folder mark goes: in a folder that stays protected nothing is released.
        try LockedFolderStorage(vaultRoot: folder.url).unmark("Private")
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

@MainActor
@Suite struct ProtectedAttachmentsMeanwhileTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let plan: AttachmentProtectionPlan
    }

    private func job(_ session: VaultSession, plan: AttachmentProtectionPlan) throws -> VaultSession.LockJobInput {
        VaultSession.LockJobInput(
            vault: session.vault, tree: session.root, paths: ["Secret.md"], plan: plan, choice: .copy, copyNames: [:],
            key: try session.locks.publicKey(), session: nil, device: "mac-test")
    }

    private func vault() async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        return Setup(folder: folder, session: session, plan: plan)
    }

    @Test func anAttachmentThatBecameSharedDuringTheLockIsReportedAsNotProtected() async throws {
        let setup = try await vault()
        let (folder, session, plan) = (setup.folder, setup.session, setup.plan)
        defer { session.stop() }
        #expect(plan.exclusive == ["attachments/pic.png"])
        // Another note links to it after the first check (while the copies were made).
        try folder.write("Other.md", "# Other\n\n![](attachments/pic.png)\n")
        let journal = session.lockJournal
        guard
            case .done(_, let report) = VaultSession.performLock(
                try job(session, plan: plan), journal: journal, records: [])
        else {
            Issue.record("the job must finish")
            return
        }
        #expect(folder.exists("attachments/pic.png"), "the other note keeps its image")
        #expect(report.issues.contains { $0.path == "attachments/pic.png" && $0.reason == .sharedMeanwhile })
    }

    @Test func anAttachmentThatVanishedBetweenTheChecksIsReported() async throws {
        let setup = try await vault()
        let (folder, session, plan) = (setup.folder, setup.session, setup.plan)
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("attachments/pic.png"))
        guard
            case .done(_, let report) = VaultSession.performLock(
                try job(session, plan: plan), journal: session.lockJournal, records: [])
        else {
            Issue.record("the job must finish")
            return
        }
        #expect(report.issues.contains { $0.path == "attachments/pic.png" })
    }
}
