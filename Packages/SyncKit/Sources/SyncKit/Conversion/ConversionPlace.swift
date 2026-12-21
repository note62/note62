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

    /// Removes the objects the conversion wrote, each only when it is proved to be the one that was written (see
    /// ``removeIfOurs(_:)``). Returns the names that could not be removed or proved ours; an object that somebody
    /// changed meanwhile is not the conversion's any more and is neither removed nor reported. It never throws and is
    /// not cancelled with the task that calls it.
    public func clean() async -> [String] {
        await Task { await removeWritten() }.value
    }

    /// Removes one object the conversion wrote, by the same rule as ``clean()``: it goes only when it is proved to be
    /// the one that was written, and otherwise it stays (the safe side). `true` when it is gone (or never was there).
    public func removeIfOurs(_ path: String) async -> Bool {
        await Task { await remove(path, entry: log.entry(path)) != .stays }.value
    }

    private enum Outcome { case removed, foreign, stays }

    private func removeWritten() async -> [String] {
        let entries = log.entries
        // The header goes last: a place that is half clean is still recognized as the vault that is being removed.
        let ordered =
            entries.filter { $0.path != VaultHeader.fileName } + entries.filter { $0.path == VaultHeader.fileName }
        var remaining: [String] = []
        for entry in ordered where await remove(entry.path, entry: entry) == .stays { remaining.append(entry.path) }
        return remaining
    }

    /// The one rule of every cleaning: an object is removed when the version the store gave proves it ours (a version
    /// that was not marked racy, when the object still has it), or else when its content is the one that was sent.
    /// Weak or unreliable versions (`isRacy`: a replacement of the same size in the same moment, equal ETags) and
    /// writes whose answer was lost prove nothing, so the content is read and compared. What cannot be proved ours
    /// (not readable, no hash, another size) stays: `.stays` for an object that may be ours after all, `.foreign` for
    /// one that is proved to be somebody else's.
    private func remove(_ path: String, entry: Entry?) async -> Outcome {
        guard let entry else { return .stays }
        do {
            guard let current = try await raw.stat(path) else { return .removed }
            let versionProves = entry.version != nil && !entry.isRacy && !current.isRacy
            if versionProves {
                if let version = entry.version, !RemoteVersion.same(current.version, version) { return .foreign }
            } else {
                guard let hash = entry.hash, current.size == entry.size, let file = try? await raw.read(path) else {
                    return .stays
                }
                guard ContentHash.sha256Hex(file.data) == hash else {
                    // The content is not what was sent. A write whose answer was lost may still have been ours.
                    return entry.version == nil ? .stays : .foreign
                }
            }
            try await raw.delete(path, ifVersion: current.version)
            return .removed
        } catch {
            return .stays
        }
    }

    struct Entry {
        var path: String
        /// `nil`: the write failed in a way that may have applied it (a lost answer).
        var version: String?
        /// The size of what was sent.
        var size: Int64
        /// The SHA-256 of what was sent, to prove an object ours when the version does not (`nil`: not known).
        var hash: String?
        /// The store marked the version unreliable (``RemoteFileInfo/isRacy``): it does not prove ownership.
        var isRacy = false
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var written: [String: Entry] = [:]

        var entries: [Entry] { lock.withLock { Array(written.values) } }
        var paths: [String] { lock.withLock { Array(written.keys) } }
        func entry(_ path: String) -> Entry? { lock.withLock { written[path] } }
        func wrote(_ path: String, version: String, size: Int64, hash: String?, isRacy: Bool) {
            lock.withLock {
                written[path] = Entry(path: path, version: version, size: size, hash: hash, isRacy: isRacy)
            }
        }
        func maybeWrote(_ path: String, size: Int64, hash: String) {
            lock.withLock {
                if written[path] == nil { written[path] = Entry(path: path, version: nil, size: size, hash: hash) }
            }
        }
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
            log.wrote(
                path, version: info.version, size: Int64(data.count), hash: ContentHash.sha256Hex(data),
                isRacy: info.isRacy)
            return info
        } catch let error as SyncAdapterError {
            // A refused condition or a refused request wrote nothing; a lost answer may have.
            switch error {
            case .network, .server: log.maybeWrote(path, size: Int64(data.count), hash: ContentHash.sha256Hex(data))
            default: break
            }
            throw error
        }
    }

    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        let info = try await base.move(from: source, to: destination)
        log.removed(source)
        // The content that was moved is not known here: only a reliable version proves it ours.
        log.wrote(destination, version: info.version, size: info.size, hash: nil, isRacy: info.isRacy)
        return info
    }

    func delete(_ path: String, ifVersion version: String?) async throws {
        try await base.delete(path, ifVersion: version)
        log.removed(path)
    }

    func createFolder(_ path: String) async throws { try await base.createFolder(path) }
    func deleteFolder(_ path: String) async throws -> Bool { try await base.deleteFolder(path) }
}
