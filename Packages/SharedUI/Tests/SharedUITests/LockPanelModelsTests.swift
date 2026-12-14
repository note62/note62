import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The models behind the unlock panel and the lock dialog, which both apps draw (docs/16).
@MainActor
@Suite struct LockPanelModelsTests {
    // MARK: - Unlock panel

    @Test func theRightPasswordUnlocksAndIsForgotten() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        let panel = UnlockPanelModel(locks: session.locks)

        #expect(!panel.canUnlockWithPassword)
        panel.password = "pw"
        #expect(panel.canUnlockWithPassword)
        await panel.unlockWithPassword()
        #expect(session.locks.state == .unlocked)
        #expect(panel.password.isEmpty)
        #expect(panel.error == nil && panel.hint == nil)
    }

    @Test func aWrongPasswordShowsAnErrorWithoutTheSecret() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        let panel = UnlockPanelModel(locks: session.locks)

        panel.password = "wrong-password"
        await panel.unlockWithPassword()
        #expect(session.locks.state == .locked)
        #expect(panel.error == LockText.message(LockModelError.wrongPassword))
        #expect(panel.error?.contains("wrong-password") == false)
        #expect(panel.password.isEmpty)
        #expect(panel.hint == nil)
    }

    @Test func biometricsWithNothingStoredIsAHintNotAnError() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        await store.invalidate()
        let panel = UnlockPanelModel(locks: session.locks)

        await panel.unlockWithBiometrics()
        #expect(session.locks.state == .locked)
        #expect(panel.error == nil)
        #expect(panel.hint == LockText.message(LockModelError.biometricsUnavailable))
    }

    @Test func biometricsUnlockWhenTheKeyWasStoredByThePassword() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        let panel = UnlockPanelModel(locks: session.locks)

        await panel.unlockWithBiometrics()
        #expect(session.locks.state == .unlocked)
        #expect(panel.error == nil && panel.hint == nil)
    }

    @Test func theRecoveryKeyResetsThePassword() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let created = try await session.locks.setUp(password: "pw", withRecovery: true)
        let recovery = try #require(created)
        session.lockNotes()
        let panel = UnlockPanelModel(locks: session.locks)

        #expect(!panel.canReset)
        panel.phrase = recovery.phrase
        panel.newPassword = "new-pw"
        #expect(panel.canReset)
        await panel.resetPassword()
        #expect(session.locks.state == .unlocked)
        #expect(panel.phrase.isEmpty && panel.newPassword.isEmpty)
        #expect(panel.error == nil)

        session.lockNotes()
        panel.password = "new-pw"
        await panel.unlockWithPassword()
        #expect(session.locks.state == .unlocked)
    }

    @Test func aWrongRecoveryKeyIsReportedAndCleared() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: true)
        session.lockNotes()
        let panel = UnlockPanelModel(locks: session.locks)

        panel.phrase = "abandon abandon abandon"
        panel.newPassword = "new-pw"
        await panel.resetPassword()
        #expect(session.locks.state == .locked)
        #expect(panel.error != nil)
        #expect(panel.phrase.isEmpty && panel.newPassword.isEmpty)
    }

    // MARK: - Lock dialog

    @Test func theFirstProtectionAsksForAPasswordAndShowsTheRecoveryKey() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let dialog = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))

        #expect(dialog.needsSetUp)
        #expect(!dialog.canPerform)
        await dialog.loadPlan()
        dialog.password = "pw"
        dialog.repeated = "other"
        #expect(!dialog.canPerform, "the two passwords must match")
        dialog.repeated = "pw"
        #expect(dialog.canPerform)

        #expect(await dialog.perform() == false, "the recovery key stays on screen")
        #expect(dialog.recovery != nil)
        #expect(dialog.password.isEmpty && dialog.repeated.isEmpty)
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
    }

    @Test func protectingWaitsUntilThePlanOfTheAttachmentsIsRead() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let dialog = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))
        var duringPlanning: (Bool, Bool)?
        dialog.whilePlanning = { duringPlanning = (dialog.isPlanning, dialog.canPerform) }

        await dialog.loadPlan()
        #expect(duringPlanning?.0 == true && duringPlanning?.1 == false, "no protecting before the plan is known")
        #expect(!dialog.isPlanning && dialog.canPerform)
    }

    /// Whatever comes of reading the plan (nothing to read, a task that is cancelled), the dialog is not left waiting.
    @Test func theDialogIsNotLeftWaitingWhenThePlanIsMissingOrTheTaskIsCancelled() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let missing = LockFlowModel(session: session, flow: .lock(path: "Nowhere", isFolder: true))
        #expect(missing.isPlanning && !missing.canPerform)
        await missing.loadPlan()
        #expect(!missing.isPlanning && missing.canPerform && missing.plan.exclusive.isEmpty)

        let cancelled = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))
        let task = Task { await cancelled.loadPlan() }
        task.cancel()
        await task.value
        #expect(!cancelled.isPlanning && cancelled.canPerform)
        // A flow that has no plan to read is never waiting.
        #expect(!LockFlowModel(session: session, flow: .unlockAll).isPlanning)
    }

    @Test func protectingWithKeysAlreadySetUpClosesTheDialog() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let dialog = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))

        #expect(!dialog.needsSetUp)
        #expect(!dialog.canPerform, "the plan of the attachments is not read yet")
        await dialog.loadPlan()
        #expect(dialog.canPerform)
        #expect(await dialog.perform())
        #expect(dialog.error == nil && dialog.recovery == nil && !dialog.isDone)
        #expect(folder.exists("Secret.md.n62lock"))
    }

    /// A shared attachment that appeared after the dialog showed its plan is not handled by a choice nobody saw: the
    /// dialog shows the new plan and protects nothing until asked again.
    @Test func aPlanThatChangedBeforeProtectingIsShownFirst() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![[chart.png]]\n")
        try folder.writeBytes("attachments/chart.png", [0x89, 0x50, 0x4E, 0x47])
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let dialog = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))
        await dialog.loadPlan()
        #expect(dialog.plan.shared.isEmpty)
        try folder.write("Public.md", "# Public\n\n![[chart.png]]\n")
        await session.reload()
        #expect(!(await dialog.perform()))
        #expect(dialog.plan.shared.map(\.path) == ["attachments/chart.png"])
        #expect(dialog.error != nil)
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(await dialog.perform())
        #expect(folder.exists("Secret.md.n62lock"))
    }

    @Test func aMissingKeyStoreIsToldAfterTheSetUp() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        await store.setFailsToStore(true)
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        let dialog = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))
        dialog.password = "pw"
        dialog.repeated = "pw"
        dialog.withRecovery = false

        #expect(await dialog.perform() == false)
        #expect(session.locks.deviceKeyStoreFailed)
        #expect(dialog.finished && dialog.isDone)
    }

    @Test func removingTheProtectionOfAFolderRestoresItsNotes() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        let dialog = LockFlowModel(session: session, flow: .unlockForGood(path: "Private", isFolder: true))

        #expect(await dialog.perform())
        #expect(dialog.summary == nil)
        #expect(folder.exists("Private/One.md") && !folder.exists("Private/One.md.n62lock"))
    }

    @Test func removingTheProtectionNeedsTheNotesUnlocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        session.lockNotes()
        let dialog = LockFlowModel(session: session, flow: .unlockForGood(path: "Secret.md.n62lock", isFolder: false))

        #expect(await dialog.perform() == false)
        #expect(dialog.error == LockText.message(NoteLockFailure.notUnlocked))
        #expect(folder.exists("Secret.md.n62lock"))
    }

    @Test func theFlowsDescribeThemselves() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let unlockAll = LockFlowModel(session: session, flow: .unlockAll)
        #expect(unlockAll.isUnlockAll && !unlockAll.startsWithRecovery)
        let reset = LockFlowModel(session: session, flow: .resetPassword)
        #expect(reset.isUnlockAll && reset.startsWithRecovery)
        let recovery = LockFlowModel(session: session, flow: .recoveryKey)
        #expect(!recovery.isUnlockAll && !recovery.needsSetUp)
        #expect(
            LockFlow.lock(path: "a.md", isFolder: false).id != LockFlow.unlockForGood(path: "a.md", isFolder: false).id)
        #expect(LockFlow.lock(path: "Secret.md", isFolder: false) == LockFlow.lock(path: "Secret.md", isFolder: false))
    }

    @Test func biometryKindsHaveASymbolAndATitle() {
        #expect(BiometryKind.faceID.symbol == "faceid")
        #expect(BiometryKind.touchID.symbol == "touchid")
        #expect(BiometryKind.opticID.symbol == "opticid")
        #expect(BiometryKind.faceID.unlockTitle != BiometryKind.touchID.unlockTitle)
    }
}

