import Foundation

/// One saved version of a file in the history (`docs/06-sync.md`, "Historie verzí").
public struct HistoryVersion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// Vault-relative path the content had. Versions of a deleted file stay under its path; a moved or renamed note takes them along (`movePaths`).
    public var path: String
    /// SHA-256 of the content; the content itself is stored once per hash.
    public var hash: String
    public var size: Int64
    /// Seconds since 1970.
    public var date: Double
    public var reason: SyncHistoryReason
    /// Name of the device that saved the version.
    public var device: String
    /// The program whose write replaced this text (``SyncHistoryReason/replacedByAgent``), when it has a name of its own
    /// (docs/08); `nil` for an agent. An older app ignores it.
    public var client: String?

    public var time: Date { Date(timeIntervalSince1970: date) }

    public init(
        id: String, path: String, hash: String, size: Int64, date: Double, reason: SyncHistoryReason, device: String,
        client: String? = nil
    ) {
        self.id = id
        self.path = path
        self.hash = hash
        self.size = size
        self.date = date
        self.reason = reason
        self.device = device
        self.client = client
    }
}

/// Retention of the history: everything for `keepAllDays`, then the newest version of every day until
/// `dailyUntilDays`, then the newest version of every week until `weeklyUntilDays`, then nothing (`docs/06-sync.md`).
public struct HistoryRetention: Codable, Sendable, Equatable {
    public var keepAllDays: Int
    public var dailyUntilDays: Int
    public var weeklyUntilDays: Int

    public init(keepAllDays: Int = 7, dailyUntilDays: Int = 30, weeklyUntilDays: Int = 365) {
        self.keepAllDays = keepAllDays
        self.dailyUntilDays = dailyUntilDays
        self.weeklyUntilDays = weeklyUntilDays
    }

    public static let standard = HistoryRetention()

    /// The versions that stay. `versions` are of any paths; every path is thinned out on its own.
    func kept(_ versions: [HistoryVersion], now: Date, calendar: Calendar) -> [HistoryVersion] {
        var result: [HistoryVersion] = []
        for (_, ofPath) in Dictionary(grouping: versions, by: \.path) {
            var seenDays: Set<Date> = []
            var seenWeeks: Set<Date> = []
            for version in ofPath.sorted(by: { $0.date > $1.date }) {  // newest first: the first of a bucket stays
                let age = now.timeIntervalSince(version.time) / 86400
                if age <= Double(keepAllDays) {
                    result.append(version)
                } else if age <= Double(dailyUntilDays) {
                    if seenDays.insert(calendar.startOfDay(for: version.time)).inserted { result.append(version) }
                } else if age <= Double(weeklyUntilDays) {
                    let week = calendar.dateInterval(of: .weekOfYear, for: version.time)?.start ?? version.time
                    if seenWeeks.insert(week).inserted { result.append(version) }
                }
            }
        }
        return result
    }
}

public enum HistoryError: Error, Equatable, Sendable {
    case versionNotFound(String)
    /// The index knows the version, but its content is missing in the storage.
    case contentMissing(String)
    /// The file changed between the check and the write; nothing was overwritten.
    case changedMeanwhile(String)
}

/// The history of file versions as the app uses it: list, read, restore (see ``VersionRestorer``), thin out.
public protocol VersionHistory: SyncHistory {
    /// Saves a version when a note is saved in the editor, at most once per `saveInterval` per file (10 minutes).
    /// Returns the new version, or `nil` when it was left out.
    @discardableResult
    func recordSave(path: String, data: Data) async throws -> HistoryVersion?
    /// Versions of one path, newest first.
    func versions(of path: String) async throws -> [HistoryVersion]
    /// Every path with at least one version, also of files that no longer exist.
    func paths() async throws -> [String]
    func data(for version: HistoryVersion) async throws -> Data
    /// Applies the retention. Returns the number of removed versions.
    @discardableResult
    func prune() async throws -> Int
    /// The explicit "Smazat historii" action. Nothing else deletes versions apart from the retention.
    func deleteAll() async throws
}

/// Where a ``StoredVersionHistory`` keeps its index and the content blobs: a folder on disk or memory.
public protocol VersionHistoryStorage: Sendable {
    func loadIndex() async throws -> HistoryIndex?
    func saveIndex(_ index: HistoryIndex) async throws
    func blob(hash: String) async throws -> Data?
    func saveBlob(_ data: Data, hash: String) async throws
    func deleteBlob(hash: String) async throws
    func blobHashes() async throws -> Set<String>
    func deleteEverything() async throws
}

