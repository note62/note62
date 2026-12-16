import Foundation

/// The raw store of the new place of a conversion, which remembers what the conversion itself wrote to it (each
/// object with the version the store answered), so that a failed or cancelled conversion removes exactly that and
/// nothing else. What somebody else put there (another Mac that converted to the same place meanwhile, a file that
/// appeared) is never in the list, and an object that was changed since is left alone (``clean()``).
public final class ConversionPlace: @unchecked Sendable {
    /// The adapter to build everything on (the encryption layer, the header, the upload): it writes through to the
    /// raw store and records.
    public let adapter: any SyncAdapter
    private let raw: any SyncAdapter
    private let log = Log()

    public init(_ raw: any SyncAdapter) {
        self.raw = raw
        adapter = RecordingAdapter(base: raw, log: log)
    }

    /// What was written and not deleted by the conversion (raw names of the store).
    public var writtenPaths: [String] { log.paths }

    /// Whether the conversion wrote anything (or may have: a write whose answer was lost).
    public var hasWritten: Bool { !log.paths.isEmpty }

    /// Up to `count` of the written paths, spread over them.
    public func sample(_ count: Int) -> [String] { VaultConversion.spread(log.paths.sorted(), count: count) }

    /// Removes the objects the conversion wrote, each only when it still has the version that was written (an object
    /// whose answer was lost is removed when it exists). Returns the names that could not be removed; an object that
    /// somebody changed meanwhile is not the conversion's any more and is neither removed nor reported. It never
    /// throws and is not cancelled with the task that calls it.
    public func clean() async -> [String] {
        await Task { await removeWritten() }.value
    }

    private func removeWritten() async -> [String] {
        let entries = log.entries
        // The header goes last: a place that is half clean is still recognized as the vault that is being removed.
        let ordered =
            entries.filter { $0.path != VaultHeader.fileName } + entries.filter { $0.path == VaultHeader.fileName }
        var remaining: [String] = []
        for entry in ordered {
            do {
                let current = try await raw.stat(entry.path)
                guard let current else { continue }
                if let version = entry.version, !RemoteVersion.same(current.version, version) { continue }
                try await raw.delete(entry.path, ifVersion: entry.version ?? current.version)
            } catch {
                remaining.append(entry.path)
            }
        }
        return remaining
    }

    struct Entry {
        var path: String
        /// `nil`: the write failed in a way that may have applied it (a lost answer).
        var version: String?
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var written: [String: String?] = [:]

        var entries: [Entry] { lock.withLock { written.map { Entry(path: $0.key, version: $0.value) } } }
        var paths: [String] { lock.withLock { Array(written.keys) } }
        func wrote(_ path: String, version: String) { lock.withLock { written[path] = .some(version) } }
        func maybeWrote(_ path: String) { lock.withLock { if written[path] == nil { written[path] = .some(nil) } } }
        func removed(_ path: String) { lock.withLock { written[path] = nil } }
    }
}

/// Passes everything on and tells the log which objects a write created or replaced.
private struct RecordingAdapter: SyncAdapter {
    let base: any SyncAdapter
    let log: ConversionPlace.Log

    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile { try await base.read(path) }
    func listingProblems() async -> [ListingIssue] { await base.listingProblems() }
    func removeUnaddressableName(_ issue: ListingIssue) async throws {
        try await base.removeUnaddressableName(issue)
    }

    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        do {
            let info = try await base.write(path, data: data, condition: condition)
            log.wrote(path, version: info.version)
            return info
        } catch let error as SyncAdapterError {
            // A refused condition or a refused request wrote nothing; a lost answer may have.
            switch error {
            case .network, .server: log.maybeWrote(path)
            default: break
            }
            throw error
        }
    }

    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        let info = try await base.move(from: source, to: destination)
        log.removed(source)
        log.wrote(destination, version: info.version)
        return info
    }

    func delete(_ path: String, ifVersion version: String?) async throws {
        try await base.delete(path, ifVersion: version)
        log.removed(path)
    }
}
