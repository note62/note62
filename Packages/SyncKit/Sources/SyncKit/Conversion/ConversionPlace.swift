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
                if let version = entry.version {
                    if !RemoteVersion.same(current.version, version) { continue }
                } else {
                    // A write whose answer was lost: only an object with the content that was sent is taken for ours (an
                    // object of the same size, such as the header of another conversion, is not). Whatever cannot be
                    // proved ours is not removed but reported: it may be ours after all.
                    guard current.size == entry.size, let file = try? await raw.read(entry.path),
                        ContentHash.sha256Hex(file.data) == entry.hash
                    else {
                        remaining.append(entry.path)
                        continue
                    }
                }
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
        /// The size of what was sent.
        var size: Int64
        /// The SHA-256 of what was sent, to prove an object ours when no version is known.
        var hash: String
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var written: [String: Entry] = [:]

        var entries: [Entry] { lock.withLock { Array(written.values) } }
        var paths: [String] { lock.withLock { Array(written.keys) } }
        func wrote(_ path: String, version: String, size: Int64, hash: String = "") {
            lock.withLock { written[path] = Entry(path: path, version: version, size: size, hash: hash) }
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
            log.wrote(path, version: info.version, size: Int64(data.count))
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
        log.wrote(destination, version: info.version, size: info.size)
        return info
    }

    func delete(_ path: String, ifVersion version: String?) async throws {
        try await base.delete(path, ifVersion: version)
        log.removed(path)
    }
}