/// What the screens do on their own, and what hides them in the app switcher.
@MainActor
@Suite struct LockScreenPolicyTests {
    private func lockedSession(_ folder: TempFolder, store: MemoryKeyStore?) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        _ = try await session.locks.setUp(password: "pw", withRecovery: true)
        session.lockNotes()
        return session
    }

    @Test func theBiometryStartsByItselfOnlyOutsideTheRecoveryFlow() async throws {
        let folder = try lockNotesFolder()
        let session = try await lockedSession(folder, store: MemoryKeyStore())
        defer { session.stop() }

        let recovery = UnlockPanelModel(locks: session.locks, startsWithRecovery: true)
        #expect(!recovery.unlocksWithBiometricsOnShow)
        await recovery.unlockWithBiometricsOnShow()
        #expect(session.locks.state == .locked, "the recovery flow is not closed by an automatic unlock")

        let plain = UnlockPanelModel(locks: session.locks)
        plain.showsRecovery = true
        await plain.unlockWithBiometricsOnShow()
        #expect(session.locks.state == .locked, "opening the recovery part turns the automatic unlock off")

        plain.showsRecovery = false
        #expect(plain.unlocksWithBiometricsOnShow)
        await plain.unlockWithBiometricsOnShow()
        #expect(session.locks.state == .unlocked)
    }

    @Test func theBiometryIsNotAskedForWithoutAStoreOrOnceUnlocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await lockedSession(folder, store: nil)
        defer { session.stop() }
        let panel = UnlockPanelModel(locks: session.locks)
        #expect(!panel.unlocksWithBiometricsOnShow)

        try await session.locks.unlock(password: "pw")
        #expect(!panel.unlocksWithBiometricsOnShow)
    }

    @Test func aVaultThatIsOpenIsCoveredWhateverTheLockState() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let policy = PrivacyCoverPolicy()
        #expect(!policy.needsCover)

        policy.register(session)
        #expect(policy.needsCover, "no keys yet")
        _ = try await session.locks.setUp(password: "pw", withRecovery: true)
        session.lockNotes()
        #expect(session.locks.state == .locked)
        #expect(policy.needsCover, "locked: the recovery key and a typed password are still on the screen")
        try await session.locks.unlock(password: "pw")
        #expect(policy.needsCover)

        policy.unregister(session)
        #expect(!policy.needsCover)
    }

    @Test func eachSceneKeepsTheCoverUntilItsVaultIsGone() async throws {
        let first = try await makeLockSession(try lockNotesFolder(), services: lockServices())
        let second = try await makeLockSession(try lockNotesFolder(), services: lockServices())
        defer {
            first.stop()
            second.stop()
        }
        let policy = PrivacyCoverPolicy()
        policy.register(first)
        policy.register(second)
        policy.unregister(first)
        #expect(policy.needsCover)
        policy.unregister(second)
        #expect(!policy.needsCover)
    }
}
