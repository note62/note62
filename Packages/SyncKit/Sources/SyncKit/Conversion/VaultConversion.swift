import Foundation
import VaultKit

/// Moves a whole vault to a new, empty place: the core of turning encryption on or off for a vault that is already on a
/// server (`docs/adr/0007-sifrovani-vaultu.md`, "Převod na nové místo"; issue #631).
///
/// Nothing is ever converted in place. The local vault (a complete copy, the caller made sure the synchronization
/// was up to date) is uploaded to the new place through `destination`, which is the encryption layer for a new
/// encrypted vault and the plain store for a new readable one, and then checked. The old place is not an argument
/// of anything here: it is never read, written or deleted. The local vault is only read (``UploadOnlyLocalStore``).
///
/// The upload is a run of the synchronization engine with an empty state against an empty remote, so what is
/// uploaded, and which files are left out, is what the first synchronization of that place would do; the state it
/// leaves behind is the one the synchronization goes on with after the account is switched.
public enum VaultConversion {
    /// Where a conversion is.
    public struct Progress: Sendable, Equatable {
        public enum Phase: Sendable, Equatable {
            /// Looking at the local files and the new place.
            case preparing
            /// Files are being uploaded: `handled` of `total`.
            case uploading
            /// The new place is being compared with the local vault.
            case verifying
        }

        public var phase: Phase
        public var handled: Int
        public var total: Int

        public init(phase: Phase, handled: Int = 0, total: Int = 0) {
            self.phase = phase
            self.handled = handled
            self.total = total
        }
    }

    /// What a finished conversion did.
    public struct Outcome: Sendable, Equatable {
        /// Files in the new place (all of them verified by name and size).
        public var fileCount: Int
        /// Files that were downloaded again, decrypted and compared with what was uploaded.
        public var sampleCount: Int
        /// Files left out because they are over the size limit (they stay at the old place only).
        public var skipped: [String]
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The new place is not empty (or an encrypted vault is there).
        case destinationNotEmpty
        /// Names that cannot be stored encrypted (over the limit): nothing was uploaded.
        case namesTooLong([String])
        /// Files that failed one by one (with the reason).
        case transferFailed([SyncReport.Failure])
        /// The run found something it must not do (the new place changed meanwhile, a file is waiting).
        case unexpectedChanges
        /// What the new place holds is not what was uploaded (a path, or a word for what is wrong).
        case verificationFailed(String)
    }

    /// How many files are downloaded and compared at the end.
    static let sampleSize = 25

