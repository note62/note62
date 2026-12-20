import Foundation
import LockKit
import VaultKit

/// The synchronization engine (`docs/06-sync.md`): one run compares the local files, the remote files and the
/// last synchronized state (base) of every path, decides with ``decideSync(base:local:remote:)`` and applies the
/// decisions through a ``SyncAdapter`` and a ``SyncLocalStore``.
///
/// Guarantees:
/// - Content is never overwritten blindly: remote writes are conditional (or checked with `stat` when the adapter
///   cannot do conditions), local replacements check the expected content, and a failed condition sends the path
///   through the decision again.
/// - Everything a run replaces or removes locally is first handed to ``SyncHistory`` (the removed files go to the
///   vault trash), a conflicting remote version is saved as a conflict copy.
/// - A run that is interrupted anywhere (network, crash) leaves the state consistent: the next run recomputes
///   every decision from the files and the base, and a file that was written but not recorded is recognized by its
///   content hash.
public actor SyncEngine {
    let local: any SyncLocalStore
    let adapter: any SyncAdapter
    let storage: any SyncStateStorage
    let history: any SyncHistory
    let options: SyncOptions
    let lock: SyncLockSupport?
    let clock: @Sendable () -> Double
    /// Told after every path of a run how many paths were handled and how many there are (a long first upload shows
    /// it). Called on the engine's executor: it must not block.
    let progress: (@Sendable (_ handled: Int, _ total: Int) -> Void)?

    // Run state (valid while `isRunning`).
    var state = SyncState()
    var report = SyncReport()
    var localInfos: [String: LocalFileInfo] = [:]
    /// The spelling of a local file as the scan reported it, by its NFC path, kept only where it differs (a
    /// file system that tells NFC and NFD names apart, such as ext4). Operations on an existing local file use it.
    var localNames: [String: String] = [:]
    /// Files left out of this run because they exceed ``SyncOptions/maximumFileSize`` on either side. They are not
    /// "absent": neither the decisions nor the deletion safeguard see them, so nothing is deleted because of them.
    var skippedPaths: Set<String> = []
    /// A remote change was left out of this run for a reason the token's scope does not cover (the ignore rules of the
    /// vault, a name collision). The change token must not move past it: the path may be included again later, and
    /// an incremental listing would never report that change a second time. The filter and the size limit are not
    /// in this: the token is bound to them (``SyncState/remoteTokenScope``) and dropped when they change.
    var remoteScopeNarrowed = false
    /// Lock state and journal files that were listed and could not be downloaded in this run (they are in
    /// ``SyncState/lockRetry``). A journal record among them leaves the transitions it describes unknown, so the
    /// readable files that could be their sources wait.
    var unfetchedLockFiles: Set<String> = []
    var localHashes: [String: String] = [:]
    var remoteView = RemoteView()
    var order: [String] = []
    var handled: Set<String> = []
    /// `isRacy` of the remote files seen in this run (listing, `stat`, `read`), by path.
    var remoteRacy: [String: Bool] = [:]
    var isRunning = false
    /// A readable file whose version can collide with another write (`isRacy`) that a lock started here has to delete:
    /// the content hash and when it was first seen. It is deleted only once the same content stayed for the racy window.
    var racyLockSeen: [String: (hash: String, at: Double)] = [:]
    /// The state of this run was recorded for the same store before it was wrapped in the encryption layer (see
    /// ``carriesOver(from:to:)``) and has not been checked against the remote listing yet.
    var stateCarriedOver = false
    /// The synchronized folders of the local scan (#982); `nil` when the store does not list folders.
    var localFolders: Set<String>?
    /// The spelling of a local folder as the scan reported it, where it differs from the NFC path (see localNames).
    var localFolderNames: [String: String] = [:]
    /// This run dropped a carried-over state (discardCarriedStateUnlessRemoteMatches(_:)): the device synchronized
    /// this vault before, so its first run against the encrypted store is no join and asks nothing.
    var carriedStateDiscarded = false
    /// What the first run does when both sides hold files (``setFirstSyncMode(_:)``).
    var firstSyncMode: FirstSyncMode
    private var operationsSinceSave = 0

    struct RemoteView {
        var entries: [String: RemoteFileInfo] = [:]
        var deleted: Set<String> = []
        var isComplete = true
        /// The folders the listing names (RemoteListing/folders) and the folders it listed in full.
        var folders: Set<String> = []
        var completeFolders: [String] = []
    }

    public init(
        local: any SyncLocalStore, adapter: any SyncAdapter, storage: any SyncStateStorage,
        history: any SyncHistory = NoSyncHistory(), options: SyncOptions, lock: SyncLockSupport? = nil,
        clock: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
        progress: (@Sendable (_ handled: Int, _ total: Int) -> Void)? = nil
    ) {
        self.progress = progress
        self.lock = lock
        self.local = local
        self.adapter = adapter
        self.storage = storage
        self.history = history
        self.options = options
        self.clock = clock
        firstSyncMode = options.firstSync
    }

    /// The change token the engine has stored: what the server was at when the last complete run looked at it.
    public var remoteToken: String? { state.remoteToken }

    /// Runs one synchronization. Throws when the run had to stop (network, authentication, the remote listing
    /// looks broken); what was done until then is saved and the next call continues from there.
    @discardableResult
    public func sync() async throws -> SyncReport {
        guard !isRunning else { throw SyncError.alreadyRunning }
        isRunning = true
        defer { isRunning = false }
        report = SyncReport()
        try await loadState()
        do {
            try await run()
        } catch {
            try? await storage.saveState(state)
            throw error
        }
        await resolveSharedVaultID()
        return report
    }

    /// What the server said about the ID of the vault (``SyncOptions/vaultID``), `nil` until a run got an answer.
    public internal(set) var sharedVaultID: SharedVaultID.Outcome?

    func loadState() async throws {
        var loaded: SyncState?
        do {
            loaded = try await storage.loadState()
        } catch {
            loaded = nil
            report.stateWasReset = true
        }
        if let loaded, loaded.formatVersion > SyncState.currentFormatVersion {
            throw SyncError.unsupportedStateVersion(loaded.formatVersion)
        }
        if let loaded, loaded.remoteIdentifier == nil || loaded.remoteIdentifier == adapter.identifier {
            state = loaded
        } else if let loaded, let old = loaded.remoteIdentifier, Self.carriesOver(from: old, to: adapter.identifier) {
            state = loaded
            // The cursor of the store before the encryption layer says nothing about the one behind it.
            state.remoteToken = nil
            state.remoteTokenScope = nil
            // What the store before the encryption layer left out says nothing about the one behind it.
            state.listingIssues = nil
            stateCarriedOver = true
        } else {
            if loaded != nil { report.stateWasReset = true }
            state = SyncState(awaitsFirstSync: true)
        }
        // A carried-over state keeps its old identifier until the listing confirms it: a run that fails before
        // that saves it as it was, and the next engine carries it over (and checks it) again.
        if !stateCarriedOver { state.remoteIdentifier = adapter.identifier }
        // A cursor without the issues found up to it would make a name that was left out disappear from the report
        // (an incremental listing does not show an unchanged name again): list everything once.
        if state.listingIssues == nil {
            state.remoteToken = nil
            state.remoteTokenScope = nil
        }
    }

    private func run() async throws {
        localInfos = [:]
        localNames = [:]
        localFolders = nil
        localFolderNames = [:]
        carriedStateDiscarded = false
        skippedPaths = []
        remoteScopeNarrowed = false
        unfetchedLockFiles = []
        localHashes = [:]
        handled = []
        remoteRacy = [:]
        operationsSinceSave = 0
        try await scanLocal()
        // A state from before folders were synchronized knows none of them: an incremental listing would not show the
        // folders that are on the server already, so everything is listed once.
        if syncsFolders && state.folders == nil { state.remoteToken = nil }
        let listing = try await listRemote()
        discardCarriedStateUnlessRemoteMatches(listing)
        excludeIgnoredPaths()
        await removeUntouchedStarterFiles()
        try await applyFirstSyncMode()
        try await resolveCaseGroups()
        try guardAgainstBrokenListing()
        try guardAgainstEmptyLocalScan()
        try guardAgainstMassFolderDeletion()
        try await addQueuedLockFiles()
        order = collectPaths()
        try await processLockJournal()
        try await detectLocalMoves()
        try await detectRemoteMoves()

        var index = 0
        while index < order.count {  // `order` grows when a conflict copy is created
            let path = order[index]
            index += 1
            guard !handled.contains(path) else { continue }
            // A run that is cancelled stops between two paths even when the adapter does not notice.
            try Task.checkCancellation()
            try await processGuarded(path)
            progress?(index, order.count)
        }
        try await processFolders()

        // A completed remote lock that is deferred (no key yet, no encrypted backup) keeps the token: an incremental
        // listing would not name the removed readable file again, and the transition would never finish. A lock
        // file that cannot be downloaded does not: it waits in `state.lockRetry` and is fetched again by its path.
        let finished = report.failed.isEmpty && report.deferred.isEmpty && report.lockDeferred.isEmpty
        if finished && !remoteScopeNarrowed {
            state.remoteToken = listing.token
            state.remoteTokenScope = listing.token == nil ? nil : tokenScope
        }
        expireResolvedConflicts()
        state.awaitsFirstSync = false
        var keep = Set(state.entries.values.map(\.hash))
        for conflict in state.conflicts { keep.formUnion(conflict.contentHashes) }
        // The state first: the saved (older) state still refers to base contents, so they must outlive it until
        // the new one is saved, or a crash in between would leave entries without their base for a merge.
        try await storage.saveState(state)
        try await storage.pruneBaseContent(keeping: keep)
    }

    // MARK: Observation

    private func scanLocal() async throws {
        let scan = try await local.scanWithFolders()
        takeLocalFolders(scan.folders)
        for info in scan.files {
            let path = VaultPath.normalized(info.path)
            guard inScope(path) else { continue }
            if info.size > options.sizeLimit(for: path) {
                report.skipped.append(path)
                skippedPaths.insert(path)
                continue
            }
            localInfos[path] = info
            if info.path.unicodeScalars.elementsEqual(path.unicodeScalars) == false { localNames[path] = info.path }
        }
    }

    /// What a change token depends on besides the server: which paths and which sizes the run looks at.
    private var tokenScope: String {
        let patterns = SyncFilter.builtInPatterns + options.filter.extraPatterns
        return "2|\(options.maximumFileSize)|" + patterns.joined(separator: "\n")
    }

    /// Names of plain paths (not in NFC, colliding) concern the user only when the filter synchronizes the path and
    /// the vault's ignore rules do not leave it out (``SyncLocalStore/isIgnored(_:)``); the
    /// other kinds name opaque objects of an encrypted store, which are no paths of the vault.
    private func concernsSynchronizedPath(_ issue: ListingIssue) -> Bool {
        switch issue.kind {
        case .nameNotNFC, .duplicateName:
            options.filter.isSyncable(VaultPath.normalized(issue.name))
                && !local.isIgnored(VaultPath.normalized(issue.name))
        case .foreignName, .unopenableName: true
        }
    }

    private func listRemote() async throws -> RemoteListing {
        let useToken = adapter.capabilities.contains(.changeToken)
        // A token taken under another filter or size limit would skip changes that were left out then.
        if state.remoteToken != nil && state.remoteTokenScope != tokenScope { state.remoteToken = nil }
        let token = useToken ? state.remoteToken : nil
        var listing = try await adapter.list(since: token)
        var problems = await adapter.listingProblems()
        // An incremental listing only adds issues. When it touches one that is known (the item was repaired, renamed
        // or deleted), only a complete listing can tell whether it is gone: ask for it, once. A listing asked for
        // without a token is as complete as the adapter can give (an encrypted store says incomplete while a name
        // cannot be opened), so asking again would only repeat it.
        let known = state.listingIssues ?? []
        if token != nil, !listing.isComplete, ListingIssue.touched(known, by: listing, seen: problems) {
            listing = try await adapter.list(since: nil)
            problems = await adapter.listingProblems()
        }
        // The state keeps everything the listings left out: a rule that ignores a path may be removed later, and an
        // incremental listing would not show the unchanged name again. Only the report is limited to what this run
        // synchronizes.
        state.listingIssues = ListingIssue.updated(
            state.listingIssues ?? [], with: problems, complete: listing.isComplete)
        report.listingIssues = (state.listingIssues ?? []).filter(concernsSynchronizedPath)
        report.listingWasComplete = listing.isComplete
        var view = RemoteView()
        view.isComplete = listing.isComplete
        for entry in listing.entries {
            let path = VaultPath.normalized(entry.path)
            guard inScope(path) else {
                if narrowsScope(path) { remoteScopeNarrowed = true }
                continue
            }
            if entry.size > options.sizeLimit(for: path) {
                report.skipped.append(path)
                skippedPaths.insert(path)
                continue
            }
            var normalized = entry
            normalized.path = path
            view.entries[path] = normalized
            remoteRacy[path] = entry.isRacy
        }
        for normalized in listing.deleted.map({ VaultPath.normalized($0) })
        where !SyncedMetadata.isOutsideEngine(normalized) {
            if narrowsScope(normalized) { remoteScopeNarrowed = true }
            view.deleted.insert(normalized)
        }
        takeRemoteFolders(of: listing, into: &view)
        if !listing.isComplete { expandDeletions(in: &view, completeFolders: listing.completeFolders) }
        remoteView = view
        return listing
    }

    /// An incremental listing names a deleted folder by its path and a folder it listed in full by its path: what
    /// the base knows below them and the listing does not show is deleted too. Two changes of the kind of a path
    /// follow from it: a known file that is now a folder (listed in full, the file itself is not in it) is gone, and
    /// whatever the base knows below a path that is now a file is gone.
    private func expandDeletions(in view: inout RemoteView, completeFolders: [String]) {
        let folderPaths = Set(completeFolders.map { VaultPath.normalized($0) })
        let folders = folderPaths.map { $0 + "/" }
        for path in state.entries.keys where view.entries[path] == nil && !view.deleted.contains(path) {
            var ancestor = VaultPathHelper.parent(of: path)
            var gone = false
            while !ancestor.isEmpty && !gone {
                gone = view.deleted.contains(ancestor) || view.entries[ancestor] != nil
                ancestor = VaultPathHelper.parent(of: ancestor)
            }
            if gone || folderPaths.contains(path) || folders.contains(where: { path.hasPrefix($0) }) {
                view.deleted.insert(path)
            }
        }
    }

    /// A complete listing that lacks most of the known files is more likely a broken server than a mass deletion.
    private func guardAgainstBrokenListing() throws {
        guard !options.allowMassRemoteDeletion else { return }
        // Only what this run synchronizes: not the files the filter now excludes, not the oversized ones.
        // The journal records are metadata that are pruned in bulk: they are not what the safeguard protects.
        let tracked = state.entries.keys.filter {
            inScope($0) && !skippedPaths.contains($0) && !LockStatePaths.isSynced($0)
        }
        let known = tracked.count
        // An incremental listing says what is deleted; for a complete one everything it does not show is missing.
        // A file whose twin is on the server was locked (`X` with `X.n62lock`) or unlocked for good (`X.n62lock` with
        // `X`), not deleted: the lock journal checks it before anything is erased here, so a transition of a note
        // with many attachments is not a mass deletion in either direction.
        let missing = tracked.filter {
            remoteView.entries[$0] == nil && (remoteView.isComplete || remoteView.deleted.contains($0))
                && !isReplacedByLockTransition($0)
        }.count
        if missing >= 10 && missing * 2 >= known {
            throw SyncError.suspiciousRemoteDeletion(missing: missing, known: known)
        }
    }

    /// Paths the local store ignores on purpose are not decided about, whatever the base and the server say.
    private func excludeIgnoredPaths() {
        var known = Set(state.entries.keys)
        known.formUnion(remoteView.entries.keys)
        for path in known where local.isIgnored(path) {
            skippedPaths.insert(path)
            if remoteView.entries[path] != nil { remoteScopeNarrowed = true }
        }
        for path in remoteView.deleted where local.isIgnored(path) { remoteScopeNarrowed = true }
        if ignoresRemoteFolders() { remoteScopeNarrowed = true }
    }

    /// A local scan that lacks most of the known files is more likely an unmounted or emptied folder than a user
    /// who deleted them; the deletions would reach the server and every other device. A rename of many files
    /// (as many new local files as missing ones) is not counted.
    private func guardAgainstEmptyLocalScan() throws {
        guard !options.allowMassLocalDeletion else { return }
        let tracked = state.entries.keys.filter {
            inScope($0) && !skippedPaths.contains($0) && !LockStatePaths.isSynced($0)
        }
        let gone = tracked.filter { path in
            guard localInfos[path] == nil, case .present = initialRemote(path) else { return false }
            return true
        }.count
        let created = localInfos.keys.filter { state.entries[$0] == nil && !LockStatePaths.isSynced($0) }.count
        let missing = max(0, gone - created)
        if missing >= 10 && missing * 2 >= tracked.count {
            throw SyncError.suspiciousLocalDeletion(missing: missing, known: tracked.count)
        }
    }

    private func collectPaths() -> [String] {
        var paths = Set(localInfos.keys)
        paths.formUnion(state.entries.keys)
        paths.formUnion(remoteView.entries.keys)
        paths.formUnion(remoteView.deleted)
        let sorted = paths.filter { inScope($0) && !skippedPaths.contains($0) }.sorted()
        let ordered = Self.placingFilesAfterTheirContents(sorted) { remoteView.entries[$0] != nil }
        return Self.placingReleasedFilesAfterTheirTwins(ordered) { remoteView.entries[$0] == nil }
    }

    /// `ordered` with the readable file of every encrypted twin that is gone from the server (an unlock or a release
    /// finished on another device) moved right behind that twin. The twin is removed here first, so the readable
    /// file it was replaced with can come in the same run: the store refuses a readable file beside its twin
    /// (`VaultLocalStore.write`), and that still holds for a twin the server keeps.
    static func placingReleasedFilesAfterTheirTwins(
        _ ordered: [String], isGoneFromServer: (String) -> Bool
    ) -> [String] {
        let suffix = "." + LockedFile.pathExtension
        let present = Set(ordered)
        var deferred = Set<String>()
        for path in ordered where path.hasSuffix(suffix) && isGoneFromServer(path) {
            let readable = String(path.dropLast(suffix.count))
            if present.contains(readable) { deferred.insert(readable) }
        }
        guard !deferred.isEmpty else { return ordered }
        var result: [String] = []
        result.reserveCapacity(ordered.count)
        for path in ordered where !deferred.contains(path) {
            result.append(path)
            if path.hasSuffix(suffix) {
                let readable = String(path.dropLast(suffix.count))
                if deferred.contains(readable) { result.append(readable) }
            }
        }
        return result
    }

    /// A path the filter allows but this run leaves out (a lock journal file without lock support): a later run with
    /// support must see it, so the change token stays. What the filter excludes does not count: the token is tied to
    /// the filter (`tokenScope`), and a change of the filter drops it.
    func narrowsScope(_ path: String) -> Bool {
        options.filter.isSyncable(path) && !inScope(path)
    }

    /// What this run synchronizes: not what the filter excludes, and the lock journal only with its support on.
    func inScope(_ path: String) -> Bool {
        options.filter.isSyncable(path) && (lock != nil || !LockStatePaths.isSynced(path))
    }

    /// `sorted` with every path that is a file on the server and has paths below it (it was a folder here) moved
    /// behind the last of them, so that the folder is empty when the file comes.
    static func placingFilesAfterTheirContents(_ sorted: [String], isRemoteFile: (String) -> Bool) -> [String] {
        var ordered = sorted
        // Only a path that has something below it can need that, so those are found in one pass over the paths
        // (every folder prefix of every path) and the searching below is done for them alone, not for every file.
        var folders = Set<String>()
        for path in ordered {
            for slash in path.indices where path[slash] == "/" { folders.insert(String(path[..<slash])) }
        }
        for parent in sorted where isRemoteFile(parent) && folders.contains(parent) {
            let prefix = parent + "/"
            guard let at = ordered.firstIndex(of: parent) else { continue }
            guard let last = ordered.lastIndex(where: { $0.hasPrefix(prefix) }), last > at else { continue }
            ordered.remove(at: at)
            ordered.insert(parent, at: last)
        }
        return ordered
    }

    /// The spelling to use for an operation on the existing local file `path` (see ``localNames``).
    func localName(_ path: String) -> String { localNames[path] ?? path }

    /// The remote side of `path` as of the listing (an incremental listing says nothing about unchanged files, so
    /// they are taken from the base).
    func initialRemote(_ path: String) -> RemoteState {
        if let entry = remoteView.entries[path] { return .present(version: entry.version, hash: entry.contentHash) }
        if remoteView.isComplete || remoteView.deleted.contains(path) { return .absent }
        if let base = state.entries[path] { return .present(version: base.remoteVersion, hash: nil) }
        return .absent
    }

    func freshRemote(_ path: String) async throws -> RemoteState {
        guard let info = try await adapter.stat(path) else { return .absent }
        // Grown beyond the limit meanwhile: neither present nor absent, the path is left alone.
        if info.size > options.sizeLimit(for: path) { throw SyncAdapterError.tooLarge(path) }
        remoteRacy[path] = info.isRacy
        return .present(version: info.version, hash: info.contentHash)
    }

    /// Local state of `path`: the cached scan, or a fresh look when `fresh` (after a failed condition).
    func localState(_ path: String, fresh: Bool) async throws -> (state: LocalState, info: LocalFileInfo?) {
        if fresh {
            var current = try await local.stat(localName(path))
            if current == nil, localNames[path] != nil {  // recreated under the normalized spelling
                localNames[path] = nil
                current = try await local.stat(path)
            }
            if let info = current, info.size > options.sizeLimit(for: path) {
                throw SyncAdapterError.tooLarge(path)  // grown beyond the limit meanwhile: not "deleted"
            }
            if let info = current, inScope(path) {
                localInfos[path] = info
                localHashes[path] = nil
            } else {
                localInfos[path] = nil
                localHashes[path] = nil
                return (.absent, nil)
            }
        }
        guard let info = localInfos[path] else { return (.absent, nil) }
        if let cached = localHashes[path] { return (.present(hash: cached), info) }
        let hash = try await hashOfLocal(path, info: info)
        localHashes[path] = hash
        return (.present(hash: hash), info)
    }

    /// Hash of a local file, without reading it when size and time say it is the recorded one.
    private func hashOfLocal(_ path: String, info: LocalFileInfo) async throws -> String {
        let now = clock()
        if let base = state.entries[path] {
            let sameFile = base.size == info.size && base.modified == info.modified
            if sameFile && base.recordedAt - info.modified >= options.racyWindow { return base.hash }
        }
        let data = try await local.read(localName(path))
        let hash = ContentHash.sha256Hex(data)
        if var base = state.entries[path], base.hash == hash {
            // Same content, only the metadata moved: record it, so the next run can trust size and time.
            base.size = Int64(data.count)
            base.modified = info.modified
            base.recordedAt = now
            state.entries[path] = base
        }
        return hash
    }

    // MARK: Bookkeeping shared with the actions

    // swiftlint:disable:next function_parameter_count
    func record(
        _ path: String, data: Data, hash: String, modified: Double, remoteVersion: String, remoteRacy: Bool,
        recordedAt: Double? = nil
    ) async throws {
        if Self.isMergeable(path) { try await storage.saveBaseContent(data, hash: hash) }
        state.entries[path] = SyncBaseEntry(
            hash: hash, size: Int64(data.count), modified: modified, remoteVersion: remoteVersion,
            recordedAt: recordedAt ?? clock(), remoteRacy: remoteRacy)
        try await countOperation()
    }

    func countOperation() async throws {
        operationsSinceSave += 1
        if operationsSinceSave >= 20 {
            operationsSinceSave = 0
            try await storage.saveState(state)
        }
    }

    /// A modification time that no file has: a base recorded with it is never taken for the file on disk.
    static let untrustedTime: Double = -1

    static func isMergeable(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".md")
    }
}

extension SyncEngine {
    /// A path the other device locked or unlocked: `X` whose twin `X.n62lock` is on the server, or `X.n62lock` whose
    /// readable `X` is. The lock journal checks that before anything is erased here; it is not a deletion. An
    /// incremental listing names only what changed: a twin that is known from the base and was not deleted since is
    /// still on the server (a transition can arrive over two listings).
    func isReplacedByLockTransition(_ path: String) -> Bool {
        let suffix = "." + LockedFile.pathExtension
        let twin = path.hasSuffix(suffix) ? String(path.dropLast(suffix.count)) : path + suffix
        if remoteView.entries[twin] != nil { return true }
        return !remoteView.isComplete && state.entries[twin] != nil && !remoteView.deleted.contains(twin)
    }
}
