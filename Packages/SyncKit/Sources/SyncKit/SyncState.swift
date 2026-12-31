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

/// How a conflict was resolved (``SyncEngine/resolve(_:with:)``).
public enum ConflictResolutionKind: String, Codable, Sendable, Equatable {
    /// The local version stays, the copy with the remote one is removed.
    case keepMine
    /// The remote version replaces the local one, the copy is removed.
    case keepRemote
    /// A result made by the user replaces the local version, the copy is removed.
    case custom
    /// Both files stay as they are.
    case keepBoth
}

/// A file whose local and remote versions could not be merged (`docs/06-sync.md`, point 4 of the algorithm): the
/// local version stayed where it was, the remote one was saved as `copyPath`. Open conflicts are listed in the
/// synchronization window until the user decides. The contents of the three versions are kept in the base store of
/// the state under their hashes for as long as the conflict is open and for a while after it is resolved, so the
/// resolution can be undone.
public struct SyncConflict: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// The file in conflict; it holds the local version.
    public var path: String
    /// The file with the remote version.
    public var copyPath: String
    /// Hash of the last synchronized version (the base of the comparison), when there was one.
    public var baseHash: String?
    public var localHash: String
    public var remoteHash: String
    /// Seconds since 1970.
    public var createdAt: Double
    /// Device that found the conflict.
    public var device: String
    public var resolution: ConflictResolutionKind?
    public var resolvedAt: Double?
    /// Hash of the file at `path` right after the resolution (`nil` when it was removed), used by the undo.
    public var resultHash: String?
    /// A conflict of a locked note (a remote lock met a local edit): `path` is the encrypted copy of the edit, `copyPath`
    /// the locked note of the other device, both versions are encrypted. Its resolutions never touch the locked
    /// note. `nil` in states saved before this existed (an ordinary conflict).
    public var isLockConflict: Bool?
    /// A conflict of a lock this device started: the encrypted copy at `path` holds the version of the other device
    /// (`remoteHash`) and the locked note at `copyPath` is this device's (`localHash`). `nil`: the copy is the local
    /// edit (a lock of another device).
    public var editIsRemote: Bool?
    /// The server version (ETag) of the readable file the copy was made from, so that a retry reuses the copy.
    public var sourceVersion: String?

    public var isOpen: Bool { resolution == nil }

    public init(
        id: String, path: String, copyPath: String, baseHash: String?, localHash: String, remoteHash: String,
        createdAt: Double, device: String
    ) {
        self.id = id
        self.path = path
        self.copyPath = copyPath
        self.baseHash = baseHash
        self.localHash = localHash
        self.remoteHash = remoteHash
        self.createdAt = createdAt
        self.device = device
    }

    /// Hashes whose content has to be kept for this conflict.
    var contentHashes: Set<String> {
        Set([baseHash, localHash, remoteHash, resultHash].compactMap { $0 })
    }
}

