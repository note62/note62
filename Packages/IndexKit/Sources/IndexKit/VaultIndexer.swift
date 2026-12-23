import Foundation
import GRDB
import VaultKit

/// A task id that an app passes directly (docs/07: "Úpravy z aplikace ID předávají přímo"). After the app edits a
/// note it tells the indexer which task is on which line now; the guess by text only applies to other changes.
public struct TaskIdentityHint: Sendable, Hashable {
    public var notePath: String
    /// 0-based line the task is on after the edit.
    public var line: Int
    public var taskID: String

    public init(notePath: String, line: Int, taskID: String) {
        self.notePath = notePath
        self.line = line
        self.taskID = taskID
    }
}

/// Reads the files of a vault and keeps a ``VaultIndex`` up to date. One indexer per vault and process: it is the
/// only writer of the database.
///
/// A run compares the disk with the index (by mtime and size, and by the SHA-256 of the content of files whose
/// mtime or size changed), removes what is gone, then reads, parses and writes the changed notes in batches. Each
/// batch is one transaction, so readers always see a consistent index, and a run that is cancelled or fails stops
/// between batches; the next run continues where it stopped. Parsing runs on a few tasks at once.
///
/// Runs never overlap: a run that starts while another one is in progress waits.
///
/// ```swift
/// let indexer = VaultIndexer(vault: vault, index: index)
/// let watcher = vault.makeWatcher()
/// let stream = try watcher.startStream()          // armed before the first scan, so no change is lost
/// try await indexer.sync()                         // compares the whole vault
/// Task { await indexer.follow(stream) }            // then follows the changes
/// ```
public actor VaultIndexer {
    public struct Configuration: Sendable {
        /// Notes per transaction.
        public var batchSize = 200
        /// Notes parsed at the same time.
        public var concurrency = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        /// How long the identity of a removed note and of removed tasks is kept for a move that arrives as a
        /// removal and a later creation (seconds).
        public var identityLifetime: TimeInterval = 3600
        public var clock: @Sendable () -> Date = { Date() }

        public init() {}
    }

    struct DiskItem: Sendable {
        var path: String
        var isNote: Bool
        var size: Int
        var mtime: Double
        /// `false`: the content is not on this device. The record of the file stays as it is, nothing is read.
        var isDownloaded = true
    }

    struct NoteRecord: Sendable {
        var rowID: Int64
        var path: String
        var pathKey: String
        var mtime: Double
        var size: Int
        var hash: String
        var fold: String
        /// Found by the folded path only: the same name in other letter case than the region says.
        var foldOnly = false
    }

    struct AttachmentRecord: Sendable {
        var path: String
        var pathKey: String
        var mtime: Double
        var size: Int
        var fold: String
        var foldOnly = false
    }

    struct IssueRecord: Sendable {
        var pathKey: String
        var kind: String
        var mtime: Double
        var size: Int
    }

    struct Snapshot: Sendable {
        var notes: [NoteRecord] = []
        var attachments: [AttachmentRecord] = []
        var issues: [IssueRecord] = []
    }

    struct WorkItem: Sendable {
        var item: DiskItem
        var existingHash: String?
    }

    let vault: Vault
    private let index: VaultIndex
    let configuration: Configuration
    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pendingHints: [String: [Int: String]] = [:]
    /// Hints that are only valid for a note with this content hash (set after a rewrite of links).
    private var hintGuards: [String: String] = [:]
    private var forcedUIDs: [String: String] = [:]
    /// Names in the folders looked at during the current run (for the spelling on the disk).
    private var directoryNames: [String: [String]] = [:]

    public init(vault: Vault, index: VaultIndex, configuration: Configuration = Configuration()) {
        self.vault = vault
        self.index = index
        self.configuration = configuration
    }

    // MARK: Public API

    /// Compares the whole vault with the index and brings the index up to date.
    ///
    /// - Parameters:
    ///   - progress: called after the scan and after every batch of notes (from the indexer's tasks, not the main
    ///     thread), so the caller can show how far the run is. The calls are cheap; throttle what they update.
    ///   - deep: also reads every note whose mtime and size did not change and compares its hash. Without
    ///   it an edit that keeps both (to the resolution of the file system) is not noticed.
    /// - Throws: `CancellationError` (the work done so far stays, it is consistent), ``IndexError`` or a
    ///   `VaultError` when the vault folder cannot be read. Problems with single files are ``IndexIssue``s.
    @discardableResult
    public func sync(
        deep: Bool = false, progress: (@Sendable (IndexProgress) -> Void)? = nil
    ) async throws -> IndexReport {
        try await run(regions: [Region(path: "", subtree: true)], deep: deep, progress: progress)
    }

    /// Brings the index up to date after the changes a ``VaultWatcher`` reported. Events say where to look: the
    /// disk is checked, not the kind of the event.
    @discardableResult
    public func apply(
        _ changes: [VaultChange], progress: (@Sendable (IndexProgress) -> Void)? = nil
    ) async throws -> IndexReport {
        var regions: [Region] = []
        for change in changes {
            switch change {
            case .rescan: regions.append(Region(path: "", subtree: true))
            case .subtreeChanged(let path): regions.append(Region(path: path, subtree: true))
            case .changed(let path): regions.append(Region(path: path, subtree: false))
            }
        }
        guard !regions.isEmpty else { return IndexReport() }
        return try await run(regions: regions, deep: false, progress: progress)
    }

    /// Applies the batches of a watcher stream until the stream ends or the task is cancelled. A failed run is
    /// reported to `onReport` and the next batch is tried (a lost `rescan` is repaired by the next ``sync(deep:)``).
    ///
    /// The batches that arrive while a run is in progress (a big folder copied into the vault arrives as hundreds
    /// of events) are merged and applied by one run, so the vault is not compared again for every event.
    /// - Parameter onProgress: the progress of every run; `nil` is passed when the queue became empty.
    public func follow(
        _ changes: AsyncStream<[VaultChange]>, onReport: (@Sendable (Result<IndexReport, Error>) -> Void)? = nil,
        onProgress: (@Sendable (IndexProgress?) -> Void)? = nil
    ) async {
        let queue = ChangeQueue()
        let reader = Task {
            for await batch in changes { await queue.add(batch) }
            await queue.finish()
        }
        defer { reader.cancel() }
        while let batch = await queue.next() {
            if Task.isCancelled { return }
            do {
                let report = try await apply(batch, progress: onProgress)
                onReport?(.success(report))
            } catch is CancellationError {
                return
            } catch {
                onReport?(.failure(error))
            }
            if await queue.isEmpty { onProgress?(nil) }
        }
    }

    /// Tells the index that the app moved or renamed a note or a folder, so the notes keep their identity even when
    /// the content changed as well. The files must already be at `to`. Runs the update for both paths.
    @discardableResult
    public func recordMove(from: String, to: String) async throws -> IndexReport {
        let fromKey = Keys.path(from)
        let region = Region(path: from, subtree: true)
        let records = try await index.read { db -> [(uid: String, path: String)] in
            let (condition, arguments) = region.sqlCondition(column: "path_key")
            return try Row.fetchAll(db, sql: "SELECT uid, path FROM notes WHERE \(condition)", arguments: arguments)
                .map { ($0["uid"], $0["path"]) }
        }
        let fromCount = VaultPath.components(fromKey).count
        var mapped: [String] = []
        for record in records {
            let rest = VaultPath.components(record.path).dropFirst(fromCount)
            let newPath = ([to] + rest).joined(separator: "/")
            forcedUIDs[Keys.path(newPath)] = record.uid
            mapped.append(Keys.path(newPath))
        }
        defer { for key in mapped { forcedUIDs[key] = nil } }
        var isDirectory: ObjCBool = false
        let isFolder =
            (try? vault.url(for: to)).map {
                FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) && isDirectory.boolValue
            } ?? false
        return try await run(
            regions: [Region(path: from, subtree: isFolder), Region(path: to, subtree: isFolder)], deep: false)
    }

    /// Tells the index which notes ``LinkRefactor/apply(_:)`` rewrote, so that their tasks keep their ids although
    /// the text of a task changed (`Read [[Old]]` became `Read [[New]]`). Call it before indexing the notes, with
    /// the receipt of the operation (also for the notes that moved).
    public func recordRewrites(_ receipt: LinkChangeReceipt) async throws {
        for note in receipt.editedNotes {
            try await rememberTaskIDs(in: Region(path: note.before, subtree: false), newPath: note.after)
            hintGuards[Keys.path(note.after)] = note.contentHash
        }
    }

    /// The tasks of a note (by the index as it is now) get their ids as hints for the note at `newPath`. A rewrite of
    /// links keeps the lines, so the line identifies the task, but only while the note is the text the rewrite wrote:
    /// the hints are dropped when the note is indexed with another content (``hintGuards``).
    private func rememberTaskIDs(in region: Region, newPath: String) async throws {
        let rows = try await index.read { db -> [TaskIdentityHint] in
            let (condition, arguments) = region.sqlCondition(column: "n.path_key")
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT n.path, t.line, t.task_id FROM tasks t JOIN notes n ON n.id = t.note_id WHERE \(condition)
                    """, arguments: arguments
            ).map { TaskIdentityHint(notePath: $0["path"], line: $0["line"], taskID: $0["task_id"]) }
        }
        for row in rows where !row.taskID.contains("^") {
            pendingHints[Keys.path(newPath), default: [:]][row.line] = row.taskID
        }
    }

    /// Remembers task ids the app passes for the next time the note is indexed.
    public func expect(_ hints: [TaskIdentityHint]) {
        for hint in hints { pendingHints[Keys.path(hint.notePath), default: [:]][hint.line] = hint.taskID }
    }

    // MARK: Run

    private func acquire() async {
        if running {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            running = true
        }
    }

    private func release() {
        if waiters.isEmpty { running = false } else { waiters.removeFirst().resume() }
    }

    private struct Listing: Sendable {
        var region: Region
        var items: [DiskItem] = []
        var issues: [IndexIssue] = []
    }

    /// What differs between the disk and the index.
    struct Difference: Sendable {
        var removeNotes: [Int64] = []
        var removeAttachments: [String] = []
        var upsertAttachments: [DiskItem] = []
        var work: [WorkItem] = []
        var staleIssues: [String] = []
    }

    private func run(
        regions requested: [Region], deep: Bool, progress: (@Sendable (IndexProgress) -> Void)? = nil
    ) async throws -> IndexReport {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        try vault.verifyRoot()
        directoryNames = [:]
        defer { directoryNames = [:] }
        let started = configuration.clock()
        let now = started.timeIntervalSince1970

        progress?(IndexProgress(phase: .scanning))
        // 1. The disk and the index, restricted to the regions.
        var disk: [String: DiskItem] = [:]
        var listings: [Listing] = []
        for region in Self.minimized(requested) {
            let listing = try list(region)
            for item in listing.items { disk[Keys.path(item.path)] = item }
            listings.append(listing)
        }
        let regions = Self.minimized(listings.map(\.region))
        let snapshot = try await index.read { db in try Self.snapshot(db, regions: regions) }
        // An index from before the chunks (docs/17) reads every note again, once: a run of the whole vault does it.
        var backfill = false
        if regions.contains(where: \.isRoot) {
            backfill = try await index.read { db in
                try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'chunksPending'") != nil
            }
        }

        // 2. Removals, files and folder issues in one transaction.
        try vault.verifyRoot()  // the vault must still be the folder it was when the disk was read
        let unreadable = listings.flatMap(\.issues).filter { $0.kind == .unreadable }.map(\.path)
        var difference = Self.difference(
            disk: disk, snapshot: snapshot, deep: deep || backfill, unreadable: unreadable
        ) { path in
            self.canonicalPath(path).map { $0.unicodeScalars.elementsEqual(path.unicodeScalars) } ?? false
        }
        // Without the old hash the note is parsed and written even though its content did not change.
        if backfill { difference.work = difference.work.map { WorkItem(item: $0.item, existingHash: nil) } }
        // (a note and the file of the same name in another letter case are one file on a case-insensitive volume)
        var report = IndexReport()
        let removals = try await removalTransaction(difference, listings: listings, now: now)
        merge(&report, removals.report)

        // 3. Notes in batches: read and parse outside the database, write in one transaction per batch.
        let size = max(1, configuration.batchSize)
        let total = difference.work.count
        progress?(IndexProgress(phase: .writing, processed: 0, total: total, problems: report.problems))
        for start in stride(from: 0, to: total, by: size) {
            try Task.checkCancellation()
            let batch = Array(difference.work[start..<min(start + size, total)])
            let state = try await writeBatch(batch, now: now)
            merge(&report, state.report)
            progress?(
                IndexProgress(
                    phase: .writing, processed: start + batch.count, total: total, problems: report.problems))
        }

        if backfill {
            try await index.write { db in try db.run("DELETE FROM meta WHERE key = 'chunksPending'") }
        }

        // 4. A task cut from one note and pasted into another keeps its id (also when an earlier run was cancelled).
        try await index.write { db in try IndexWriter.reconcileTasks(db: db, now: now) }
        report.duration = configuration.clock().timeIntervalSince(started)
        return report
    }

    private func removalTransaction(
        _ difference: Difference, listings: [Listing], now: Double
    ) async throws -> WriteState {
        let lifetime = configuration.identityLifetime
        let vault = self.vault
        let upserts = difference.upsertAttachments
        return try await index.write { db -> WriteState in
            var state = WriteState()
            try IndexWriter.purge(db: db, olderThan: now - lifetime)
            for rowID in difference.removeNotes {
                try IndexWriter.removeNote(rowID: rowID, db: db, now: now, state: &state)
                state.report.removed += 1
            }
            for key in difference.removeAttachments {
                try IndexWriter.removeAttachment(pathKey: key, db: db, state: &state)
            }
            for item in upserts {
                // Read here, one file at a time, so the texts of a big import are not all held at once.
                let text = Self.dataText(of: item, vault: vault)
                try IndexWriter.upsertAttachment(
                    path: item.path, size: item.size, mtime: item.mtime, text: text, db: db, state: &state)
            }
            for key in difference.staleIssues {
                try db.run("DELETE FROM issues WHERE path_key = ? AND mtime IS NOT NULL", [key])
            }
            for listing in listings {
                try IndexWriter.replaceTreeIssues(db: db, region: listing.region, issues: listing.issues)
            }
            try IndexWriter.resolveLinks(db: db, state: &state)
            // A note that was removed, locked or edited may have been the last one that used a file: its text goes now.
            state.report.attachmentTextRemoved += try IndexWriter.removeUnusedAttachmentText(db: db)
            return state
        }
    }

    private func writeBatch(_ batch: [WorkItem], now: Double) async throws -> WriteState {
        let kinds = try await parse(batch)
        try vault.verifyRoot()  // the files were read from the vault that is still there
        var writes: [NoteWrite] = []
        for (item, kind) in zip(batch, kinds) {
            let key = Keys.path(item.item.path)
            var hints = pendingHints[key] ?? [:]
            if let required = hintGuards[key], case .parsed(let note) = kind, note.hash != required { hints = [:] }
            writes.append(NoteWrite(kind: kind, forceUID: forcedUIDs[key], hints: hints))
        }
        let toWrite = writes
        let batchItems = batch.map(\.item)
        let state = try await index.write { db -> WriteState in
            var state = WriteState()
            for (item, write) in zip(batchItems, toWrite) {
                try Self.applyIsolated(write, item: item, db: db, now: now, state: &state)
            }
            try IndexWriter.resolveLinks(db: db, state: &state)
            // A note that was removed, locked or edited may have been the last one that used a file: its text goes now.
            state.report.attachmentTextRemoved += try IndexWriter.removeUnusedAttachmentText(db: db)
            return state
        }
        for item in batch {
            pendingHints[Keys.path(item.item.path)] = nil
            hintGuards[Keys.path(item.item.path)] = nil
        }
        return state
    }

    /// - Parameter spellingExists: whether a path exists on the disk spelled exactly like that (on a
    ///   case-insensitive volume `A.md` is not there any more after the file was renamed to `a.md`, on a
    ///   case-sensitive one both may be).
    static func difference(
        disk: [String: DiskItem], snapshot: Snapshot, deep: Bool, unreadable: [String] = [],
        spellingExists: (String) -> Bool
    ) -> Difference {
        var result = Difference()
        // Records below a folder the walk could not read are kept: what is not listed is not known to be gone.
        let isUnreadable = { (path: String) in unreadable.contains { VaultPath.isDescendant(path, of: $0) } }
        var known = Set<String>()
        for record in snapshot.notes {
            known.insert(record.pathKey)
            guard let item = disk[record.pathKey], item.isNote else {
                // A record found only by its folded path is the old spelling of a renamed file, or another file.
                if !isUnreadable(record.path), !record.foldOnly || !spellingExists(record.path) {
                    result.removeNotes.append(record.rowID)
                }
                continue
            }
            if item.isDownloaded && (deep || item.mtime != record.mtime || item.size != record.size) {
                result.work.append(WorkItem(item: item, existingHash: record.hash))
            }
        }
        let attachments = Dictionary(
            snapshot.attachments.map { ($0.pathKey, $0) }, uniquingKeysWith: { first, _ in first })
        for record in snapshot.attachments where disk[record.pathKey].map({ !$0.isNote }) != true {
            if !isUnreadable(record.path), !record.foldOnly || !spellingExists(record.path) {
                result.removeAttachments.append(record.pathKey)
            }
        }
        let issues = Dictionary(grouping: snapshot.issues, by: \.pathKey)
        for (key, item) in disk.sorted(by: { $0.key < $1.key }) where item.isDownloaded {
            if item.isNote {
                guard !known.contains(key) else { continue }
                // A file that is known not to be indexable and did not change is not read again.
                let skipped =
                    !deep
                    && (issues[key]?.contains {
                        $0.kind == IndexIssue.Kind.notUTF8.rawValue && $0.mtime == item.mtime && $0.size == item.size
                    } ?? false)
                if !skipped { result.work.append(WorkItem(item: item, existingHash: nil)) }
            } else if let record = attachments[key] {
                if record.mtime != item.mtime || record.size != item.size { result.upsertAttachments.append(item) }
            } else {
                result.upsertAttachments.append(item)
            }
        }
        result.staleIssues = issues.keys.filter { disk[$0] == nil }
        result.work.sort { Keys.path($0.item.path) < Keys.path($1.item.path) }
        return result
    }

    /// The largest data file whose text is indexed (bytes); a bigger one is a dump, not something to search in.
    static let maxDataFileBytes = 2_000_000

    /// The text of a data file (JSON, YAML, XML, HTML), nil for any other file, one that is too big, or one that
    /// cannot be read as UTF-8.
    private static func dataText(of item: DiskItem, vault: Vault) -> String? {
        guard Keys.isDataFile(item.path), item.size <= Self.maxDataFileBytes,
            let url = try? vault.url(for: item.path), let data = try? Data(contentsOf: url),
            data.count <= Self.maxDataFileBytes
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func merge(_ total: inout IndexReport, _ part: IndexReport) {
        total.added += part.added
        total.updated += part.updated
        total.moved += part.moved
        total.removed += part.removed
        total.problems += part.problems
        total.attachmentsChanged += part.attachmentsChanged
        total.attachmentTextRemoved += part.attachmentTextRemoved
    }

}

extension VaultIndexer {
    // MARK: Disk

    /// What is on the disk at a path and below it. Every region is compared as a subtree (the path and its
    /// descendants), whatever the event said: a folder may have been replaced by a file or the other way round,
    /// and the records below a path that is a file now have to go.
    private func list(_ region: Region) throws -> Listing {
        let subtree = Region(path: region.path, subtree: true)
        if subtree.isRoot { return try scan(subtree) }
        // The path is spelled the way the file system spells it: on a case-insensitive volume `a.md` and `A.md`
        // are one file, and the items must not be there under both names.
        let actual = canonicalPath(region.path) ?? region.path
        var listing = try scan(Region(path: actual, subtree: true))
        listing.region = subtree
        if let item = try regularFile(at: actual) { listing.items.append(item) }
        return listing
    }

    /// The names in a folder; empty when the folder is not there, nil when it cannot be listed (so nothing is known).
    private func names(in directory: String) -> [String]? {
        if let known = directoryNames[directory] { return known }
        guard let url = directory.isEmpty ? vault.rootURL : try? vault.url(for: directory) else { return [] }
        do {
            // A placeholder stands for its file.
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
                .map { CloudPlaceholder.realName(of: $0) ?? $0 }
            directoryNames[directory] = names
            return names
        } catch {
            let code = (error as NSError).code
            let missing = code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT)
            return missing ? [] : nil
        }
    }

    /// The path as the file system spells it (a folder listing, component by component): the same spelling when
    /// it exists, else the one that equals it in letter case and Unicode form. Nil when it does not exist.
    private func canonicalPath(_ path: String) -> String? {
        var result: [String] = []
        for component in VaultPath.components(path) {
            // A folder that cannot be listed says nothing: the path is taken as it is.
            guard let siblings = names(in: result.joined(separator: "/")) else { return path }
            if siblings.contains(where: { $0.unicodeScalars.elementsEqual(component.unicodeScalars) }) {
                result.append(component)
                continue
            }
            let wanted = VaultPath.folded(component)
            guard let match = siblings.sorted().first(where: { VaultPath.folded($0) == wanted }) else { return nil }
            result.append(match)
        }
        return result.joined(separator: "/")
    }

    /// The file at a path, nil for anything else (missing, folder, symbolic link, excluded).
    private func regularFile(at path: String) throws -> DiskItem? {
        guard let url = try? vault.url(for: path), !vault.isExcluded(path, isDirectory: false) else { return nil }
        let downloaded = vault.isDownloaded(path)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            if !downloaded {
                return DiskItem(path: path, isNote: Keys.isNote(path), size: 0, mtime: 0, isDownloaded: false)
            }
            // Only a file that is not there is missing; any other failure is not a reason to forget the note.
            let code = (error as NSError).code
            if code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT) { return nil }
            throw VaultError.io(path: path, message: (error as NSError).localizedDescription)
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return DiskItem(
            path: path, isNote: Keys.isNote(path), size: (attributes[.size] as? NSNumber)?.intValue ?? 0,
            mtime: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, isDownloaded: downloaded)
    }

    private func scan(_ region: Region) throws -> Listing {
        let tree: VaultTree
        do {
            tree = try vault.scan(subtree: region.path)
        } catch VaultError.invalidPath {
            // A path that cannot be a folder of the vault is just empty. Every other failure (the root was moved
            // or replaced, it cannot be read) must not erase the index.
            return Listing(region: region)
        }
        let items = tree.files.map {
            DiskItem(
                path: $0.path, isNote: $0.isNote, size: Int($0.size), mtime: $0.modified?.timeIntervalSince1970 ?? 0,
                isDownloaded: $0.isDownloaded)
        }
        let issues = tree.issues.compactMap { issue -> IndexIssue? in
            switch issue.kind {
            case .symbolicLink: IndexIssue(path: issue.path, kind: .symbolicLink, message: issue.message)
            case .unreadable: IndexIssue(path: issue.path, kind: .unreadable, message: issue.message)
            case .duplicateDirectory: IndexIssue(path: issue.path, kind: .duplicateDirectory, message: issue.message)
            case .notUTF8: nil
            }
        }
        return Listing(region: region, items: items, issues: issues)
    }

    /// Drops duplicates and regions that lie inside a subtree that is also there.
    private static func minimized(_ regions: [Region]) -> [Region] {
        let unique = Array(Set(regions))
        if unique.contains(where: \.isRoot) { return [Region(path: "", subtree: true)] }
        return unique.filter { region in
            !unique.contains { other in
                other != region && other.subtree && other.contains(region.path)
            }
        }.sorted { $0.path < $1.path }
    }
}
