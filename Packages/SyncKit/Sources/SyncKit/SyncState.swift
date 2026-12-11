import Foundation
import VaultKit

/// The last synchronized state of one file (the "base" of the three-way comparison, `docs/06-sync.md`).
public struct SyncBaseEntry: Codable, Sendable, Equatable {
    /// SHA-256 of the content at the last synchronization.
    public var hash: String
    public var size: Int64
    /// Modification time of the local file (seconds since 1970) when the entry was recorded. Together with `size`
    /// it allows a check for a local change without reading the file.
    public var modified: Double
    /// ETag or change tag of the remote file at the last synchronization.
    public var remoteVersion: String
    /// When the entry was recorded (seconds since 1970). A file whose `modified` is close to it could have been
    /// changed again within the same timestamp tick, so it is always hashed ("racy" entries, as in Git).
    public var recordedAt: Double
    /// The remote version was recorded when it could still collide with another write of the same size in the
    /// same time tick (see ``RemoteFileInfo/isRacy``): the remote content is checked before the version is trusted.
    public var remoteRacy: Bool

    public init(
        hash: String, size: Int64, modified: Double, remoteVersion: String, recordedAt: Double, remoteRacy: Bool = false
    ) {
        self.hash = hash
        self.size = size
        self.modified = modified
        self.remoteVersion = remoteVersion
        self.recordedAt = recordedAt
        self.remoteRacy = remoteRacy
    }

    private enum CodingKeys: String, CodingKey {
        case hash, size, modified, remoteVersion, recordedAt, remoteRacy
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hash = try container.decode(String.self, forKey: .hash)
        size = try container.decode(Int64.self, forKey: .size)
        modified = try container.decode(Double.self, forKey: .modified)
        remoteVersion = try container.decode(String.self, forKey: .remoteVersion)
        recordedAt = try container.decode(Double.self, forKey: .recordedAt)
        remoteRacy = try container.decodeIfPresent(Bool.self, forKey: .remoteRacy) ?? false
    }
}

/// Persistent state of one synchronized vault on one device. Stored per vault outside the vault (in
/// `Application Support/Note62/<vaultID>/`), see `docs/06-sync.md`. Deleting it is always safe ("Reset
/// synchronization"): the next run compares both sides by content hash and conflicts instead of overwriting.
///
/// Format (version 1, JSON): `formatVersion`, `remoteIdentifier`, `remoteToken`, `entries` (path to
/// ``SyncBaseEntry``). A file that is absent on both sides has no entry; there are no tombstones, because both
/// sides absent and no entry is the same as "never existed" for the decision table.
public struct SyncState: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    /// ``SyncAdapter/identifier`` of the remote the entries belong to.
    public var remoteIdentifier: String?
    /// Change token of the last complete or incremental listing.
    public var remoteToken: String?
    public var entries: [String: SyncBaseEntry]

    public init(
        formatVersion: Int = SyncState.currentFormatVersion, remoteIdentifier: String? = nil,
        remoteToken: String? = nil, entries: [String: SyncBaseEntry] = [:]
    ) {
        self.formatVersion = formatVersion
        self.remoteIdentifier = remoteIdentifier
        self.remoteToken = remoteToken
        self.entries = entries
    }
}

public enum SyncError: Error, Equatable, Sendable {
    /// The state was written by a newer version of the app.
    case unsupportedStateVersion(Int)
    /// Another ``SyncEngine/sync()`` is running.
    case alreadyRunning
    /// The remote listing lacks so many known files that it looks like a failure of the server, not a deletion.
    /// Nothing was changed. Repeat with ``SyncOptions/allowMassRemoteDeletion`` after the user confirms.
    case suspiciousRemoteDeletion(missing: Int, known: Int)
}

/// Storage of the sync state and of the content of base versions (needed for the three-way merge of text).
public protocol SyncStateStorage: Sendable {
    /// The saved state, `nil` when there is none yet. Throws when it is unreadable (the engine then starts over).
    func loadState() async throws -> SyncState?
    func saveState(_ state: SyncState) async throws
    func baseContent(hash: String) async throws -> Data?
    func saveBaseContent(_ data: Data, hash: String) async throws
    /// Deletes base contents not in `keeping`.
    func pruneBaseContent(keeping hashes: Set<String>) async throws
}

/// Where versions go before sync overwrites or removes them (`docs/06-sync.md`, "Historie verzí").
public protocol SyncHistory: Sendable {
    func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws
}

public enum SyncHistoryReason: String, Sendable, Equatable {
    /// A local file is replaced by a newer remote version.
    case replacedByRemote
    /// A local file is removed because it was deleted remotely.
    case deletedByRemote
    /// A local text is replaced by the merge result.
    case replacedByMerge
}

/// History that keeps nothing. For tests and for platforms where the history is not available.
public struct NoSyncHistory: SyncHistory {
    public init() {}
    public func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {}
}

/// Which paths are synchronized: everything except `docs/06-sync.md` principles (workspace files, Finder litter,
/// VCS data, the trash, temporary files) and the user's own patterns (`.gitignore`-like, see ``IgnoreRules``).
public struct SyncFilter: Sendable, Equatable {
    public var extraPatterns: [String] {
        didSet { rules = Self.makeRules(extraPatterns) }
    }
    private var rules: IgnoreRules

    public init(extraPatterns: [String] = []) {
        self.extraPatterns = extraPatterns
        rules = Self.makeRules(extraPatterns)
    }

    private static func makeRules(_ extra: [String]) -> IgnoreRules {
        IgnoreRules(patterns: builtInPatterns + extra)
    }

    static let builtInPatterns = [".note62/workspace-*.json", ".note62/*.lock", ".note62/*.tmp"]

    func isSyncable(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/") else { return false }
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        return !rules.isIgnoredWithAncestors(path, isDirectory: false)
    }
}

/// Options of one engine.
public struct SyncOptions: Sendable, Equatable {
    /// Name of this device, used in the names of conflict copies.
    public var deviceName: String
    /// Files over this size are not synchronized (`docs/06-sync.md`, "Limity a chyby").
    public var maximumFileSize: Int64
    public var filter: SyncFilter
    /// Proceed even when a complete listing misses most of the known files (see
    /// ``SyncError/suspiciousRemoteDeletion(missing:known:)``).
    public var allowMassRemoteDeletion: Bool
    /// Time zone of the date in conflict copy names.
    public var timeZone: TimeZone
    /// A file whose recorded modification time is closer than this (seconds) to the moment of recording is hashed
    /// again instead of trusted by size and time.
    public var racyWindow: Double

    public init(
        deviceName: String, maximumFileSize: Int64 = 100 * 1024 * 1024, filter: SyncFilter = SyncFilter(),
        allowMassRemoteDeletion: Bool = false, timeZone: TimeZone = .current, racyWindow: Double = 2
    ) {
        self.deviceName = deviceName
        self.maximumFileSize = maximumFileSize
        self.filter = filter
        self.allowMassRemoteDeletion = allowMassRemoteDeletion
        self.timeZone = timeZone
        self.racyWindow = racyWindow
    }
}
