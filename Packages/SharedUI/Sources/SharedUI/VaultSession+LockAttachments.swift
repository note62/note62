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
        vault: Vault, device: String, now: Date = Date()
    ) throws -> [LockJournalRecord] {
        var records: [LockJournalRecord] = []
        let time = journal.causalTime(now: now)
        let operation = UUID().uuidString.lowercased()
        let size = journal.chunkSize
        do {
            for start in stride(from: 0, to: items.count, by: size) {
                let chunk = Array(items[start..<min(start + size, items.count)])
                let record = try LockJournalRecord.transition(direction, items: chunk, device: device, time: time)
                // What exists already is not made by this transition: the crash recovery must never remove it.
                let existing = chunk.filter { AttachmentProtection.regularFile(vault, $0.to) != nil }.map(\.to)
                try journal.beginPending(
                    record, existingTargets: Set(existing), operation: operation, part: records.count)
                records.append(record)  // the mark is there from now on, the record may or may not be
                try journal.append(record)
            }
        } catch {
            // Nothing was changed yet, so what the earlier chunks wrote must not outlive the failure: neither the
            // mark (the recovery would carry the transition out) nor the record (other devices would act on it).
            for record in records {
                journal.discard(record)
                journal.finishPending(id: record.id)
            }
            throw error
        }
        return records
    }

    /// Withdraws the items of a lock that did not finish (the target existed, the source changed): the other devices
    /// must not remove their readable copy for them.
    nonisolated static func cancelUnfinished(
        _ journal: LockJournalStorage, _ records: [LockJournalRecord], failed: Set<String>, device: String
    ) {
        guard !failed.isEmpty else { return }
        for record in records where record.direction == .lock {
            let items = record.items.filter { $0.mode == .inPlace && failed.contains($0.from) }
            guard !items.isEmpty,
                let cancel = try? LockJournalRecord.cancel(
                    items, of: record.id, device: device, time: journal.causalTime())
            else { continue }
            _ = try? journal.append(cancel)
        }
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
        /// The notes that link to each attachment of `release`.
        var owners: [String: [String]] = [:]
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
        // A note that changed since the plan (a new attachment link) is not locked on the old plan: nothing is
        // touched, the user starts again with a fresh plan.
        let before = freshTree(job)
        // Nor on a classification that is out of date: an attachment that another note links to now is not
        // exclusive any more (it would be taken away from that note without the offer of a copy).
        let stale = !AttachmentProtection.sharedNow(
            paths: job.plan.exclusive, vault: job.vault, tree: before, locking: job.paths
        ).isEmpty
        if stale || job.paths.contains(where: { !isCovered($0, by: job, tree: before) }) {
            return .done(job.paths.map { ($0, .failure(.sourceChanged($0))) }, AttachmentProtectionReport())
        }
        let records: [LockJournalRecord]
        do {
            records = try beginTransitions(
                journal, .lock, lockItems(job), vault: job.vault, device: job.device)
        } catch {
            return .journalFailed
        }
        var report = AttachmentProtectionReport()
        var failed = Set<String>()
        copySharedAttachments(job, into: &report)
        for path in job.plan.tooLarge { report.issues.append(AttachmentIssue(path: path, reason: .tooLarge)) }
        // Looked at again right before the files go (the copies and the redirects took a while): an attachment that
        // another note links to meanwhile stays readable and is reported, never encrypted away from that note.
        let sharedMeanwhile = AttachmentProtection.sharedNow(
            paths: job.plan.exclusive, vault: job.vault, tree: freshTree(job), locking: job.paths)
        for path in job.plan.exclusive {
            if sharedMeanwhile.contains(path) {
                report.keptReadable.append(path)
                failed.insert(path)
                continue
            }
            let result = AttachmentProtection.encryptInPlace(
                vault: job.vault, path: path, key: job.key, session: job.session)
            switch result {
            case .success(let newPath): report.protected.append(newPath)
            case .failure(let reason):
                report.issues.append(AttachmentIssue(path: path, reason: reason))
                failed.insert(path)
            }
        }
        // The same check right before the note goes: a link that appeared during the attachment work.
        let after = freshTree(job)
        let outcomes: [(String, NoteLockOutcome)] = job.paths.map { path in
            guard isCovered(path, by: job, tree: after) else { return (path, .failure(.sourceChanged(path))) }
            return (path, encryptInPlace(vault: job.vault, path: path, key: job.key))
        }
        for (path, outcome) in outcomes where (try? outcome.get()) == nil { failed.insert(path) }
        cancelUnfinished(journal, records, failed: failed, device: job.device)
        finishTransitions(journal, records)
        return .done(outcomes, report)
    }

    /// The vault as it is now: a file that appeared after the plan (and its link) is known to the check. When the
    /// scan fails the tree of the plan is all there is.
    private nonisolated static func freshTree(_ job: LockJobInput) -> TreeItem {
        if case .success(let tree) = scanAll(job.vault) { return tree }
        return job.tree
    }

    private nonisolated static func isCovered(_ path: String, by job: LockJobInput, tree: TreeItem) -> Bool {
        AttachmentProtection.note(path, isCoveredBy: job.plan, vault: job.vault, tree: tree)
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
            records = try beginTransitions(journal, .unlock, items, vault: job.vault, device: job.device)
        } catch {
            return .journalFailed
        }
        let outcomes = job.paths.map { ($0, decryptInPlace(vault: job.vault, path: $0, session: job.session)) }
        var report = AttachmentProtectionReport()
        report.issues = job.issues
        // An attachment becomes readable only when every note of this job that links to it is plain now: a note that
        // stayed protected (its plain name is taken, the text changed meanwhile) still needs it encrypted.
        let plain = Set(outcomes.filter { (try? $0.1.get()) != nil }.map { VaultPath.normalized($0.0) })
        // Another protected note may have got a link to one of them since the plan was made (it stays open and
        // editable): the links are read again now, and what cannot be checked stays encrypted.
        let tree: TreeItem? = if case .success(let scanned) = scanAll(job.vault) { scanned } else { nil }
        let referenced = tree.flatMap {
            AttachmentProtection.stillReferenced(
                vault: job.vault, tree: $0, releasing: job.paths, session: job.session)
        }
        for path in job.release {
            let owners = job.owners[path] ?? []
            guard referenced?.contains(path) == false else {
                report.issues.append(AttachmentIssue(path: path, reason: .failed))
                continue
            }
            guard owners.allSatisfy({ plain.contains(VaultPath.normalized($0)) }) else {
                report.issues.append(AttachmentIssue(path: path, reason: .failed))
                continue
            }
            switch AttachmentProtection.decryptInPlace(vault: job.vault, path: path, session: job.session) {
            case .success(let released): report.released.append(released)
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

    /// Runs a lock transition after a recovery that is going on (in this window, in another window of the vault or
    /// in another process), and tells every recovery not to touch it: the hold is on the vault, not on this window.
    func runningTransition<T: Sendable>(_ body: () async -> T) async -> T {
        await locks.recovery?.value
        let journal = lockJournal
        let hold = await OffMain.job { journal.holdTransition() }.value
        defer { hold?.release() }
        return await body()
    }

    /// Finishes the transitions an earlier run began and did not end (a crash or a quit in the middle): an encrypted
    /// file that was written is checked and the plain one removed, or the unfinished encrypted file is dropped and
    /// written again. Unlock transitions need the key; without it the plain file that was just written is removed
    /// again, so the note stays protected. What cannot be finished now stays pending until the next unlock.
    /// A file the transition did not create is never removed: it is kept and reported.
    func recoverLockTransitions() async {
        guard locks.recovery == nil, !lockJournal.pending().isEmpty else { return }
        let task = Task { await performRecovery() }
        locks.recovery = task
        await task.value
        locks.recovery = nil
    }

    private func performRecovery() async {
        let journal = lockJournal
        // A transition that runs now (here, in another window or in another process) has its in-flight mark on
        // purpose; it is not a leftover. The hold is exclusive: no transition begins while the recovery works.
        guard let hold = await OffMain.job({ journal.holdRecovery() }).value else { return }
        defer { hold.release() }
        guard !journal.pending().isEmpty else { return }  // settled by another recovery while this one waited
        let vault = vault
        let session = locks.currentSession
        locks.refresh()
        let key = try? locks.publicKey()
        let result = await OffMain.job {
            Self.recoverPending(vault: vault, journal: journal, key: key, session: session)
        }.value
        if result.changed { await reload() }
        if let kept = result.kept.first {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: kept),
                message: String(
                    localized:
                        "A change that was interrupted left this file next to its counterpart. It was kept as it is."))
        }
    }

    struct RecoveryResult: Sendable {
        var changed = false
        /// Files the interrupted transition did not create and that stand in its way: they are kept.
        var kept: [String] = []
    }

    private enum RecoveredItem {
        case settled
        case unresolved
        case kept(String)
    }

    nonisolated static func recoverPending(
        vault: Vault, journal: LockJournalStorage, key: LockPublicKey?, session: LockSession?
    ) -> RecoveryResult {
        var result = RecoveryResult()
        let marks = journal.pending()
        var resumed = Set<String>()  // operations whose copies were made
        for mark in marks {
            let record = mark.record
            let existing = Set(mark.existingTargets)
            // The parts of one operation (a large one is split into several records) are recovered together: a copy
            // and the notes that link to it may be in different parts.
            let group = marks.filter { mark.operation != nil && $0.operation == mark.operation }
            let operation = group.isEmpty ? [mark] : group
            // The record may not have reached the journal (the crash came between the two writes).
            _ = try? journal.append(record)
            var unresolved = false
            if record.direction == .lock, operation.contains(where: { $0.record.items.contains { $0.mode == .copy } }) {
                // The copies and the redirected links come before any note of the operation is locked, as in
                // `runLock`.
                guard let key else { continue }  // stays pending until the key can be read
                if resumed.insert(mark.operation ?? record.id).inserted {
                    resumeCopies(operation, vault: vault, key: key, session: session)
                }
            }
            for item in record.items where item.mode == .inPlace {
                let before = (
                    AttachmentProtection.regularFile(vault, item.from) != nil,
                    AttachmentProtection.regularFile(vault, item.to) != nil
                )
                let ours = !existing.contains(item.to)
                // An attachment is released only once the notes of its operation are plain: a note that stayed
                // protected needs it encrypted, so it is left as it is.
                if record.direction == .unlock, item.isAttachment, hasProtectedNote(operation, vault: vault) {
                    continue
                }
                let outcome =
                    record.direction == .lock
                    ? recoverLock(item, ours: ours, vault: vault, key: key, session: session)
                    : recoverUnlock(item, ours: ours, vault: vault, session: session)
                switch outcome {
                case .settled: break
                case .unresolved: unresolved = true
                case .kept(let path): result.kept.append(path)
                }
                let after = (
                    AttachmentProtection.regularFile(vault, item.from) != nil,
                    AttachmentProtection.regularFile(vault, item.to) != nil
                )
                if before != after { result.changed = true }
            }
            if !unresolved { journal.finishPending(id: record.id) }
        }
        return result
    }

    /// A lock that was interrupted before the encrypted copies of the shared attachments were made, or before the
    /// links of the notes were redirected to them: the copies are made now and the notes that are still plain are
    /// redirected, so the notes are not locked with links to the readable originals. Idempotent (a link that was
    /// redirected already points to nothing that is renamed). A copy that was there before the transition is not
    /// ours and is left alone, and so is an original that cannot be copied: it stays readable, as when the user
    /// keeps it so.
    private nonisolated static func resumeCopies(
        _ operation: [LockPendingMark], vault: Vault, key: LockPublicKey, session: LockSession?
    ) {
        guard case .success(let tree) = scanAll(vault) else { return }
        // The notes of the whole operation, whichever part they are in.
        let notes = operation.flatMap { $0.record.items }.filter { !$0.isAttachment && $0.mode == .inPlace }.map(\.from)
        for mark in operation {
            let existing = Set(mark.existingTargets)
            for item in mark.record.items where item.mode == .copy && !existing.contains(item.to) {
                guard AttachmentProtection.regularFile(vault, item.from) != nil,
                    let plainCopy = LockedAttachment.plainPath(of: item.to)
                else { continue }
                let copyName = VaultPath.name(of: plainCopy)
                if AttachmentProtection.regularFile(vault, item.to) == nil {
                    let made = AttachmentProtection.encryptCopy(
                        vault: vault, path: item.from, copyName: copyName, key: key, session: session)
                    guard case .success = made else { continue }
                }
                for note in notes where AttachmentProtection.regularFile(vault, note) != nil {
                    _ = AttachmentProtection.redirectLinks(
                        vault: vault, tree: tree, note: note, renames: [item.from: copyName])
                }
            }
        }
    }

    /// Whether a note of the unlock operation is still encrypted on disk.
    private nonisolated static func hasProtectedNote(_ operation: [LockPendingMark], vault: Vault) -> Bool {
        operation.contains { mark in
            mark.record.items.contains { !$0.isAttachment && AttachmentProtection.regularFile(vault, $0.from) != nil }
        }
    }

    private nonisolated static func removeFile(_ url: URL) -> Bool {
        (try? FileManager.default.removeItem(at: url)) != nil
    }

    private nonisolated static func recoverLock(
        _ item: LockJournalRecord.Item, ours: Bool, vault: Vault, key: LockPublicKey?, session: LockSession?
    ) -> RecoveredItem {
        guard let from = AttachmentProtection.regularFile(vault, item.from) else { return .settled }
        if let to = AttachmentProtection.regularFile(vault, item.to) {
            // Both files exist: the plain one goes only when the encrypted one is proven to hold the same bytes.
            if let session, let plain = try? Data(contentsOf: from), let locked = try? Data(contentsOf: to) {
                let proven = (try? session.decrypt(locked)) == plain
                if proven { return removeFile(from) ? .settled : .unresolved }
            }
            // Not proven. An encrypted file that was there before the transition is not ours (it may come from
            // another device): both files stay and the user is told.
            guard ours else { return .kept(item.to) }
            // It is ours and the plain file is still here, so it is dropped and written again.
            guard key != nil, removeFile(to) else { return .unresolved }
        }
        guard let key else { return .unresolved }
        if item.isAttachment {
            let done = try? AttachmentProtection.encryptInPlace(
                vault: vault, path: item.from, key: key, session: session
            ).get()
            return done != nil ? .settled : .unresolved
        }
        if case .success = encryptInPlace(vault: vault, path: item.from, key: key) { return .settled }
        return .unresolved
    }

    private nonisolated static func recoverUnlock(
        _ item: LockJournalRecord.Item, ours: Bool, vault: Vault, session: LockSession?
    ) -> RecoveredItem {
        guard let from = AttachmentProtection.regularFile(vault, item.from) else { return .settled }
        if let to = AttachmentProtection.regularFile(vault, item.to) {
            if let session, let locked = try? Data(contentsOf: from), let plain = try? Data(contentsOf: to) {
                let proven = (try? session.decrypt(locked)) == plain
                if proven { return removeFile(from) ? .settled : .unresolved }
            }
            // A plain file that was there before is not ours (a newer text the unlock refused to replace): it
            // stays. Only the file this transition wrote and did not finish is taken back.
            guard ours else { return .kept(item.to) }
            guard removeFile(to) else { return .unresolved }
        }
        guard let session else { return .settled }  // the note stays protected; nothing more to do without the key
        if item.isAttachment {
            let done = try? AttachmentProtection.decryptInPlace(vault: vault, path: item.from, session: session).get()
            return done != nil ? .settled : .unresolved
        }
        if case .success = decryptInPlace(vault: vault, path: item.from, session: session) { return .settled }
        return .unresolved
    }
}