    /// Uploads the local vault to `destination` and verifies it.
    ///
    /// - Parameters:
    ///   - local: the vault; it is only read.
    ///   - destination: the empty place, already prepared (the header of an encrypted vault is written).
    ///   - storage: where the state of the run goes; hand it to the synchronization of the new place afterwards.
    /// - Throws: ``Failure``, an adapter error that ends the run (network, authentication) or `CancellationError`.
    ///   The caller cleans the new place up (``clean(_:)``) and keeps the old account.
    public static func transfer(
        local: any SyncLocalStore, destination: any SyncAdapter, options: SyncOptions, lock: SyncLockSupport? = nil,
        storage: any SyncStateStorage, progress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> Outcome {
        progress?(Progress(phase: .preparing))
        let expected = try await expectedPaths(local: local, options: options, lock: lock)
        try await requireEmpty(destination)
        if let encrypted = destination as? EncryptedSyncAdapter {
            let tooLong = expected.filter { (try? encrypted.validate(path: $0)) == nil }
            if !tooLong.isEmpty { throw Failure.namesTooLong(tooLong.sorted()) }
        }
        try Task.checkCancellation()

        let engine = SyncEngine(
            local: UploadOnlyLocalStore(base: local), adapter: destination, storage: storage, options: options,
            lock: lock,
            progress: { handled, total in progress?(Progress(phase: .uploading, handled: handled, total: total)) })
        let report = try await engine.sync()
        try check(report)

        progress?(Progress(phase: .verifying, handled: 0, total: expected.count))
        let sampled = try await verify(expected: expected, destination: destination, storage: storage)
        return Outcome(fileCount: expected.count, sampleCount: sampled, skipped: report.skipped.sorted())
    }

    /// Removes what is in the raw store of a place that a conversion filled (or began to fill) and did not finish.
    /// Every object is removed only when it still has the version that was listed, so what somebody else wrote
    /// meanwhile stays. Returns the names it could not remove (empty when the place is clean again); it never
    /// throws and is not cancelled with the task that calls it.
    public static func clean(_ raw: any SyncAdapter) async -> [String] {
        await Task { await removeEverything(raw) }.value
    }

    private static func removeEverything(_ raw: any SyncAdapter) async -> [String] {
        let listing: RemoteListing
        do { listing = try await raw.list(since: nil) } catch { return ["?"] }
        // The header goes last: a place that is half clean is still recognized as the vault that is being removed.
        let ordered =
            listing.entries.filter { $0.path != VaultHeader.fileName }
            + listing.entries.filter { $0.path == VaultHeader.fileName }
        var remaining: [String] = []
        for entry in ordered {
            do { try await raw.delete(entry.path, ifVersion: entry.version) } catch { remaining.append(entry.path) }
        }
        return remaining
    }

    // MARK: Steps

    /// The paths a run of the engine would upload: what the filter synchronizes and the vault does not ignore,
    /// under the size limit.
    private static func expectedPaths(
        local: any SyncLocalStore, options: SyncOptions, lock: SyncLockSupport?
    ) async throws -> Set<String> {
        var paths: Set<String> = []
        for info in try await local.scan() {
            let path = VaultPath.normalized(info.path)
            guard options.filter.isSyncable(path), lock != nil || !LockStatePaths.isSynced(path),
                !local.isIgnored(path), info.size <= options.maximumFileSize
            else { continue }
            paths.insert(path)
        }
        return paths
    }

    private static func requireEmpty(_ destination: any SyncAdapter) async throws {
        let listing = try await destination.list(since: nil)
        let problems = await destination.listingProblems()
        guard listing.entries.isEmpty, problems.isEmpty else { throw Failure.destinationNotEmpty }
    }

    private static func check(_ report: SyncReport) throws {
        if !report.failed.isEmpty { throw Failure.transferFailed(report.failed) }
        if !report.lockJournalFailures.isEmpty { throw Failure.transferFailed(report.lockJournalFailures) }
        let untouched =
            report.deferred.isEmpty && report.lockDeferred.isEmpty && report.conflicts.isEmpty
            && report.downloaded.isEmpty && report.deletedLocal.isEmpty && report.deletedRemote.isEmpty
            && report.moved.isEmpty && report.merged.isEmpty && report.lockErased.isEmpty
            && report.collisions.isEmpty
        if !untouched { throw Failure.unexpectedChanges }
    }

    /// The new place holds exactly the files the engine recorded, with their sizes, and a spread sample of them
    /// downloads (and decrypts) to the content that was uploaded. Returns the size of the sample.
    private static func verify(
        expected: Set<String>, destination: any SyncAdapter, storage: any SyncStateStorage
    ) async throws -> Int {
        guard let state = try await storage.loadState() else { throw Failure.verificationFailed("state") }
        let recorded = state.entries
        if let missing = expected.first(where: { recorded[$0] == nil }) { throw Failure.verificationFailed(missing) }
        let listing = try await destination.list(since: nil)
        guard listing.isComplete, await destination.listingProblems().isEmpty else {
            throw Failure.verificationFailed("listing")
        }
        var listed: [String: RemoteFileInfo] = [:]
        for entry in listing.entries { listed[VaultPath.normalized(entry.path)] = entry }
        if let missing = recorded.keys.first(where: { listed[$0] == nil }) { throw Failure.verificationFailed(missing) }
        if let extra = listed.keys.first(where: { recorded[$0] == nil }) { throw Failure.verificationFailed(extra) }
        for (path, entry) in recorded {
            guard let remote = listed[path], remote.size == entry.size else { throw Failure.verificationFailed(path) }
        }
        let sample = spread(recorded.keys.sorted(), count: sampleSize)
        for path in sample {
            try Task.checkCancellation()
            let file: RemoteFile
            do { file = try await destination.read(path) } catch let error as SyncAdapterError {
                // An unopenable file is a verification failure; a broken connection is the connection's problem.
                if error.abortsRun { throw error }
                throw Failure.verificationFailed(path)
            }
            guard ContentHash.sha256Hex(file.data) == recorded[path]?.hash else {
                throw Failure.verificationFailed(path)
            }
        }
        return sample.count
    }

    /// `count` items spread evenly over `sorted`, the first and the last among them (all of them when there are fewer).
    static func spread(_ sorted: [String], count: Int) -> [String] {
        guard sorted.count > count, count > 1 else { return Array(sorted.prefix(max(count, 0))) }
        let step = Double(sorted.count - 1) / Double(count - 1)
        var seen = Set<Int>()
        var result: [String] = []
        for position in 0..<count {
            let index = Int((Double(position) * step).rounded())
            if seen.insert(index).inserted { result.append(sorted[index]) }
        }
        return result
    }
}