/// Persistent state of one synchronized vault on one device. Stored per vault outside the vault (in
/// `Application Support/Note62/<vaultID>/`), see `docs/06-sync.md`. Deleting it is always safe ("Reset
/// synchronization"): the next run compares both sides by content hash and conflicts instead of overwriting.
///
/// Format (version 1, JSON): `formatVersion`, `remoteIdentifier`, `remoteToken`, `entries` (path to
/// ``SyncBaseEntry``), `conflicts` (``SyncConflict``). A file that is absent on both sides has no entry; there are no tombstones, because both
/// sides absent and no entry is the same as "never existed" for the decision table.
public struct SyncState: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    /// ``SyncAdapter/identifier`` of the remote the entries belong to.
    public var remoteIdentifier: String?
    /// Change token of the last complete or incremental listing.
    public var remoteToken: String?
    /// The scope (filter and size limit) the token was taken under. A token is only used with the same scope: a
    /// change that was left out of an earlier scope is never reported again by an incremental listing.
    public var remoteTokenScope: String?
    public var entries: [String: SyncBaseEntry]
    /// Open and recently resolved conflicts, oldest first.
    public var conflicts: [SyncConflict]
    /// What the remote listings left out, as of the last run: kept with the cursor, because an incremental listing
    /// after a restart does not show an unchanged name again. `nil` in a state that was written before this was
    /// recorded or that never listed: the engine then drops the cursor and lists everything once.
    public var listingIssues: [ListingIssue]?
    /// Paths of the lock journal and of the lock state (`.note62/lock-journal/…`, `lock-keys/…`) that were listed and
    /// could not be downloaded yet (docs/16). The change token moves on without them: an incremental listing would
    /// not name them again, so every run asks the server for these paths itself until they arrive or are gone.
    public var lockRetry: [String]
    /// Folders that were on both sides at the last synchronization (#982), sorted. A folder is deleted on one side only
    /// when it is here and gone from the other. `nil` in a state from before folders were synchronized: the engine
    /// then lists everything once and deletes no folder in that run.
    public var folders: [String]?
    /// Folders of `folders` deleted here that the server keeps, because it cannot delete a folder safely (#1017):
    /// the engine does not make them here again and does not count them as deleted for the safeguards. Sorted.
    public var keptRemoteFolders: [String] = []
    /// No run of this account has got past the first-sync decision yet (``FirstSyncMode``): set by the engine on a
    /// new state, or one started over for another remote. Cleared by the first run that completes or that applied the user's choice, so
    /// an account whose files were all deleted later is no new join. Stored only while set: a state without the key
    /// (also one written before it existed) has synchronized.
    public var awaitsFirstSync: Bool
    /// Paths with the hash of content that is being uploaded and is not recorded yet. A later run that finds that
    /// content on the server (the answer was lost) takes it as the last synchronized one. Stored only when not empty.
    public var sending: [String: String] = [:]
    /// A key file changed here gave way to the one on the server (the password was changed on two devices) and the
    /// user has not been told yet (docs/16). Stored only while set.
    public var lockKeyReplaced = false
    /// The folder the entries describe, written by ``FileSyncStateStorage``. `nil` in a state from before this was
    /// recorded: it is taken for the state of the folder that is open.
    public var folder: SyncedFolder?

    public init(
        formatVersion: Int = SyncState.currentFormatVersion, remoteIdentifier: String? = nil,
        remoteToken: String? = nil, remoteTokenScope: String? = nil, entries: [String: SyncBaseEntry] = [:],
        conflicts: [SyncConflict] = [], listingIssues: [ListingIssue]? = nil, lockRetry: [String] = [],
        awaitsFirstSync: Bool = false
    ) {
        self.awaitsFirstSync = awaitsFirstSync
        self.lockRetry = lockRetry
        self.listingIssues = listingIssues
        self.formatVersion = formatVersion
        self.remoteIdentifier = remoteIdentifier
        self.remoteToken = remoteToken
        self.remoteTokenScope = remoteTokenScope
        self.entries = entries
        self.conflicts = conflicts
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, remoteIdentifier, remoteToken, remoteTokenScope, entries, conflicts, listingIssues
        case lockRetry, folders, keptRemoteFolders, awaitsFirstSync, sending, lockKeyReplaced, folder
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        remoteIdentifier = try container.decodeIfPresent(String.self, forKey: .remoteIdentifier)
        remoteToken = try container.decodeIfPresent(String.self, forKey: .remoteToken)
        remoteTokenScope = try container.decodeIfPresent(String.self, forKey: .remoteTokenScope)
        entries = try container.decode([String: SyncBaseEntry].self, forKey: .entries)
        conflicts = try container.decodeIfPresent([SyncConflict].self, forKey: .conflicts) ?? []
        listingIssues = try container.decodeIfPresent([ListingIssue].self, forKey: .listingIssues)
        lockRetry = try container.decodeIfPresent([String].self, forKey: .lockRetry) ?? []
        folders = try container.decodeIfPresent([String].self, forKey: .folders)
        keptRemoteFolders = try container.decodeIfPresent([String].self, forKey: .keptRemoteFolders) ?? []
        awaitsFirstSync = try container.decodeIfPresent(Bool.self, forKey: .awaitsFirstSync) ?? false
        sending = try container.decodeIfPresent([String: String].self, forKey: .sending) ?? [:]
        lockKeyReplaced = try container.decodeIfPresent(Bool.self, forKey: .lockKeyReplaced) ?? false
        folder = try container.decodeIfPresent(SyncedFolder.self, forKey: .folder)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encodeIfPresent(remoteIdentifier, forKey: .remoteIdentifier)
        try container.encodeIfPresent(remoteToken, forKey: .remoteToken)
        try container.encodeIfPresent(remoteTokenScope, forKey: .remoteTokenScope)
        try container.encode(entries, forKey: .entries)
        try container.encode(conflicts, forKey: .conflicts)
        try container.encodeIfPresent(listingIssues, forKey: .listingIssues)
        // Only when something waits: a state without a queue keeps the format it always had.
        if !lockRetry.isEmpty { try container.encode(lockRetry, forKey: .lockRetry) }
        try container.encodeIfPresent(folders, forKey: .folders)
        if !keptRemoteFolders.isEmpty { try container.encode(keptRemoteFolders, forKey: .keptRemoteFolders) }
        if awaitsFirstSync { try container.encode(true, forKey: .awaitsFirstSync) }
        if !sending.isEmpty { try container.encode(sending, forKey: .sending) }
        if lockKeyReplaced { try container.encode(true, forKey: .lockKeyReplaced) }
        try container.encodeIfPresent(folder, forKey: .folder)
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
    /// The local scan lacks so many known files that it looks like a failure (an unmounted or emptied vault
    /// folder), not a deletion by the user. Nothing was changed. Repeat with
    /// ``SyncOptions/allowMassLocalDeletion`` after the user confirms.
    case suspiciousLocalDeletion(missing: Int, known: Int)
    /// ``SyncEngine/replaceRemoteName(_:)`` was asked for something it does not do: the issue is not a name in another
    /// Unicode form, or the vault has no file that could take its place (the remote copy would be the only one).
    case cannotReplaceRemoteName(String)
    /// The first run of the account found files on both sides and was told to ask (``FirstSyncMode/ask``). Nothing
    /// was transferred. Repeat with another mode (``SyncEngine/setFirstSyncMode(_:)``) after the user chose.
    case firstSyncNeedsDecision(localFiles: Int, remoteFiles: Int)
}

