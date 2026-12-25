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
        guard !draft.isEmpty, !isProtectedTarget(kind) else {
            if let draftFile { drafts.remove(draftFile) }
            return
        }
        let seal = await draftSeal()
        // Changed, cancelled or saved while the key was loaded.
        guard revision == draftRevision, textKind == kind else { return }
        let file = draftFile ?? drafts.freeFile()
        draftFile = file
        drafts.claim(file, for: self)
        drafts.write(CaptureDraft(kind: kind, text: draft), seal: seal, to: file)
    }

    /// Opens the sheet again with the text the app was ended with. Nothing is written into the vault.
    /// - Returns: `false` when a draft still waits (for the key of the vault, or for the open sheet to close), so it
    ///   is to be tried again.
    @discardableResult
    public func restoreDraft() async -> Bool {
        guard let drafts, drafts.hasDraft else { return true }
        let seal = await draftSeal()
        var waits = false
        for file in drafts.files {
            let isElsewhere = drafts.isOwned(file, byOtherThan: self)
            guard let stored = drafts.read(file, seal: seal) else {
                waits = waits || !isElsewhere
                continue
            }
            guard !isProtectedTarget(stored.kind) else {
                drafts.remove(file)
                continue
            }
            // Another window has it on screen, or it is the text of this sheet.
            guard !isElsewhere, file != draftFile else { continue }
            guard textKind == nil else {
                waits = true
                continue
            }
            let wasPlain = drafts.holdsPlainDraft(file)
            draftFile = file
            drafts.claim(file, for: self)
            textKind = stored.kind
            draft = stored.text
            // A readable draft of before the vault was encrypted is encrypted at once, or removed without the key.
            if wasPlain { await persistDraft() }
        }
        return !waits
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
        if let draftFile {
            drafts?.remove(draftFile)
            drafts?.release(draftFile)
        }
        draftFile = nil
    }

    /// Notes are about to be protected: a draft that would go to them or their folder is deleted.
    func watchProtection() {
        guard drafts != nil else { return }
        _ = session.observeProtection { [weak self] paths in
            guard let self else { return }
            let folder = session.captureFolder + "/"
            guard paths.contains(where: { $0.hasPrefix(folder) }) else { return }
            discardStoredDraft()
            drafts?.remove()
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
