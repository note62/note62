import Foundation
import VaultKit

/// Time source shared by the in-memory test doubles, so that tests are deterministic.
public final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Double

    public init(start: Double = 1_800_000_000) {
        current = start
    }

    public var now: Double {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func advance(by seconds: Double) {
        lock.lock()
        current += seconds
        lock.unlock()
    }
}

/// A snapshot kept by ``InMemorySyncHistory``.
public struct HistoryRecord: Sendable, Equatable {
    public var path: String
    public var data: Data
    public var reason: SyncHistoryReason
}

public actor InMemorySyncHistory: SyncHistory {
    public private(set) var records: [HistoryRecord] = []

    public init() {}

    public func preserve(path: String, data: Data, reason: SyncHistoryReason) {
        records.append(HistoryRecord(path: path, data: data, reason: reason))
    }

    public func hasVersions(of path: String) -> Bool { records.contains { $0.path == path } }

    public func hasLeftovers() -> Bool { false }

    public func sealVersions(
        of path: String, as lockedPath: String, using encrypt: @Sendable (Data) -> Data?
    ) throws -> Int {
        var count = 0
        for position in records.indices where records[position].path == path {
            guard let encrypted = encrypt(records[position].data) else { throw HistoryError.contentMissing(path) }
            records[position].path = lockedPath
            records[position].data = encrypted
            count += 1
        }
        return count
    }
}

public actor InMemoryStateStorage: SyncStateStorage {
    public private(set) var state: SyncState?
    private var contents: [String: Data] = [:]
    public private(set) var saveCount = 0

    public init(state: SyncState? = nil) {
        self.state = state
    }

    public func loadState() -> SyncState? { state }

    public func saveState(_ state: SyncState) {
        self.state = state
        saveCount += 1
    }

    public func baseContent(hash: String) -> Data? { contents[hash] }
    public func baseContentSize(hash: String) -> Int? { contents[hash]?.count }

    public func saveBaseContent(_ data: Data, hash: String) { contents[hash] = data }

    public func pruneBaseContent(keeping hashes: Set<String>) {
        contents = contents.filter { hashes.contains($0.key) }
    }

    public func baseContentCount() -> Int { contents.count }
}