/// Storage of the sync state and of the content of base versions (needed for the three-way merge of text).
public protocol SyncStateStorage: Sendable {
    /// The saved state, `nil` when there is none yet. Throws when it is unreadable (the engine then starts over).
    func loadState() async throws -> SyncState?
    func saveState(_ state: SyncState) async throws
    func baseContent(hash: String) async throws -> Data?
    /// The size of a base content without reading it; `nil` when it is not stored.
    func baseContentSize(hash: String) async throws -> Int?
    func saveBaseContent(_ data: Data, hash: String) async throws
    /// Deletes base contents not in `keeping`.
    func pruneBaseContent(keeping hashes: Set<String>) async throws
}

extension SyncStateStorage {
    public func baseContentSize(hash: String) async throws -> Int? { try await baseContent(hash: hash)?.count }
}

/// Where versions go before sync overwrites or removes them (`docs/06-sync.md`, "Historie verzí").
public protocol SyncHistory: Sendable {
    func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws
    /// Whether the history holds a version of `path`. Asked before a lock of another device is applied (cheap, no
    /// content is read). The default is `false` (a history that keeps nothing).
    func hasVersions(of path: String) async -> Bool
    /// Whether an earlier sealing stopped halfway: readable content that no version refers to is still stored. The
    /// default is `false`.
    func hasLeftovers() async -> Bool
    /// A file or folder was moved or renamed by the synchronization (a change from another device): the versions of
    /// everything under `source` follow it to `destination`. The default does nothing.
    func moved(from source: String, to destination: String) async
    /// A note was locked (`path` became `lockedPath`): every version of `path` is replaced by its encrypted form,
    /// filed under `lockedPath`, and the readable content is removed. Throws, with the readable versions still in
    /// place, when a version cannot be encrypted. Returns the number of versions sealed. The default does nothing.
    @discardableResult
    func sealVersions(
        of path: String, as lockedPath: String, using encrypt: @Sendable (Data) -> Data?
    ) async throws -> Int
}

