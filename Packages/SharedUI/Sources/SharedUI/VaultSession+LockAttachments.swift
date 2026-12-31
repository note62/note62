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
        vault: Vault, device: String, now: Date = Date(), covered: [String: [String]]? = nil,
        included: Set<String>? = nil, moved: [String: LockFileStamp]? = nil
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
                    record, existingTargets: Set(existing), operation: operation, part: records.count,
                    covered: covered, included: included?.sorted(), moved: moved)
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
    /// must not remove their readable copy for them. Returns the ids of the records whose withdrawal could not be
    /// written: their marks must stay (``finishTransitions(_:_:keeping:)``), so that the recovery writes it later.
    @discardableResult
    nonisolated static func cancelUnfinished(
        _ journal: LockJournalStorage, _ records: [LockJournalRecord], failed: Set<String>, device: String
    ) -> Set<String> {
        var unwritten = Set<String>()
        guard !failed.isEmpty else { return unwritten }
        for record in records where record.direction == .lock {
            let items = record.items.filter { $0.mode == .inPlace && failed.contains($0.from) }
            guard !items.isEmpty else { continue }
            guard
                let cancel = try? LockJournalRecord.cancel(
                    items, of: record.id, device: device, time: journal.causalTime()),
                RecoveryIO.append(journal, cancel)
            else {
                unwritten.insert(record.id)
                continue
            }
        }
        return unwritten
    }

    /// The transition is done: the in-flight marks go and old records that every device has seen are removed. A mark
    /// in `keeping` stays (its withdrawal is not published yet).
    nonisolated static func finishTransitions(
        _ journal: LockJournalStorage, _ records: [LockJournalRecord], keeping: Set<String> = []
    ) {
        for record in records where !keeping.contains(record.id) { journal.finishPending(id: record.id) }
        _ = try? journal.prune()
    }

    // MARK: - Planning

    /// What protecting `notes` would do to their attachments: the ones only these notes use (encrypted in place), the
    /// ones other notes link to as well (the dialog asks), and the ones too big to encrypt.
    public func attachmentPlan(forLocking notes: [String]) async -> AttachmentProtectionPlan {
        let vault = vault
        let tree = root
        let session = locks.currentSession
        return await OffMain.job {
            AttachmentProtection.planLocking(vault: vault, tree: tree, notes: notes, session: session)
        }.value
    }

    /// The same for every plain note in the folder `path` (and its subfolders).
    public func attachmentPlan(forLockingFolder path: String) async -> AttachmentProtectionPlan {
        guard let folder = root.item(at: path), folder.isFolder else { return AttachmentProtectionPlan() }
        let notes = AttachmentProtection.notes(in: folder, where: { !$0.isLocked }).map(\.id)
        let vault = vault
        let tree = root
        let session = locks.currentSession
        return await OffMain.job {
            let files = AttachmentProtection.readableFiles(in: path, of: tree)
            return AttachmentProtection.planLocking(
                vault: vault, tree: tree, notes: notes, files: files, folder: path, session: session)
        }.value
    }

    /// The names of the encrypted copies of the shared attachments: unique in the whole vault, in the folder of the
    /// original (`photo-2.jpg` next to `photo.jpg`).
    func copyNames(for plan: AttachmentProtectionPlan) -> [String: String] {
        var taken = root.fileNames.union(plan.placements.values.map { VaultPath.folded(VaultPath.name(of: $0)) })
        var names: [String: String] = [:]
        for attachment in plan.shared where plan.placements[attachment.path] == nil {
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
        /// How the attachments that move looked before anything was changed (``moveStamps(_:)``).
        var moved: [String: LockFileStamp] = [:]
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
        var items: [LockJournalRecord.Item] = []
        // An attachment that moves is a copy and an original encrypted in place, next to each other in one record: the
        // other devices find the copy when the original is gone.
        for path in job.plan.moving + job.plan.exclusive.filter({ job.plan.placements[$0] == nil }) {
            if let place = job.plan.placements[path] {
                items.append(
                    .init(
                        from: path, to: LockedAttachment.protectedName(for: place), mode: .copy, isAttachment: true))
            }
            items.append(.init(from: path, to: LockedAttachment.protectedName(for: path), isAttachment: true))
        }
        if job.choice == .copy {
            for shared in job.plan.shared where !job.plan.included.contains(shared.path) {
                guard let name = copyTarget(of: shared.path, in: job) else { continue }
                let target = AttachmentProtection.place(name, for: shared.path)
                items.append(
                    .init(
                        from: shared.path, to: LockedAttachment.protectedName(for: target), mode: .copy,
                        isAttachment: true))
            }
        }
        items += job.paths.map { .init(from: $0, to: $0 + "." + LockedFile.pathExtension) }
        return items
    }

    /// Makes the encrypted copies of the shared attachments, and of those that move into the folder of a journal, and
    /// redirects the links of the notes to them. Returns the copies of the moving ones: one that could not be made
    /// changes nothing, the attachment is encrypted where it is.
    nonisolated static func copyAttachments(
        _ job: LockJobInput, into report: inout AttachmentProtectionReport
    ) -> [String: String] {
        var moving: [String: String] = [:]
        var renames: [String: [String: String]] = [:]  // note -> attachment -> the name of its encrypted copy
        for path in job.plan.moving {
            guard let place = job.plan.placements[path],
                case .success(let copy) = AttachmentProtection.encryptFreshCopy(
                    vault: job.vault, path: path, copyName: place, key: job.key, session: job.session)
            else { continue }
            moving[path] = copy
            for note in job.paths where job.plan.links[note]?.contains(path) == true {
                renames[note, default: [:]][path] = place
            }
        }
        for shared in job.plan.shared {
            // A file a diagram includes is read by its own name: a copy would change nothing, it stays readable.
            guard job.choice == .copy, !job.plan.included.contains(shared.path),
                let name = copyTarget(of: shared.path, in: job)
            else {
                report.keptReadable.append(shared.path)
                continue
            }
            let copy = AttachmentProtection.encryptFreshCopy(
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
        for (note, map) in renames {
            let redirected = AttachmentProtection.redirectLinks(
                vault: job.vault, tree: job.tree, note: note, renames: map, whileLocking: true)
            if redirected { continue }
            // The note keeps pointing to the readable original; the copy stays unused.
            // One that was to move is encrypted where it is, and its link leads there.
            let readable = map.keys.filter { moving[$0] == nil }
            report.keptReadable.append(contentsOf: readable)
            report.issues.append(contentsOf: readable.map { AttachmentIssue(path: $0, reason: .failed) })
        }
        return moving
    }

    /// Encrypts the attachments of the notes, then the notes themselves. The attachments go first: when a note
    /// cannot be locked, nothing readable remains of what the user wanted protected. Writes the journal before the
    /// first file is changed.
    nonisolated static func runLock(_ job: LockJobInput) -> LockJobResult {
        let journal = LockJournalStorage(vaultRoot: job.vault.rootURL)
        // A note that changed since the plan (a new attachment link) is not locked on the old plan: nothing is
        // touched, the user starts again with a fresh plan.
        // Nor on an inventory that is not complete: an attachment may be used by a note in a folder that cannot be read.
        guard let before = freshTree(job) else {
            return .done(job.paths.map { ($0, .failure(.vaultNotFullyRead)) }, untouched(job, .incompleteInventory))
        }
        // Nor on a classification that is out of date: an attachment that another note links to now is not
        // exclusive any more (it would be taken away from that note without the offer of a copy).
        let stale = !AttachmentProtection.sharedNow(
            paths: job.plan.exclusive, vault: job.vault, tree: before, locking: job.paths
        ).isEmpty
        if stale || job.paths.contains(where: { !isCovered($0, by: job, tree: before) }) {
            return .done(
                job.paths.map { ($0, .failure(.sourceChanged($0))) },
                untouched(job, stale ? .sharedMeanwhile : .sourceChanged))
        }
        var job = job
        job.moved = moveStamps(job)
        let records: [LockJournalRecord]
        do {
            records = try beginTransitions(
                journal, .lock, lockItems(job), vault: job.vault, device: job.device, covered: job.plan.links,
                included: job.plan.included, moved: job.moved)
        } catch {
            return .journalFailed
        }
        return PublishWitness.$record.withValue(publishWitness(journal, records)) {
            performLock(job, journal: journal, records: records)
        }
    }

    /// The report of a run that changed nothing: without it a folder with no notes would look protected.
    private nonisolated static func untouched(
        _ job: LockJobInput, _ reason: AttachmentIssue.Reason
    ) -> AttachmentProtectionReport {
        var report = AttachmentProtectionReport()
        report.issues = job.plan.exclusive.map { AttachmentIssue(path: $0, reason: reason) }
        return report
    }

    nonisolated static func performLock(
        _ job: LockJobInput, journal: LockJournalStorage, records: [LockJournalRecord]
    ) -> LockJobResult {
        var report = AttachmentProtectionReport()
        var failed = Set<String>()
        let copies = copyAttachments(job, into: &report)
        report.keptReadable.append(contentsOf: job.plan.usedOutside)
        for path in job.plan.tooLarge { report.issues.append(AttachmentIssue(path: path, reason: .tooLarge)) }
        // Looked at again right before the files go (the copies and the redirects took a while): an attachment that
        // another note links to meanwhile stays readable and is reported, never encrypted away from that note.
        let fresh = freshTree(job)
        let sharedMeanwhile = fresh.map {
            AttachmentProtection.sharedNow(paths: job.plan.exclusive, vault: job.vault, tree: $0, locking: job.paths)
        }
        let leaving = leavingOriginals(copies, in: job, tree: fresh)
        for path in job.plan.exclusive {
            guard let sharedMeanwhile else {
                // The vault cannot be read completely any more: no attachment is taken away from a note that may use it.
                report.keptReadable.append(path)
                report.issues.append(AttachmentIssue(path: path, reason: .incompleteInventory))
                failed.insert(path)
                continue
            }
            if sharedMeanwhile.contains(path) {
                report.keptReadable.append(path)
                // Reported, so that the dialog does not say everything is protected.
                report.issues.append(AttachmentIssue(path: path, reason: .sharedMeanwhile))
                failed.insert(path)
                continue
            }
            let copy = leaving.contains(path) ? copies[path] : nil
            if let reason = encryptOriginal(path, copy: copy, in: job, into: &report) {
                report.issues.append(AttachmentIssue(path: path, reason: reason))
                failed.insert(path)
            }
        }
        // The same check right before the note goes: a link that appeared during the attachment work.
        let after = freshTree(job)
        let outcomes: [(String, NoteLockOutcome)] = job.paths.map { path in
            guard let after else { return (path, .failure(.vaultNotFullyRead)) }
            guard isCovered(path, by: job, tree: after) else { return (path, .failure(.sourceChanged(path))) }
            return (path, encryptInPlace(vault: job.vault, path: path, key: job.key))
        }
        for (path, outcome) in outcomes where (try? outcome.get()) == nil { failed.insert(path) }
        // A withdrawal that could not be written keeps its mark: the recovery writes it later.
        let unwritten = cancelUnfinished(journal, records, failed: failed, device: job.device)
        finishTransitions(journal, records, keeping: unwritten)
        return .done(outcomes, report)
    }

    /// The vault as it is now: a file that appeared after the plan (and its link) is known to the check. `nil` when it
    /// cannot be read completely and the plan has attachments to decide about: who uses them cannot be told, so
    /// nothing is decided on the tree of the plan. A plan without attachments has nothing to decide.
    private nonisolated static func freshTree(_ job: LockJobInput) -> TreeItem? {
        if case .success(let tree) = scanInventory(job.vault) { return tree }
        return job.plan.isEmpty && job.plan.links.values.allSatisfy(\.isEmpty) ? job.tree : nil
    }

    private nonisolated static func isCovered(_ path: String, by job: LockJobInput, tree: TreeItem) -> Bool {
        AttachmentProtection.note(path, isCoveredBy: job.plan, vault: job.vault, tree: tree)
    }

    /// Remembers, for the transition that owns the target `path`, how the file looked when it was written.
    nonisolated static func publishWitness(
        _ journal: LockJournalStorage, _ records: [LockJournalRecord]
    ) -> @Sendable (String, URL) -> Void {
        { path, file in
            let wanted = VaultPath.normalized(path)
            for record in records {
                if let item = record.items.first(where: { VaultPath.normalized($0.to) == wanted }) {
                    journal.recordPublished(id: record.id, path: item.to, file: file)
                    return
                }
            }
        }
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
        return PublishWitness.$record.withValue(publishWitness(journal, records)) {
            performUnlock(job, journal: journal, records: records)
        }
    }

    private nonisolated static func performUnlock(
        _ job: UnlockJobInput, journal: LockJournalStorage, records: [LockJournalRecord]
    ) -> LockJobResult {
        let outcomes = job.paths.map { ($0, decryptInPlace(vault: job.vault, path: $0, session: job.session)) }
        var report = AttachmentProtectionReport()
        report.issues = job.issues
        // An attachment becomes readable only when every note of this job that links to it is plain now: a note that
        // stayed protected (its plain name is taken, the text changed meanwhile) still needs it encrypted.
        let plain = Set(outcomes.filter { (try? $0.1.get()) != nil }.map { VaultPath.normalized($0.0) })
        // Another protected note may have got a link to one of them since the plan was made (it stays open and
        // editable): the links are read again now, and what cannot be checked stays encrypted. Only the notes that
        // became plain are left out: one that stayed protected is read as well, it may need the attachment.
        let tree: TreeItem? = if case .success(let scanned) = scanInventory(job.vault) { scanned } else { nil }
        let referenced = tree.flatMap {
            AttachmentProtection.stillReferenced(
                vault: job.vault, tree: $0, releasing: job.paths.filter { plain.contains(VaultPath.normalized($0)) },
                session: job.session)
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
        guard let session = session(for: path) else { return .locked }
        let vault = vault
        let data = await OffMain.job { AttachmentProtection.decrypted(vault: vault, path: path, session: session) }
            .value
        // The session may have been locked, or the journal closed, while the file was read: the text does not
        // outlive it.
        guard self.session(for: path) != nil else { return .locked }
        if data != nil { items.shownAttachments.insert(JournalGate.comparable(path)) }
        return data.map { .data($0) } ?? .failed
    }

    /// What a page of this vault loads protected files with; it holds no key and no session.
    public var protectedResourceLoader: ProtectedResourceLoader {
        { [weak self] path in
            guard let self else { return .failed }
            return await self.previewResource(forProtectedAttachment: path)
        }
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
        // The files the recovery may change are held like in a regular locking: a save from an open editor (of any
        // window) finishes first or is refused, so it is never removed with the plain file or recreates it.
        let held = Set(
            journal.pending().flatMap { $0.record.items.flatMap { [$0.from, $0.to] } }.map(VaultPath.normalized))
        vault.lockGate.begin(held)
        let result = await OffMain.job {
            vault.lockGate.waitForWriters(of: held)
            return Self.recoverPending(vault: vault, journal: journal, key: key, session: session)
        }.value
        await forgetVersionsAfterRecovery(of: held)
        vault.lockGate.end(held)
        if result.changed { await reload() }
        if result.kept.isEmpty, let uncovered = result.uncovered.first {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: uncovered),
                message: String(
                    localized: """
                        Protecting a note was interrupted and did not finish: an attachment was added or is now used in \
                        another note too, so the note stays as it is.
                        """
                ))
        }
        if let readable = result.readable.first {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: readable),
                message: String(
                    localized: """
                        Protecting a note was interrupted and this attachment could not be encrypted, so it stays \
                        readable. To try again, protect the note with a password. If it is protected already, remove \
                        its protection first.
                        """
                ))
        }
        if let kept = result.kept.first {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: kept),
                message: String(
                    localized:
                        "A change that was interrupted left this file next to its counterpart. It was kept as it is."))
        }
    }
}
