import Foundation
import SyncKit

// The first download of a vault that was connected from a server (#1214, docs/06, "Připojení vaultu ze serveru"):
// until it has finished, nothing on the server is changed or deleted, and the vault says that it is not complete.

/// How far the first download is: files of the server that are on this device, of all of them.
public struct DownloadProgress: Equatable, Sendable {
    public var handled: Int
    public var total: Int

    public init(handled: Int, total: Int) {
        self.handled = handled
        self.total = total
    }
}

/// What the server holds, as the listing says (the folder of the app is not counted).
public struct RemoteTotals: Equatable, Sendable {
    public var files: Int
    public var bytes: Int64
}

/// The adapter of the engine during the first download: it reads, and refuses every change of the server. It counts
/// what is read for the progress.
actor DownloadOnlyAdapter: SyncAdapter {
    /// In every refusal, so that the refusals do not count as failed downloads (``refused(_:)``).
    private static let marker = "note62-first-download"

    private let base: any SyncAdapter
    /// Whether the file of the listing is on this device already (an interrupted download goes on).
    private let exists: @Sendable (RemoteFileInfo) -> Bool
    private let report: @Sendable (DownloadProgress) -> Void
    private var listed: Set<String> = []
    private var present: Set<String> = []

    nonisolated let identifier: String
    nonisolated let capabilities: SyncCapabilities

    init(
        _ base: any SyncAdapter, exists: @escaping @Sendable (RemoteFileInfo) -> Bool,
        report: @escaping @Sendable (DownloadProgress) -> Void
    ) {
        self.base = base
        self.exists = exists
        self.report = report
        identifier = base.identifier
        capabilities = base.capabilities
    }

    /// Whether a failure of a run is a change this adapter refused.
    static func refused(_ failure: SyncReport.Failure) -> Bool { failure.message.contains(marker) }

    private static func refusal(_ path: String) -> SyncAdapterError { .rejected("\(marker): \(path)") }

    func list(since token: String?) async throws -> RemoteListing {
        let listing = try await base.list(since: token)
        for entry in listing.entries where entry.path != SyncedMetadata.vaultIDFile {
            listed.insert(entry.path)
            if exists(entry) { present.insert(entry.path) }
        }
        report(DownloadProgress(handled: present.count, total: listed.count))
        return listing
    }

    func read(_ path: String) async throws -> RemoteFile {
        let file = try await base.read(path)
        if listed.contains(path), present.insert(path).inserted {
            report(DownloadProgress(handled: present.count, total: listed.count))
        }
        return file
    }

    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }

    func listingProblems() async -> [ListingIssue] { await base.listingProblems() }

    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        throw Self.refusal(path)
    }

    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        throw Self.refusal(source)
    }

    func delete(_ path: String, ifVersion version: String?) async throws { throw Self.refusal(path) }

    func removeUnaddressableName(_ issue: ListingIssue) async throws { throw Self.refusal(issue.name) }

    func createFolder(_ path: String) async throws { throw Self.refusal(path) }

    func deleteFolder(_ path: String) async throws -> Bool { false }
}

extension SyncService {
    /// The vault was connected from a server and not everything is here yet.
    public var isInitialDownloadPending: Bool { account.initialDownloadPending }

    /// Marks the account before it is turned on for the first time: until a run goes through, the server is only read.
    public func beginInitialDownload() async throws {
        try await exclusive { try setInitialDownloadPending(true) }
    }

    /// A run that went through: the download is complete when nothing failed to arrive, notes and lock metadata alike
    /// (changes of the server that were refused are not failures of the download). Files over the size limit, names
    /// that differ only in case and names the listing left out do not count: waiting does not bring them.
    func finishInitialDownload(after report: SyncReport) -> Bool {
        // A file held for a repair on the server that this download refused waits for the whole adapter. It stays
        // in the report, so it is shown as held like after any synchronization.
        let refused = Set(report.lockRefused.filter(DownloadOnlyAdapter.refused).map(\.path))
        guard account.initialDownloadPending,
            report.failed.allSatisfy(DownloadOnlyAdapter.refused),
            report.lockJournalFailures.allSatisfy(DownloadOnlyAdapter.refused),
            report.journalFailures.allSatisfy(DownloadOnlyAdapter.refused), report.deferred.isEmpty,
            report.notDownloaded.isEmpty,
            report.lockDeferred.allSatisfy(refused.contains),
            (try? setInitialDownloadPending(false)) != nil
        else { return false }
        initialDownloadProgress = nil
        // The next engine has the whole adapter.
        engine = nil
        return true
    }

    private func setInitialDownloadPending(_ pending: Bool) throws {
        guard account.initialDownloadPending != pending else { return }
        var updated = account
        updated.initialDownloadPending = pending
        try accounts.save(updated, vault: vault.id)
        account = updated
    }

    /// Number and size of the files on the server, for the question before the download. Nothing is written.
    public func remoteTotals() async throws -> RemoteTotals {
        try await mapped {
            let preparation = AdapterPreparation(account: account, vault: vault.id, keys: keys)
            let listing = try await preparation.prepare(try await rawAdapter()).list(since: nil)
            let files = listing.entries.filter { $0.path != SyncedMetadata.vaultIDFile }
            return RemoteTotals(files: files.count, bytes: files.reduce(0) { $0 + $1.size })
        }
    }

    /// Both sides may hold notes after an interrupted download; the server is only read then, so joining is safe.
    var firstSyncMode: FirstSyncMode {
        account.initialDownloadPending ? .merge : firstSync.choice ?? firstSync.fallback
    }

    /// The adapter of the engine for `account`, read-only while its first download has not finished.
    func enginePreparation(for account: SyncAccount) -> AdapterPreparation {
        let report: @Sendable (DownloadProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.initialDownloadProgress = progress }
        }
        return AdapterPreparation(
            account: account, vault: vault.id, keys: keys,
            download: account.initialDownloadPending ? .init(exists: downloadedCheck(), report: report) : nil)
    }

    private func downloadedCheck() -> @Sendable (RemoteFileInfo) -> Bool {
        let root = vault.rootURL
        return { entry in
            let path = root.appendingPathComponent(entry.path).path
            let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber
            return size?.int64Value == entry.size
        }
    }
}
