import Foundation
import LockKit
import PreviewKit
import VaultKit

// Protected attachments and the transition journal of a `VaultSession` (docs/16): what protecting a note does to its
// attachments, reading a protected attachment in memory, and finishing a transition that was interrupted.

/// The bytes of a protected attachment, or why there are none.
public enum ProtectedAttachmentContent: Sendable, Equatable {
    case data(Data)
    /// The session is locked: the attachment is shown as a placeholder.
    case locked
    case failed
}

/// The result of a transition job that runs off the main thread.
enum LockJobResult: Sendable {
    case journalFailed
    case done([(String, NoteLockOutcome)], AttachmentProtectionReport)
}

extension VaultSession {
    // MARK: - Journal

    var lockJournal: LockJournalStorage { LockJournalStorage(vaultRoot: vault.rootURL) }

    /// This device in the transition journal.
    var lockDeviceID: String {
        get { locks.journalDeviceID }
        set { locks.journalDeviceID = newValue }
    }

    /// The identity of this device in the journal (`[A-Za-z0-9_-]`); stable across launches.
    nonisolated static func persistentLockDeviceID() -> String {
        let key = "lockJournalDeviceID"
        if let stored = UserDefaults.standard.string(forKey: key), UUID(uuidString: stored) != nil { return stored }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    /// Writes the records of a transition (in chunks) before any file is touched: first the local in-flight mark,
    /// then the record that is synchronized. Throws when that is not possible, so nothing is changed.
    nonisolated static func beginTransitions(
        _ journal: LockJournalStorage, _ direction: LockJournalRecord.Direction, _ items: [LockJournalRecord.Item],
        device: String, now: Date
    ) throws -> [LockJournalRecord] {
        var records: [LockJournalRecord] = []
        for start in stride(from: 0, to: items.count, by: 1000) {
            let chunk = Array(items[start..<min(start + 1000, items.count)])
            let record = try LockJournalRecord.transition(direction, items: chunk, device: device, time: now)
            try journal.beginPending(record)
            try journal.append(record)
            records.append(record)
        }
        return records
    }

    /// The transition is done: the in-flight marks go and old records that every device has seen are removed.
    nonisolated static func finishTransitions(_ journal: LockJournalStorage, _ records: [LockJournalRecord]) {
        for record in records { journal.finishPending(id: record.id) }
        _ = try? journal.prune()
    }

    // MARK: - Planning

    /// What protecting `notes` would do to their attachments: the ones only these notes use (encrypted in place), the
    /// ones other notes link to as well (the dialog asks), and the ones too big to encrypt.
    public func attachmentPlan(forLocking notes: [String]) async -> AttachmentProtectionPlan {
        let vault = vault
        let tree = root
        return await OffMain.job { AttachmentProtection.planProtection(vault: vault, tree: tree, notes: notes) }.value
    }

    /// The same for every plain note in the folder `path` (and its subfolders).
    public func attachmentPlan(forLockingFolder path: String) async -> AttachmentProtectionPlan {
        guard let folder = root.item(at: path), folder.isFolder else { return AttachmentProtectionPlan() }
        let notes = AttachmentProtection.notes(in: folder, where: { !$0.isLocked }).map(\.id)
        return await attachmentPlan(forLocking: notes)
    }

    /// The names of the encrypted copies of the shared attachments: unique in the whole vault, in the folder of the
    /// original (`photo-2.jpg` next to `photo.jpg`).
    func copyNames(for shared: [SharedAttachment]) -> [String: String] {
        var taken = root.fileNames
        var names: [String: String] = [:]
        for attachment in shared {
            let name = VaultPath.name(of: attachment.path)
            let stem = (name as NSString).deletingPathExtension
            let fileExtension = (name as NSString).pathExtension
            let copy = AttachmentNaming.firstFree(stem: stem, fileExtension: fileExtension) { taken.contains($0) }
            taken.insert(VaultPath.folded(copy))
            names[attachment.path] = copy
        }
        return names
    }

    // MARK: - Running a transition (off the main thread)

    /// What a lock job needs, gathered on the main actor and handed to the background thread.
    struct LockJobInput: Sendable {
        var vault: Vault
        var tree: TreeItem
        var paths: [String]
        var plan: AttachmentProtectionPlan
        var choice: SharedAttachmentChoice
        var copyNames: [String: String]
        var key: LockPublicKey
        var session: LockSession?
        var device: String
    }

    /// What an unlock job needs.
    struct UnlockJobInput: Sendable {
        var vault: Vault
        var paths: [String]
        var release: [String]
        var issues: [AttachmentIssue]
        var session: LockSession
        var device: String
    }

    /// The journal items of a lock: the attachments (in place, or as a copy for a shared one), then the notes.
    nonisolated static func lockItems(_ job: LockJobInput) -> [LockJournalRecord.Item] {
        var items: [LockJournalRecord.Item] = job.plan.exclusive.map {
            .init(from: $0, to: LockedAttachment.protectedName(for: $0), isAttachment: true)
        }
        if job.choice == .copy {
            for shared in job.plan.shared {
                guard let name = job.copyNames[shared.path] else { continue }
                let target = VaultPath.join(VaultPath.parent(of: shared.path), name)
                items.append(
                    .init(
                        from: shared.path, to: LockedAttachment.protectedName(for: target), mode: .copy,
                        isAttachment: true))
            }
        }
        items += job.paths.map { .init(from: $0, to: $0 + "." + LockedFile.pathExtension) }
        return items
    }

    /// Makes the encrypted copies of the shared attachments and redirects the links of the notes to them.
    nonisolated static func copySharedAttachments(_ job: LockJobInput, into report: inout AttachmentProtectionReport) {
        var renames: [String: [String: String]] = [:]  // note -> attachment -> the name of its encrypted copy
        for shared in job.plan.shared {
            guard job.choice == .copy, let name = job.copyNames[shared.path] else {
                report.keptReadable.append(shared.path)
                continue
            }
            let copy = AttachmentProtection.encryptCopy(
                vault: job.vault, path: shared.path, copyName: name, key: job.key, session: job.session)
            switch copy {
            case .success(let copyPath):
                report.copies.append(copyPath)
                for note in job.paths where job.plan.links[note]?.contains(shared.path) == true {
                    renames[note, default: [:]][shared.path] = name
                }
            case .failure(let reason):
                report.keptReadable.append(shared.path)
                report.issues.append(AttachmentIssue(path: shared.path, reason: reason))
            }
        }
        for (note, map) in renames
        where !AttachmentProtection.redirectLinks(vault: job.vault, tree: job.tree, note: note, renames: map) {
            // The note keeps pointing to the readable original; the copy stays unused.
            report.keptReadable.append(contentsOf: map.keys)
            report.issues.append(contentsOf: map.keys.map { AttachmentIssue(path: $0, reason: .failed) })
        }
    }

    /// Encrypts the attachments of the notes, then the notes themselves. The attachments go first: when a note
    /// cannot be locked, nothing readable remains of what the user wanted protected. Writes the journal before the
    /// first file is changed.
    nonisolated static func runLock(_ job: LockJobInput) -> LockJobResult {
        let journal = LockJournalStorage(vaultRoot: job.vault.rootURL)
        let records: [LockJournalRecord]
        do {
            records = try beginTransitions(journal, .lock, lockItems(job), device: job.device, now: Date())
        } catch {
            return .journalFailed
        }
        var report = AttachmentProtectionReport()
        copySharedAttachments(job, into: &report)
        for path in job.plan.tooLarge { report.issues.append(AttachmentIssue(path: path, reason: .tooLarge)) }
        for path in job.plan.exclusive {
            let result = AttachmentProtection.encryptInPlace(
                vault: job.vault, path: path, key: job.key, session: job.session)
            switch result {
            case .success(let newPath): report.protected.append(newPath)
            case .failure(let reason): report.issues.append(AttachmentIssue(path: path, reason: reason))
            }
        }
        let outcomes = job.paths.map { ($0, encryptInPlace(vault: job.vault, path: $0, key: job.key)) }
        finishTransitions(journal, records)
        return .done(outcomes, report)
    }

    /// Decrypts the notes of `paths`, then the attachments only they use. The notes go first: an attachment never
    /// becomes readable while its note is still protected.
    nonisolated static func runUnlock(_ job: UnlockJobInput) -> LockJobResult {
        let journal = LockJournalStorage(vaultRoot: job.vault.rootURL)
        var items = job.paths.map {
            LockJournalRecord.Item(from: $0, to: String($0.dropLast(LockedFile.pathExtension.count + 1)))
        }
        for path in job.release {
            if let plain = LockedAttachment.plainPath(of: path) {
                items.append(.init(from: path, to: plain, isAttachment: true))
            }
        }
        let records: [LockJournalRecord]
        do {
            records = try beginTransitions(journal, .unlock, items, device: job.device, now: Date())
        } catch {
            return .journalFailed
        }
        let outcomes = job.paths.map { ($0, decryptInPlace(vault: job.vault, path: $0, session: job.session)) }
        var report = AttachmentProtectionReport()
        report.issues = job.issues
        for path in job.release {
            switch AttachmentProtection.decryptInPlace(vault: job.vault, path: path, session: job.session) {
            case .success(let plain): report.released.append(plain)
            case .failure(let reason): report.issues.append(AttachmentIssue(path: path, reason: reason))
            }
        }
        finishTransitions(journal, records)
        return .done(outcomes, report)
    }

    // MARK: - Reading a protected attachment

    /// The decrypted bytes of the protected attachment at `path` (`….n62lock`), in memory only: nothing is written to
    /// disk and nothing is cached.
    public func protectedAttachmentContent(at path: String) async -> ProtectedAttachmentContent {
        guard LockedAttachment.isProtected(VaultPath.name(of: path)) else { return .failed }
        guard let session = locks.currentSession else { return .locked }
        let vault = vault
        let data = await OffMain.job { AttachmentProtection.decrypted(vault: vault, path: path, session: session) }
            .value
        // The session may have been locked while the file was read: the text does not outlive it.
        guard locks.currentSession != nil, let data else { return locks.currentSession == nil ? .locked : .failed }
        return .data(data)
    }

    /// What the preview serves for a protected attachment (`PreviewController.protectedResourceLoader`).
    func previewResource(forProtectedAttachment path: String) async -> ProtectedResource {
        switch await protectedAttachmentContent(at: path) {
        case .data(let data): .data(data)
        case .locked: .locked
        case .failed: .failed
        }
    }

    // MARK: - Recovery

    /// The first scan of a vault: a lock transition the last run did not finish (a crash in the middle) is
    /// completed or rolled back before anything is shown.
    func reloadAfterRecovery() async {
        await reload()
        await recoverLockTransitions()
    }

    /// Finishes the transitions an earlier run began and did not end (a crash or a quit in the middle): an encrypted
    /// file that was written is checked and the plain one removed, or the unfinished encrypted file is dropped and
    /// written again. Unlock transitions need the key; without it the plain file that was just written is removed
    /// again, so the note stays protected. What cannot be finished now stays pending until the next unlock.
    func recoverLockTransitions() async {
        let journal = lockJournal
        guard !journal.pending().isEmpty else { return }
        let vault = vault
        let session = locks.currentSession
        locks.refresh()
        let key = try? locks.publicKey()
        let changed = await OffMain.job {
            Self.recoverPending(vault: vault, journal: journal, key: key, session: session)
        }.value
        if changed { await reload() }
    }

    nonisolated static func recoverPending(
        vault: Vault, journal: LockJournalStorage, key: LockPublicKey?, session: LockSession?
    ) -> Bool {
        var changed = false
        for record in journal.pending() {
            // The record may not have reached the journal (the crash came between the two writes).
            _ = try? journal.append(record)
            var unresolved = false
            for item in record.items where item.mode == .inPlace {
                let before = (
                    AttachmentProtection.regularFile(vault, item.from) != nil,
                    AttachmentProtection.regularFile(vault, item.to) != nil
                )
                let resolved =
                    record.direction == .lock
                    ? recoverLock(item, vault: vault, key: key, session: session)
                    : recoverUnlock(item, vault: vault, session: session)
                if !resolved { unresolved = true }
                let after = (
                    AttachmentProtection.regularFile(vault, item.from) != nil,
                    AttachmentProtection.regularFile(vault, item.to) != nil
                )
                if before != after { changed = true }
            }
            if !unresolved { journal.finishPending(id: record.id) }
        }
        return changed
    }

    /// `true` when the item is settled (finished or nothing left to do).
    private nonisolated static func recoverLock(
        _ item: LockJournalRecord.Item, vault: Vault, key: LockPublicKey?, session: LockSession?
    ) -> Bool {
        guard let from = AttachmentProtection.regularFile(vault, item.from) else { return true }
        if let to = AttachmentProtection.regularFile(vault, item.to) {
            // Both files exist: the plain one goes only when the encrypted one is proven to hold the same bytes.
            if let session, let plain = try? Data(contentsOf: from), let locked = try? Data(contentsOf: to) {
                let proven = (try? session.decrypt(locked)) == plain
                if proven { return (try? FileManager.default.removeItem(at: from)) != nil }
            }
            // Not proven (no key, or the encrypted file is incomplete): it is ours and the plain file is still
            // here, so it is dropped and written again.
            guard key != nil else { return false }
            guard (try? FileManager.default.removeItem(at: to)) != nil else { return false }
        }
        guard let key else { return false }
        if item.isAttachment {
            return
                (try? AttachmentProtection.encryptInPlace(vault: vault, path: item.from, key: key, session: session)
                .get())
                != nil
        }
        if case .success = encryptInPlace(vault: vault, path: item.from, key: key) { return true }
        return false
    }

    private nonisolated static func recoverUnlock(
        _ item: LockJournalRecord.Item, vault: Vault, session: LockSession?
    ) -> Bool {
        guard let from = AttachmentProtection.regularFile(vault, item.from) else { return true }
        if let to = AttachmentProtection.regularFile(vault, item.to) {
            if let session, let locked = try? Data(contentsOf: from), let plain = try? Data(contentsOf: to) {
                let proven = (try? session.decrypt(locked)) == plain
                if proven { return (try? FileManager.default.removeItem(at: from)) != nil }
            }
            // The plain file is the half-written one: back to protected.
            guard (try? FileManager.default.removeItem(at: to)) != nil else { return false }
        }
        guard let session else { return true }  // the note stays protected; nothing more to do without the key
        if item.isAttachment {
            return (try? AttachmentProtection.decryptInPlace(vault: vault, path: item.from, session: session).get())
                != nil
        }
        if case .success = decryptInPlace(vault: vault, path: item.from, session: session) { return true }
        return false
    }
}