/// Local files in memory, with a logical modification time taken from a ``TestClock``.
public actor InMemoryLocalStore: SyncLocalStore {
    public struct Item: Sendable, Equatable {
        public var data: Data
        public var modified: Double
    }

    public private(set) var files: [String: Item] = [:]
    /// Folders, as on a disk: a file makes the missing ones and they stay when their last file goes (#982).
    public private(set) var folders: Set<String> = []
    /// Everything the engine moved to the trash, in order.
    public private(set) var trashed: [(path: String, data: Data)] = []
    private var forgetFails = false
    private var evicted: Set<String> = []
    private let clock: TestClock
    /// Called before every store operation (the fuzz test uses it to change files in the middle of a run).
    private var beforeOperation: (@Sendable (InMemoryLocalStore, String) async -> Void)?

    /// Folders the store leaves out on purpose, like the ignore rules of a vault.
    public nonisolated let ignoredFolders: [String]
    /// File name endings the store leaves out as well (a rule such as `*.n62lock`).
    public nonisolated let ignoredSuffixes: [String]

    public init(clock: TestClock, ignoring ignoredFolders: [String] = [], ignoringSuffixes: [String] = []) {
        self.clock = clock
        self.ignoredFolders = ignoredFolders
        self.ignoredSuffixes = ignoringSuffixes
    }

    public nonisolated func isIgnored(_ path: String) -> Bool {
        ignoredFolders.contains { path.hasPrefix($0 + "/") } || ignoredSuffixes.contains { path.hasSuffix($0) }
    }

    public func setBeforeOperation(_ hook: (@Sendable (InMemoryLocalStore, String) async -> Void)?) {
        beforeOperation = hook
    }

    /// User action: create or replace a file.
    public func put(_ path: String, _ data: Data) {
        makeParents(of: path)
        files[path] = Item(data: data, modified: clock.now)
    }

    /// User action: make a folder (and the ones above it).
    public func makeFolder(_ path: String) {
        var folder = path
        while !folder.isEmpty {
            folders.insert(folder)
            folder = folder.lastIndex(of: "/").map { String(folder[..<$0]) } ?? ""
        }
    }

    /// User action: delete a folder with everything in it.
    public func removeFolder(_ path: String) {
        files = files.filter { !$0.key.hasPrefix(path + "/") }
        folders = folders.filter { $0 != path && !$0.hasPrefix(path + "/") }
    }

    private func makeParents(of path: String) {
        // An empty folder in the way is replaced, as `VaultLocalStore.write` does it.
        folders = folders.filter { $0 != path && !$0.hasPrefix(path + "/") }
        makeFolder(path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "")
    }

    public func scanWithFolders() async throws -> (files: [LocalFileInfo], folders: [String]?) {
        (try await scan(), folders.sorted())
    }

    public func folderExists(_ path: String) async throws -> Bool { folders.contains(path) }

    public func createFolder(_ path: String) async throws {
        await beforeOperation?(self, "createFolder")
        var folder = path
        while !folder.isEmpty {
            if files[folder] != nil { throw InMemoryStoreError.alreadyExists(folder) }
            folder = folder.lastIndex(of: "/").map { String(folder[..<$0]) } ?? ""
        }
        makeFolder(path)
    }

    public func removeEmptyFolder(_ path: String) async throws -> Bool {
        await beforeOperation?(self, "removeEmptyFolder")
        let prefix = path + "/"
        if files.keys.contains(where: { $0.hasPrefix(prefix) }) || folders.contains(where: { $0.hasPrefix(prefix) }) {
            return false
        }
        folders.remove(path)
        return true
    }

    public nonisolated func isIgnoredFolder(_ path: String) -> Bool {
        ignoredFolders.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    public func put(_ path: String, _ text: String) { put(path, Data(text.utf8)) }

    /// User action: delete a file.
    public func remove(_ path: String) { files[path] = nil }

    public func data(_ path: String) -> Data? { files[path]?.data }

    /// The system removes the local content of a file (iCloud Drive).
    public func evict(_ path: String) { evicted.insert(path) }

    public func text(_ path: String) -> String? { files[path].flatMap { String(data: $0.data, encoding: .utf8) } }

    public func paths() -> [String] { files.keys.sorted() }

    public func scan() async throws -> [LocalFileInfo] {
        await beforeOperation?(self, "scan")
        return files.map { info($0.key, $0.value) }
            .sorted { $0.path < $1.path }
    }

    public func stat(_ path: String) async throws -> LocalFileInfo? {
        await beforeOperation?(self, "stat")
        return files[path].map { info(path, $0) }
    }

    private func info(_ path: String, _ item: Item) -> LocalFileInfo {
        LocalFileInfo(
            path: path, size: Int64(item.data.count), modified: item.modified, isDownloaded: !evicted.contains(path))
    }

    public func read(_ path: String) async throws -> Data {
        await beforeOperation?(self, "read")
        guard let item = files[path] else { throw InMemoryStoreError.notFound(path) }
        return item.data
    }

    public func write(_ data: Data, to path: String, expectedHash: String?, modified: Double?) async throws -> Bool {
        guard try await write(data, to: path, expectedHash: expectedHash) else { return false }
        if let modified { files[path]?.modified = modified }
        return true
    }

    public func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool {
        await beforeOperation?(self, "write")
        switch (expectedHash, files[path]) {
        case (nil, nil): break
        case (let expected?, let item?) where ContentHash.sha256Hex(item.data) == expected: break
        default: return false
        }
        if expectedHash == nil, files.keys.contains(where: { $0.hasPrefix(path + "/") }) { return false }
        makeParents(of: path)
        files[path] = Item(data: data, modified: clock.now)
        return true
    }

    /// Everything `erase` removed, as paths (the content is gone for good).
    public private(set) var erased: [String] = []

    /// The encrypted backups made before something was erased, with their time.
    public struct ErasedCopy: Sendable {
        public let path: String
        public let date: Date
        public let data: Data
    }
    public private(set) var erasedCopies: [ErasedCopy] = []
    /// Makes the backup fail (the file must then not be erased).
    public var failsErasedCopies = false

    public func setFailsErasedCopies(_ value: Bool) { failsErasedCopies = value }

    public func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws {
        if failsErasedCopies { throw InMemoryStoreError.notFound(path) }
        erasedCopies.append(ErasedCopy(path: path, date: date, data: data))
    }

    public func removeErasedCopies(olderThan cutoff: Date) async throws {
        erasedCopies.removeAll { $0.date < cutoff }
    }

    /// Paths held by ``holdWriters(_:)`` right now.
    public private(set) var heldWriters: Set<String> = []

    public func holdWriters(_ path: String) async { heldWriters.insert(path) }

    public func releaseWriters(_ path: String) async { heldWriters.remove(path) }

    /// While `true`, ``erase(_:)`` fails (an unwritable metadata directory).
    public var refusesErase = false

    public func setRefusesErase(_ value: Bool) { refusesErase = value }

    public func erase(_ path: String) async throws {
        await beforeOperation?(self, "erase")
        if refusesErase { throw InMemoryStoreError.refused(path) }
        guard files[path] != nil else { throw InMemoryStoreError.notFound(path) }
        files[path] = nil
        erased.append(path)
    }

    public func move(from source: String, to destination: String) async throws {
        await beforeOperation?(self, "move")
        guard let item = files[source] else { throw InMemoryStoreError.notFound(source) }
        guard files[destination] == nil else { throw InMemoryStoreError.alreadyExists(destination) }
        makeParents(of: destination)
        files[source] = nil
        files[destination] = item
    }

    public func trash(_ path: String) async throws {
        await beforeOperation?(self, "trash")
        guard let item = files[path] else { throw InMemoryStoreError.notFound(path) }
        files[path] = nil
        trashed.append((path, item.data))
    }

    public func hasTrashed(_ path: String) async -> Bool { trashed.contains { $0.path == path } }

    /// The starter files the test has recorded (what a new vault of the app records when it writes the welcome note).
    public private(set) var recordedStarterFiles: [StarterFile] = []

    /// Records `path` as a starter file with the hash of `data` (default: the current content of the file).
    public func recordStarterFile(_ path: String, data: Data? = nil) {
        guard let content = data ?? files[path]?.data else { return }
        recordedStarterFiles.append(StarterFile(path: path, sha256: ContentHash.sha256Hex(content)))
    }

    public func starterFiles() async -> [StarterFile] { recordedStarterFiles }

    public func forgetStarterFiles() async { recordedStarterFiles = [] }

    /// Makes ``forgetTrashed(_:)`` fail (the cleaning of the trash must then be repeated).
    public func setForgetFailing(_ failing: Bool) { forgetFails = failing }

    public func forgetTrashed(_ path: String) async throws -> Int {
        if forgetFails { throw InMemoryStoreError.refused(path) }
        let before = trashed.count
        trashed.removeAll { $0.path == path }
        return before - trashed.count
    }
}

public enum InMemoryStoreError: Error, Equatable, Sendable {
    case notFound(String)
    case alreadyExists(String)
    case refused(String)
}

/// ``VersionHistoryStorage`` in memory, for tests.
public actor InMemoryVersionHistoryStorage: VersionHistoryStorage {
    private var index: HistoryIndex?
    private var blobs: [String: Data] = [:]

    public init() {}

    public func loadIndex() -> HistoryIndex? { index }
    public func saveIndex(_ index: HistoryIndex) { self.index = index }
    public func blob(hash: String) -> Data? { blobs[hash] }
    public func saveBlob(_ data: Data, hash: String) { blobs[hash] = data }
    public func deleteBlob(hash: String) { blobs[hash] = nil }
    public func blobHashes() -> Set<String> { Set(blobs.keys) }

    public func deleteEverything() {
        index = nil
        blobs = [:]
    }
}

/// Passes every version to several histories (tests record what the engine preserves and keep the real history).
public struct CompositeSyncHistory: SyncHistory {
    private let parts: [any SyncHistory]

    public init(_ parts: [any SyncHistory]) {
        self.parts = parts
    }

    public func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {
        for part in parts { try await part.preserve(path: path, data: data, reason: reason) }
    }

    public func moved(from source: String, to destination: String) async {
        for part in parts { await part.moved(from: source, to: destination) }
    }

    public func hasLeftovers() async -> Bool {
        for part in parts where await part.hasLeftovers() { return true }
        return false
    }

    public func hasVersions(of path: String) async -> Bool {
        for part in parts where await part.hasVersions(of: path) { return true }
        return false
    }

    public func sealVersions(
        of path: String, as lockedPath: String, using encrypt: @Sendable (Data) -> Data?
    ) async throws -> Int {
        var count = 0
        for part in parts { count += try await part.sealVersions(of: path, as: lockedPath, using: encrypt) }
        return count
    }
}