extension SyncHistory {
    public func hasVersions(of path: String) async -> Bool { false }
    public func hasLeftovers() async -> Bool { false }
    public func moved(from source: String, to destination: String) async {}

    @discardableResult
    public func sealVersions(
        of path: String, as lockedPath: String, using encrypt: @Sendable (Data) -> Data?
    ) async throws -> Int { 0 }
}

public enum SyncHistoryReason: String, Codable, Sendable, Equatable {
    /// A local file is replaced by a newer remote version.
    case replacedByRemote
    /// A local file is removed because it was deleted remotely.
    case deletedByRemote
    /// A local text is replaced by the merge result.
    case replacedByMerge
    /// The note was saved in the editor (snapshot at most every 10 minutes).
    case saved
    /// The file was replaced by an older version restored from the history.
    case beforeRestore
    /// A file is replaced or removed by resolving a conflict.
    case beforeConflictResolution
    /// The local version of a file in conflict.
    case conflictLocal
    /// The remote version of a file in conflict.
    case conflictRemote
    /// A note is replaced by an agent (a write tool of the MCP server of `note62d`, docs/13).
    case replacedByAgent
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
        !SyncedMetadata.isOutsideEngine(path) && isSyncable(path, isDirectory: false)
    }

    /// Whether the folder `path` is synchronized (#982): never `.note62/` or anything in it, whose few synchronized
    /// files are written into their folders by the store.
    func isSyncableFolder(_ path: String) -> Bool {
        guard let first = path.split(separator: "/").first, VaultPath.folded(String(first)) != Vault.metadataFolderName
        else { return false }
        return isSyncable(path, isDirectory: true)
    }

    private func isSyncable(_ path: String, isDirectory: Bool) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/") else { return false }
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        return !rules.isIgnoredWithAncestors(path, isDirectory: isDirectory)
    }
}

/// Options of one engine.
public struct SyncOptions: Sendable, Equatable {
    /// Name of this device, used in the names of conflict copies.
    public var deviceName: String
    /// The language of the app, for the word in the names of conflict copies (``TextLanguage/conflictWord``).
    public var language: TextLanguage = .english
    /// Files over this size are not synchronized (`docs/06-sync.md`, "Limity a chyby").
    public var maximumFileSize: Int64
    public var filter: SyncFilter
    /// Proceed even when a complete listing misses most of the known files (see
    /// ``SyncError/suspiciousRemoteDeletion(missing:known:)``).
    public var allowMassRemoteDeletion: Bool
    /// Proceed even when the local scan misses most of the known files (see
    /// ``SyncError/suspiciousLocalDeletion(missing:known:)``).
    public var allowMassLocalDeletion: Bool
    /// Time zone of the date in conflict copy names.
    public var timeZone: TimeZone
    /// A file whose recorded modification time is closer than this (seconds) to the moment of recording is hashed
    /// again instead of trusted by size and time.
    public var racyWindow: Double
    /// Applies the lock transitions of other devices from the journal (`docs/16`). Off for the conversion to a new place,
    /// which copies the lock state and the journal as they are and must not replay old transitions against an empty place.
    public var replaysLockTransitions = true
    /// What the first run of an account does when both sides hold files (see ``FirstSyncMode``).
    public var firstSync: FirstSyncMode = .merge
    /// The local ID of the vault. When set, the first successful run of the engine applies ``SharedVaultID`` (the
    /// result is ``SyncEngine/sharedVaultID``); `nil` leaves the ID of the server alone.
    public var vaultID: UUID?

    public init(
        deviceName: String, maximumFileSize: Int64 = 100 * 1024 * 1024, filter: SyncFilter = SyncFilter(),
        allowMassRemoteDeletion: Bool = false, allowMassLocalDeletion: Bool = false, timeZone: TimeZone = .current,
        racyWindow: Double = 2
    ) {
        self.deviceName = deviceName
        self.maximumFileSize = maximumFileSize
        self.filter = filter
        self.allowMassRemoteDeletion = allowMassRemoteDeletion
        self.allowMassLocalDeletion = allowMassLocalDeletion
        self.timeZone = timeZone
        self.racyWindow = racyWindow
    }
}
