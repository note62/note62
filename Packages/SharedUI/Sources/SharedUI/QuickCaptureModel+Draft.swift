import Foundation
import LockKit
import VaultKit

// Keeping the draft of the sheet on the device (docs/09). Nothing is written for a protected target (docs/16), and a
// draft whose target became protected is deleted.

extension QuickCaptureModel {
    /// Stores the draft of the open sheet now (typing stores it after a short pause; the app going to the background
    /// stores it at once).
    public func persistDraft() async {
        guard let drafts, let kind = textKind else { return }
        draftRevision += 1
        let revision = draftRevision
        guard !draft.isEmpty, !isProtectedTarget(kind) else { return drafts.remove() }
        let seal = await draftSeal()
        // Changed, cancelled or saved while the key was loaded.
        guard revision == draftRevision, textKind == kind else { return }
        drafts.write(CaptureDraft(kind: kind, text: draft), seal: seal)
    }

    /// Opens the sheet again with the text the app was ended with. Nothing is written into the vault.
    /// - Returns: `false` when a draft still waits (for the key of the vault, or for the open sheet to close), so it
    ///   is to be tried again.
    @discardableResult
    public func restoreDraft() async -> Bool {
        guard let drafts else { return true }
        guard drafts.hasDraft else { return true }
        guard textKind == nil else { return false }
        let seal = await draftSeal()
        guard textKind == nil, let stored = drafts.read(seal: seal) else { return false }
        guard !isProtectedTarget(stored.kind) else {
            drafts.remove()
            return true
        }
        let wasPlain = drafts.holdsPlainDraft
        textKind = stored.kind
        draft = stored.text
        // A readable draft of before the vault was encrypted is encrypted at once, or removed without the key.
        if wasPlain { await persistDraft() }
        return true
    }

    /// Opens the sheet of `kind` for a start from outside the app, where one may be open already or a draft may still
    /// wait to be restored: what was typed is shown, never replaced by an empty one.
    public func beginTextFromOutside(_ kind: TextKind) async {
        guard textKind == nil else { return }
        await restoreDraft()
        if textKind == nil { beginText(kind) }
    }

    func scheduleDraftStore() {
        guard drafts != nil, textKind != nil else { return }
        draftTimer?.cancel()
        let delay = draftDelay
        draftTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.persistDraft()
        }
    }

    /// The sheet is closed (cancelled, swiped away or saved): what was kept of it goes.
    func discardStoredDraft() {
        draftTimer?.cancel()
        draftRevision += 1
        drafts?.remove()
    }

    /// Notes are about to be protected: a draft that would go to them or their folder is deleted.
    func watchProtection() {
        guard drafts != nil else { return }
        _ = session.observeProtection { [weak self] paths in
            guard let self else { return }
            let folder = session.captureFolder + "/"
            if paths.contains(where: { $0.hasPrefix(folder) }) { discardStoredDraft() }
        }
    }

    /// The Inbox folder, or for a task also the note of the tasks, is protected.
    private func isProtectedTarget(_ kind: TextKind) -> Bool {
        session.refreshLockedFolders()
        let folder = session.captureFolder
        if session.isInLockedFolder(folder) { return true }
        guard kind == .task else { return false }
        let tasks = VaultPath.join(folder, QuickCapture.tasksNote) + "." + LockedFile.pathExtension
        guard let locked = try? session.vault.url(for: tasks) else { return false }
        return FileManager.default.fileExists(atPath: locked.path)
    }

    /// The default of ``draftSeal``: as the vault is synchronized.
    static func seal(of session: VaultSession) async -> CaptureDraftSeal {
        guard let sync = session.sync, sync.account.isEncrypted else { return .plain }
        let account = AdapterPreparation.keyAccount(session.vault.id)
        guard let key = try? await sync.keys.loadKey(account: account) else { return .unavailable }
        return .key(key)
    }
}
