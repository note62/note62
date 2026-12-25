import Foundation

/// The remote side in memory: one server shared by any number of ``InMemorySyncAdapter`` handles (devices).
/// Versions are strong ETags that change with every write (`v1`, `v2`, ...). A change log gives the change token.
public actor InMemoryRemoteServer {
    struct Stored {
        var data: Data
        var version: String
    }

    private var files: [String: Stored] = [:]
    private var counter = 0
    private var log: [(sequence: Int, path: String)] = []
    /// Folders, like the collections of a WebDAV server: `write` and `move` make the missing ones, and they stay when
    /// their last file goes. Changes of them have a log of their own, so the files' log keeps its meaning.
    private var folders: Set<String> = []
    private var folderLog: [(sequence: Int, path: String)] = []
    /// While `true`, every listing is complete, as after a restart of a server that keeps no change history.
    public private(set) var listsCompletely = false

    public func setListsCompletely(_ value: Bool) { listsCompletely = value }
    /// An incremental listing lists every changed folder that exists in full, as `note62d` does
    /// (`RemoteListing.completeFolders`).
    public private(set) var walksChangedFolders = false
    public func setWalksChangedFolders(_ value: Bool) { walksChangedFolders = value }

    public init() {}

    /// The raw names a client asked to remove (``InMemorySyncAdapter/removeUnaddressableName(_:)``); the in-memory
    /// store cannot hold two names that are the same after normalization, so it only remembers them.
    public private(set) var removedRawNames: [String] = []

    func recordRemoval(of name: String) { removedRawNames.append(name) }

    // MARK: Inspection and actions of "another client"

    /// What a download says about the time of a file (`Last-Modified`); nothing unless a test sets it.
    var times: [String: Double] = [:]

    public func setModified(_ time: Double, of path: String) { times[path] = time }

    public func paths() -> [String] { files.keys.sorted() }

    public func data(_ path: String) -> Data? { files[path]?.data }

    public func text(_ path: String) -> String? { files[path].flatMap { String(data: $0.data, encoding: .utf8) } }

    public func version(_ path: String) -> String? { files[path]?.version }

    public var snapshot: [String: Data] { files.mapValues(\.data) }

    public func folderPaths() -> [String] { folders.sorted() }

    /// Makes a folder (and the ones above it) as another client would.
    public func makeFolder(_ path: String) {
        var folder = path
        while !folder.isEmpty {
            if folders.insert(folder).inserted {
                counter += 1
                folderLog.append((counter, folder))
            }
            folder = Self.parent(of: folder)
        }
    }

    /// Removes a folder with everything in it, as another client would.
    /// `loggingOnlyItself`: the change log names only `path`, not what was below it (as `note62d` does).
    public func removeFolder(_ path: String, loggingOnlyItself: Bool = false) {
        for file in files.keys where file.hasPrefix(path + "/") { remove(file) }
        for folder in folders where folder == path || folder.hasPrefix(path + "/") {
            folders.remove(folder)
            guard folder == path || !loggingOnlyItself else { continue }
            counter += 1
            folderLog.append((counter, folder))
        }
    }

    private static func parent(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    /// A file takes the place of an empty folder (the engine removes one in the way locally, as WebDAV would refuse).
    private func makeParents(of path: String) {
        if folders.contains(path) && !files.keys.contains(where: { $0.hasPrefix(path + "/") }) {
            for folder in folders where folder == path || folder.hasPrefix(path + "/") {
                folders.remove(folder)
                counter += 1
                folderLog.append((counter, folder))
            }
        }
        makeFolder(Self.parent(of: path))
    }

    func createFolder(_ path: String) throws {
        var folder = path
        while !folder.isEmpty {
            if files[folder] != nil { throw SyncAdapterError.rejected("a file is in the way: \(folder)") }
            folder = Self.parent(of: folder)
        }
        makeFolder(path)
    }

    func deleteFolder(_ path: String) throws {
        guard folders.contains(path) else { return }
        let prefix = path + "/"
        if files.keys.contains(where: { $0.hasPrefix(prefix) }) || folders.contains(where: { $0.hasPrefix(prefix) }) {
            throw SyncAdapterError.preconditionFailed(path)
        }
        folders.remove(path)
        counter += 1
        folderLog.append((counter, path))
    }

    /// Writes without any condition, as a client that is not under test (or a second device).
    @discardableResult
    public func put(_ path: String, _ data: Data) -> String {
        makeParents(of: path)
        counter += 1
        let version = "v\(counter)"
        files[path] = Stored(data: data, version: version)
        log.append((counter, path))
        return version
    }

    @discardableResult
    public func put(_ path: String, _ text: String) -> String { put(path, Data(text.utf8)) }

    public func remove(_ path: String) {
        guard files.removeValue(forKey: path) != nil else { return }
        counter += 1
        log.append((counter, path))
    }

    // MARK: Operations behind the adapter

    func listing(since token: String?, incremental: Bool, withHash: Bool) -> RemoteListing {
        func info(_ path: String, _ stored: Stored) -> RemoteFileInfo {
            RemoteFileInfo(
                path: path, version: stored.version, size: Int64(stored.data.count),
                contentHash: withHash ? ContentHash.sha256Hex(stored.data) : nil)
        }
        let next = incremental ? String(counter) : nil
        guard !listsCompletely, incremental, let token, let since = Int(token), since <= counter else {
            let all = files.map { info($0.key, $0.value) }.sorted { $0.path < $1.path }
            return RemoteListing(entries: all, token: next, isComplete: true, folders: folders.sorted())
        }
        var changed = Set(log.filter { $0.sequence > since }.map(\.path))
        let changedFolders = Set(folderLog.filter { $0.sequence > since }.map(\.path))
        var listedFolders = changedFolders.filter { folders.contains($0) }
        let complete = walksChangedFolders ? listedFolders.sorted() : []
        for folder in complete {
            changed.formUnion(files.keys.filter { $0.hasPrefix(folder + "/") })
            listedFolders.formUnion(folders.filter { $0.hasPrefix(folder + "/") })
        }
        let entries = changed.compactMap { path in files[path].map { info(path, $0) } }.sorted { $0.path < $1.path }
        var deleted = changed.filter { files[$0] == nil }
        // A folder that is gone and is no file now: everything below it is gone too.
        deleted.formUnion(changedFolders.filter { !folders.contains($0) && files[$0] == nil })
        return RemoteListing(
            entries: entries, deleted: deleted.sorted(), token: next, isComplete: false, completeFolders: complete,
            folders: listedFolders.sorted())
    }

    func stat(_ path: String, withHash: Bool) -> RemoteFileInfo? {
        files[path].map {
            RemoteFileInfo(
                path: path, version: $0.version, size: Int64($0.data.count),
                contentHash: withHash ? ContentHash.sha256Hex($0.data) : nil)
        }
    }

    func read(_ path: String, withHash: Bool) throws -> RemoteFile {
        guard let stored = files[path], let info = stat(path, withHash: withHash) else {
            throw SyncAdapterError.notFound(path)
        }
        var dated = info
        dated.modified = times[path]
        return RemoteFile(info: dated, data: stored.data)
    }

    func write(
        _ path: String, data: Data, condition: WriteCondition, enforce: Bool, withHash: Bool
    ) throws -> RemoteFileInfo {
        if enforce {
            switch (condition, files[path]) {
            case (.createOnly, nil): break
            case (.matches(let version), let stored?) where RemoteVersion.same(stored.version, version): break
            default: throw SyncAdapterError.preconditionFailed(path)
            }
        }
        let version = put(path, data)
        return RemoteFileInfo(
            path: path, version: version, size: Int64(data.count),
            contentHash: withHash ? ContentHash.sha256Hex(data) : nil)
    }

    func move(from source: String, to destination: String, withHash: Bool) throws -> RemoteFileInfo {
        guard let stored = files[source] else { throw SyncAdapterError.notFound(source) }
        guard files[destination] == nil else { throw SyncAdapterError.alreadyExists(destination) }
        makeParents(of: destination)
        files[source] = nil
        files[destination] = stored
        counter += 1
        log.append((counter, source))
        log.append((counter, destination))
        return RemoteFileInfo(
            path: destination, version: stored.version, size: Int64(stored.data.count),
            contentHash: withHash ? ContentHash.sha256Hex(stored.data) : nil)
    }

    func delete(_ path: String, ifVersion version: String?, enforce: Bool) throws {
        guard let stored = files[path] else { return }
        if enforce, let version, !RemoteVersion.same(stored.version, version) {
            throw SyncAdapterError.preconditionFailed(path)
        }
        remove(path)
    }
}

/// A failure injected into an adapter operation.
public enum InjectedFault: Sendable, Equatable {
    /// The request never reached the server.
    case networkBefore
    /// The server applied the operation, but the answer was lost: the client sees a network error.
    case networkAfter
    /// The server answered and refused this one path (HTTP 423 and the like).
    case refused
}

/// Test hooks of one device's connection to the server.
public final class AdapterHooks: @unchecked Sendable {
    private let lock = NSLock()
    private var fault: (@Sendable (_ operation: String, _ path: String) -> InjectedFault?)?
    private var interleave: (@Sendable (_ operation: String, _ path: String) async -> Void)?

    public init() {}

    /// Decides per operation (`list`, `stat`, `read`, `write`, `move`, `delete`) whether it fails.
    public func setFault(_ fault: (@Sendable (_ operation: String, _ path: String) -> InjectedFault?)?) {
        lock.lock()
        self.fault = fault
        lock.unlock()
    }

    /// Runs before every operation reaches the server; used to let "another client" write in between.
    public func setInterleave(_ hook: (@Sendable (_ operation: String, _ path: String) async -> Void)?) {
        lock.lock()
        interleave = hook
        lock.unlock()
    }

    func faultFor(_ operation: String, _ path: String) -> InjectedFault? {
        lock.lock()
        defer { lock.unlock() }
        return fault?(operation, path)
    }

    private func currentInterleave() -> (@Sendable (String, String) async -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return interleave
    }

    func runInterleave(_ operation: String, _ path: String) async {
        await currentInterleave()?(operation, path)
    }
}

/// One device's handle to an ``InMemoryRemoteServer``. Capabilities are configurable, so the engine can be tested
/// against a server with and without conditional writes and change tokens.
public struct InMemorySyncAdapter: SyncAdapter {
    public let identifier: String
    public let capabilities: SyncCapabilities
    public let hooks: AdapterHooks
    /// What ``listingProblems()`` reports (a test of what the user sees of them).
    public let issues: [ListingIssue]
    private let server: InMemoryRemoteServer

    public init(
        server: InMemoryRemoteServer, capabilities: SyncCapabilities = .full, identifier: String = "memory://test",
        hooks: AdapterHooks = AdapterHooks(), issues: [ListingIssue] = []
    ) {
        self.issues = issues
        self.server = server
        self.capabilities = capabilities
        self.identifier = identifier
        self.hooks = hooks
    }

    public func listingProblems() async -> [ListingIssue] {
        let removed = Set(await server.removedRawNames)
        return issues.filter { !removed.contains($0.name) }
    }

    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        try await run("removeUnaddressableName", issue.name) {
            guard issue.kind == .nameNotNFC else { throw SyncAdapterError.rejected("not a name in another form") }
            await server.recordRemoval(of: issue.name)
        }
    }

    private var enforce: Bool { capabilities.contains(.conditionalWrite) }
    private var withHash: Bool { capabilities.contains(.contentHash) }

    private func run<T: Sendable>(
        _ operation: String, _ path: String, _ body: @Sendable () async throws -> T
    ) async throws -> T {
        await hooks.runInterleave(operation, path)
        let fault = hooks.faultFor(operation, path)
        if fault == .networkBefore { throw SyncAdapterError.network("injected: \(operation) \(path)") }
        if fault == .refused { throw SyncAdapterError.rejected("injected: \(operation) \(path)") }
        let result = try await body()
        if fault == .networkAfter { throw SyncAdapterError.network("injected after: \(operation) \(path)") }
        return result
    }

    public func list(since token: String?) async throws -> RemoteListing {
        let incremental = capabilities.contains(.changeToken)
        return try await run("list", "") {
            await server.listing(since: token, incremental: incremental, withHash: withHash)
        }
    }

    public func stat(_ path: String) async throws -> RemoteFileInfo? {
        try await run("stat", path) { await server.stat(path, withHash: withHash) }
    }

    public func read(_ path: String) async throws -> RemoteFile {
        try await run("read", path) { try await server.read(path, withHash: withHash) }
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await run("write", path) {
            try await server.write(path, data: data, condition: condition, enforce: enforce, withHash: withHash)
        }
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await run("move", source) { try await server.move(from: source, to: destination, withHash: withHash) }
    }

    public func delete(_ path: String, ifVersion version: String?) async throws {
        try await run("delete", path) { try await server.delete(path, ifVersion: version, enforce: enforce) }
    }

    public func createFolder(_ path: String) async throws {
        try await run("createFolder", path) { try await server.createFolder(path) }
    }

    @discardableResult
    public func deleteFolder(_ path: String) async throws -> Bool {
        try await run("deleteFolder", path) {
            try await server.deleteFolder(path)
            return true
        }
    }
}