/// The index of the history, `index.json` (format version 1).
public struct HistoryIndex: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1
    public var formatVersion = HistoryIndex.currentFormatVersion
    public var versions: [HistoryVersion] = []

    public init(versions: [HistoryVersion] = []) {
        self.versions = versions
    }
}

public enum HistoryIndexError: Error, Equatable, Sendable {
    case unsupportedFormatVersion(Int)
}

/// ``VersionHistory`` over any ``VersionHistoryStorage``. Content is stored once per hash; the index lists the
/// versions. The history is the only copy of older versions, so a damaged or newer index is an error and never
/// silently replaced by an empty one.
public actor StoredVersionHistory: VersionHistory {
    private let storage: any VersionHistoryStorage
    private let deviceName: String
    private let retention: HistoryRetention
    private let saveInterval: TimeInterval
    private let clock: @Sendable () -> Date
    private let calendar: Calendar
    private var index: HistoryIndex?
    private var lastPrune: Date?
    /// Set once the storage was seen to hold no content that no version refers to (and after a cleaning that
    /// finished); cleared when a cleaning fails, so that ``hasLeftovers()`` asks the storage again.
    private var leftoversKnownClean = false
    /// Actor isolation does not hold across `await`: two mutations would each read the index, suspend in the
    /// storage and the later `saveIndex` would drop the version of the earlier one. Every mutation therefore runs
    /// inside ``exclusively(_:)``, one at a time in the order of arrival.
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        storage: any VersionHistoryStorage, deviceName: String, retention: HistoryRetention = .standard,
        saveInterval: TimeInterval = 600, calendar: Calendar = .current,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.deviceName = deviceName
        self.retention = retention
        self.saveInterval = saveInterval
        self.calendar = calendar
        self.clock = clock
    }

    public func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {
        try await preserve(path: path, data: data, reason: reason, client: nil)
    }

    /// `client`: the named program whose write replaces the text (``HistoryVersion/client``).
    public func preserve(path: String, data: Data, reason: SyncHistoryReason, client: String?) async throws {
        try await exclusively {
            _ = try await add(path: path, data: data, reason: reason, client: client, skipIfSameAsLatest: true)
            try await pruneIfDue()
        }
    }

    @discardableResult
    public func recordSave(path: String, data: Data) async throws -> HistoryVersion? {
        try await exclusively {
            let current = try await loadedIndex()
            let now = clock()
            let lastSave = current.versions.filter { $0.path == path && $0.reason == .saved }.map(\.date).max()
            if let lastSave, now.timeIntervalSince1970 - lastSave < saveInterval { return nil }
            let version = try await add(path: path, data: data, reason: .saved, skipIfSameAsLatest: true)
            try await pruneIfDue()
            return version
        }
    }

    public func versions(of path: String) async throws -> [HistoryVersion] {
        try await loadedIndex().versions.filter { $0.path == path }.sorted { $0.date > $1.date }
    }

    public func paths() async throws -> [String] {
        Array(Set(try await loadedIndex().versions.map(\.path))).sorted()
    }

    public func data(for version: HistoryVersion) async throws -> Data {
        guard try await loadedIndex().versions.contains(where: { $0.id == version.id }) else {
            throw HistoryError.versionNotFound(version.id)
        }
        guard let data = try await storage.blob(hash: version.hash) else {
            throw HistoryError.contentMissing(version.id)
        }
        return data
    }

    /// The synchronization moved a file or a folder (``SyncHistory/moved(from:to:)``): the versions of it and of
    /// everything below follow. A failure is not an error of the synchronization: the versions stay where they were.
    public func moved(from source: String, to destination: String) async {
        let below = source + "/"
        _ = try? await movePaths { path in
            if path == source { return destination }
            return path.hasPrefix(below) ? destination + "/" + path.dropFirst(below.count) : nil
        }
    }

    @discardableResult
    public func prune() async throws -> Int {
        try await exclusively { try await pruneNow() }
    }

    private func pruneNow() async throws -> Int {
        var current = try await loadedIndex()
        let now = clock()
        let kept = retention.kept(current.versions, now: now, calendar: calendar)
        let keptIDs = Set(kept.map(\.id))
        let removed = current.versions.filter { !keptIDs.contains($0.id) }
        lastPrune = now
        guard !removed.isEmpty else { return 0 }
        current.versions = current.versions.filter { keptIDs.contains($0.id) }
        // The index first: a blob without a version is harmless, a version without a blob is not.
        try await storage.saveIndex(current)
        index = current
        let used = Set(current.versions.map(\.hash))
        for hash in try await storage.blobHashes() where !used.contains(hash) {
            try await storage.deleteBlob(hash: hash)
        }
        return removed.count
    }

    /// Removes every version of the notes for which `matches` is true (a note that was locked since: the plain text
    /// of it must not stay in a history). Returns how many versions were removed.
    @discardableResult
    public func forget(where matches: @Sendable (String) -> Bool) async throws -> Int {
        try await exclusively {
            var current = try await loadedIndex()
            let before = current.versions.count
            current.versions.removeAll { matches($0.path) }
            guard current.versions.count != before else { return 0 }
            try await storage.saveIndex(current)
            index = current
            try await deleteUnusedBlobs(of: current)
            return before - current.versions.count
        }
    }

    /// Gives the versions the paths their notes have after a move or a rename: `newPath` returns the new path of a
    /// version's path, or `nil` when it stays. Only the index changes, the content is not touched. Versions the
    /// target path has already stay (a note that was moved over the path of a deleted one shares the list with it;
    /// nothing is lost, and every version keeps its own id). Returns how many versions got a new path.
    @discardableResult
    public func movePaths(_ newPath: @Sendable (String) -> String?) async throws -> Int {
        try await exclusively {
            var current = try await loadedIndex()
            var changed = 0
            for position in current.versions.indices {
                guard let moved = newPath(current.versions[position].path), moved != current.versions[position].path
                else { continue }
                current.versions[position].path = moved
                changed += 1
            }
            guard changed > 0 else { return 0 }
            try await storage.saveIndex(current)
            index = current
            return changed
        }
    }

    public func hasVersions(of path: String) async -> Bool {
        guard let current = try? await loadedIndex() else { return false }
        return current.versions.contains { $0.path == path }
    }

    public func hasLeftovers() async -> Bool {
        if leftoversKnownClean { return false }
        guard let current = try? await loadedIndex(), let stored = try? await storage.blobHashes() else { return true }
        let leftovers = !stored.subtracting(Set(current.versions.map(\.hash))).isEmpty
        if !leftovers { leftoversKnownClean = true }
        return leftovers
    }

    /// Replaces every version of `path` by its encrypted content under `lockedPath` (a note that was locked: the
    /// readable text must not stay in the history, docs/16). The encrypted blobs and the index are written first;
    /// the readable blobs nothing else uses are deleted last, so an interruption leaves readable content at worst,
    /// never a version without content. Nothing changes when a version cannot be encrypted. A version whose content
    /// is missing holds no text and is dropped.
    @discardableResult
    public func sealVersions(
        of path: String, as lockedPath: String, using encrypt: @Sendable (Data) -> Data?
    ) async throws -> Int {
        try await exclusively {
            var current = try await loadedIndex()
            let targets = current.versions.indices.filter { current.versions[$0].path == path }
            // An earlier run may have stopped after the index was rewritten and before the readable blobs were
            // deleted: nothing is left to seal then, but the leftovers are still removed.
            guard !targets.isEmpty else {
                try await deleteUnusedBlobs(of: current)
                return 0
            }
            var sealed: [String: SealedContent] = [:]  // by the hash of the readable content
            var dropped: Set<String> = []
            for position in targets {
                let hash = current.versions[position].hash
                guard sealed[hash] == nil else { continue }
                guard let data = try await storage.blob(hash: hash) else {
                    dropped.insert(hash)
                    continue
                }
                guard let encrypted = encrypt(data) else {
                    throw HistoryError.contentMissing(current.versions[position].id)
                }
                sealed[hash] = SealedContent(
                    hash: ContentHash.sha256Hex(encrypted), size: Int64(encrypted.count), data: encrypted)
            }
            for item in sealed.values { try await storage.saveBlob(item.data, hash: item.hash) }
            for position in targets {
                let hash = current.versions[position].hash
                if let item = sealed[hash] {
                    current.versions[position].path = lockedPath
                    current.versions[position].hash = item.hash
                    current.versions[position].size = item.size
                }
            }
            current.versions.removeAll { $0.path == path && dropped.contains($0.hash) }
            try await storage.saveIndex(current)
            index = current
            try await deleteUnusedBlobs(of: current)
            return targets.count
        }
    }

    /// Removes the versions with these ids (the content nothing else uses goes with them).
    @discardableResult
    public func forget(versionIDs: Set<String>) async throws -> Int {
        try await exclusively {
            var current = try await loadedIndex()
            let before = current.versions.count
            current.versions.removeAll { versionIDs.contains($0.id) }
            guard current.versions.count != before else {
                // Nothing to forget, but what an earlier forgetting left behind (a blob whose version is gone) goes now.
                if !leftoversKnownClean { try await deleteUnusedBlobs(of: current) }
                return 0
            }
            try await storage.saveIndex(current)
            index = current
            try await deleteUnusedBlobs(of: current)
            return before - current.versions.count
        }
    }

    /// Removes the oldest versions until the content kept takes at most `limit` bytes (each content counted once).
    /// The versions in `protected` stay even if that exceeds the limit (the one that was just saved).
    /// Returns how many versions were removed.
    @discardableResult
    public func trim(toBytes limit: Int64, protecting protected: Set<String> = []) async throws -> Int {
        try await exclusively {
            var current = try await loadedIndex()
            var sizes: [String: Int64] = [:]
            for version in current.versions { sizes[version.hash] = version.size }
            var total = sizes.values.reduce(0, +)
            guard total > limit else { return 0 }
            var counts: [String: Int] = [:]
            for version in current.versions { counts[version.hash, default: 0] += 1 }
            var removed: Set<String> = []
            for version in current.versions.sorted(by: { $0.date < $1.date }) where total > limit {
                if protected.contains(version.id) { continue }
                removed.insert(version.id)
                counts[version.hash, default: 1] -= 1
                if counts[version.hash] == 0 { total -= version.size }
            }
            current.versions.removeAll { removed.contains($0.id) }
            try await storage.saveIndex(current)
            index = current
            try await deleteUnusedBlobs(of: current)
            return removed.count
        }
    }

    private struct SealedContent {
        var hash: String
        var size: Int64
        var data: Data
    }

    private func deleteUnusedBlobs(of current: HistoryIndex) async throws {
        leftoversKnownClean = false
        let used = Set(current.versions.map(\.hash))
        for hash in try await storage.blobHashes() where !used.contains(hash) {
            try await storage.deleteBlob(hash: hash)
        }
        leftoversKnownClean = true
    }

    public func deleteAll() async throws {
        try await exclusively {
            try await storage.deleteEverything()
            index = HistoryIndex()
        }
    }

    // MARK: Internals

    private func exclusively<T: Sendable>(_ body: () async throws -> T) async rethrows -> T {
        if isLocked {
            await withCheckedContinuation { waiters.append($0) }  // the lock is handed over, `isLocked` stays set
        } else {
            isLocked = true
        }
        defer {
            if waiters.isEmpty {
                isLocked = false
            } else {
                waiters.removeFirst().resume()
            }
        }
        return try await body()
    }

    private func loadedIndex() async throws -> HistoryIndex {
        if let index { return index }
        let loaded = try await storage.loadIndex() ?? HistoryIndex()
        if let index { return index }  // loaded or changed by someone else while this one was suspended
        guard loaded.formatVersion <= HistoryIndex.currentFormatVersion else {
            throw HistoryIndexError.unsupportedFormatVersion(loaded.formatVersion)
        }
        index = loaded
        return loaded
    }

    private func add(
        path: String, data: Data, reason: SyncHistoryReason, client: String? = nil, skipIfSameAsLatest: Bool
    ) async throws -> HistoryVersion? {
        var current = try await loadedIndex()
        let hash = ContentHash.sha256Hex(data)
        let latest = current.versions.filter { $0.path == path }.max { $0.date < $1.date }
        // The newest version is this content already. Not when the retention is about to remove it: the content
        // that is being replaced must stay recoverable, so a fresh version is made (and the old one pruned).
        let latestIsSame = latest.map { $0.hash == hash } ?? false
        let latestStays = latest.map { !retention.kept([$0], now: clock(), calendar: calendar).isEmpty } ?? false
        // Who replaced the text is kept also when the text is a version already (of the editor, of another client).
        let sameReplacer = reason != .replacedByAgent || latest?.client == client
        if skipIfSameAsLatest && latestIsSame && latestStays && sameReplacer { return nil }
        try await storage.saveBlob(data, hash: hash)  // the content first, so an index entry never points nowhere
        let version = HistoryVersion(
            id: UUID().uuidString.lowercased(), path: path, hash: hash, size: Int64(data.count),
            date: clock().timeIntervalSince1970, reason: reason, device: deviceName,
            client: client)
        current.versions.append(version)
        try await storage.saveIndex(current)
        index = current
        return version
    }

    private func pruneIfDue() async throws {
        let now = clock()
        if let lastPrune, now.timeIntervalSince(lastPrune) < 3600 { return }
        _ = try await pruneNow()
    }
}
