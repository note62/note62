import Foundation

/// What a folder is for (docs/01, "Role složek"). The structure of a vault is never imposed: a role is given to a
/// folder by the user (or by the PARA template) and is stored in `.note62/vault.json`.
public enum FolderRole: String, CaseIterable, Sendable, Hashable {
    /// New and unsorted notes.
    case inbox
    /// Every subfolder is a project.
    case projects
    /// Every subfolder is an area of responsibility.
    case areas
    /// Reference material.
    case resources
    /// Finished and inactive things.
    case archive
    /// The daily notes (docs/03). Besides a folder this role can be "not used": daily notes are off then.
    case journal
    /// The folder where new journals are created (ADR 0015), not to be confused with ``journal``. Without a choice it is
    /// `Journals`, see ``Vault/newJournalsFolder``.
    case newJournals
}

/// The roles of the folders of a vault: at most one folder per role and at most one role per folder. Folders are
/// vault paths (see ``VaultPath``), compared by NFC scalars like everywhere else. Keys of roles this build does not
/// know are kept as they were written, so a newer app's roles survive a rewrite of the file.
public struct FolderRoles: Sendable, Equatable {
    /// Role key to path, known and unknown keys.
    private var entries: [String: String] = [:]
    /// Roles the user does not use (`unusedRoles` of the manifest); never a role that has a folder.
    private var unused: Set<String> = []
    /// Folders whose tasks stay in their notes (docs/07, "Lokální úkoly"). Unlike the roles above this one may be on
    /// any number of folders, so it is a set of its own, `localTaskFolders` in the manifest.
    private var localTasks: [String] = []

    public init() {}

    /// Roles from the `folderRoles` object of `vault.json`. An unusable value for a known role (an absolute or
    /// hidden path, `..`, empty) is dropped; when two roles name one folder the first in ``FolderRole/allCases``
    /// order keeps it.
    init(stored: [String: String]?, unused: [String]? = nil, localTasks: [String]? = nil) {
        for role in FolderRole.allCases {
            guard let value = stored?[role.rawValue], let path = Self.usable(value), !contains(path: path) else {
                continue
            }
            entries[role.rawValue] = path
        }
        // A role of a newer version is kept as written, unless a role of this version has its folder.
        for (key, value) in stored ?? [:] where FolderRole(rawValue: key) == nil && !contains(path: value) {
            entries[key] = value
        }
        // Unused roles of a newer version are kept as written too.
        self.unused = Set((unused ?? []).filter { entries[$0] == nil })
        for value in localTasks ?? [] {
            if let path = Self.usable(value), !hasLocalTasks(path) { self.localTasks.append(path) }
        }
    }

    /// The folders whose tasks stay in their notes (the role "Tasks only in notes"), in the order they were chosen.
    public var localTaskFolders: [String] { localTasks }

    /// True when exactly this folder has the role "Tasks only in notes".
    public func hasLocalTasks(_ path: String) -> Bool {
        let wanted = VaultPath.normalized(path)
        return localTasks.contains { VaultPath.normalized($0) == wanted }
    }

    /// True when the folder or a folder above it has the role "Tasks only in notes": the role covers the subfolders.
    public func isInLocalTaskFolder(_ path: String) -> Bool {
        localTasks.contains { VaultPath.isDescendant(path, of: $0) }
    }

    /// Value for `vault.json` (`nil` for none).
    var storedLocalTasks: [String]? { localTasks.isEmpty ? nil : localTasks }

    /// Gives the role "Tasks only in notes" to the folder `path` or takes it away.
    /// - Throws: ``VaultError/invalidPath(_:)`` for a path no role can have.
    mutating func setLocalTasks(_ path: String, enabled: Bool) throws {
        guard let usable = Self.usable(path) else { throw VaultError.invalidPath(path) }
        let wanted = VaultPath.normalized(usable)
        localTasks.removeAll { VaultPath.normalized($0) == wanted }
        if enabled { localTasks.append(usable) }
    }

    /// True when the user chose not to use `role` (it has no folder then).
    public func isUnused(_ role: FolderRole) -> Bool { unused.contains(role.rawValue) }

    /// Value for `vault.json` (`nil` for none).
    var storedUnused: [String]? { unused.isEmpty ? nil : unused.sorted() }

    /// Marks `role` as not used (it loses its folder) or uses it again (it has no folder until one is chosen).
    mutating func setUnused(_ role: FolderRole, _ value: Bool) {
        if value {
            entries[role.rawValue] = nil
            unused.insert(role.rawValue)
        } else {
            unused.remove(role.rawValue)
        }
    }

    /// The folder of `role`, or `nil` when it has none.
    public subscript(role: FolderRole) -> String? { entries[role.rawValue] }

    /// True when no role is assigned (unknown ones and "Tasks only in notes" included).
    public var isEmpty: Bool { entries.isEmpty && localTasks.isEmpty }

    /// The assigned roles with their folders, in the order of ``FolderRole/allCases``.
    public var assigned: [(role: FolderRole, path: String)] {
        FolderRole.allCases.compactMap { role in self[role].map { (role, $0) } }
    }

    /// A text that changes whenever the folders of the known roles or the folders "Tasks only in notes" change, for
    /// views that have to read again after that.
    public var fingerprint: String {
        (assigned.map { "\($0.role.rawValue)=\($0.path)" } + localTasks.map { "local=\($0)" }).joined(separator: ";")
    }

    /// The role of exactly this folder.
    public func role(of path: String) -> FolderRole? {
        let wanted = VaultPath.normalized(path)
        return FolderRole.allCases.first { role in self[role].map { VaultPath.normalized($0) == wanted } ?? false }
    }

    /// Value for `vault.json` (`nil` for no roles, so the key is left out).
    var stored: [String: String]? { entries.isEmpty ? nil : entries }

    /// Gives `role` the folder `path` (or none for `nil`). The folder must be usable (see ``usable(_:)``) and must
    /// not belong to another role.
    /// - Throws: ``VaultError/invalidPath(_:)``, ``VaultError/alreadyExists(_:)`` when another role has the folder.
    mutating func set(_ role: FolderRole, to path: String?) throws {
        guard let path else {
            entries[role.rawValue] = nil
            return
        }
        guard let usable = Self.usable(path) else { throw VaultError.invalidPath(path) }
        if let owner = owner(of: usable), owner != role.rawValue { throw VaultError.alreadyExists(usable) }
        entries[role.rawValue] = usable
        unused.remove(role.rawValue)
    }

    /// Gives `role` the folder `path` and takes the folder from whichever role had it, for the template.
    mutating func assign(_ role: FolderRole, replacingOwnerOf path: String) throws {
        guard let usable = Self.usable(path) else { throw VaultError.invalidPath(path) }
        if let owner = owner(of: usable) { entries[owner] = nil }
        entries[role.rawValue] = usable
        unused.remove(role.rawValue)
    }

    /// Follows a folder that moved from `source` to `destination` (`nil` when it is gone, as in the trash): the
    /// roles of the folder and of the folders below it move along or are dropped. Returns whether anything
    /// changed.
    @discardableResult
    mutating func follow(from source: String, to destination: String?) -> Bool {
        let sourceCount = VaultPath.components(source).count
        var updates: [String: String?] = [:]
        for (key, path) in entries where VaultPath.isDescendant(path, of: source) {
            guard let destination else {
                updates[key] = .some(nil)
                continue
            }
            // Compared by NFC, but the rest keeps the spelling of the stored path: the folders below the moved one
            // were not renamed.
            let rest = VaultPath.components(path).dropFirst(sourceCount)
            let moved = (VaultPath.components(destination) + rest).joined(separator: "/")
            // A move into a hidden folder leaves a path no role can have: the role ends, like in the trash.
            updates[key] = .some(FolderRole(rawValue: key) != nil && Self.usable(moved) == nil ? nil : moved)
        }
        for (key, value) in updates {
            // A role that still names the destination is stale (the folder was removed outside the app, or the move
            // would have failed): the folder that arrived there owns the destination now.
            if let value, let stale = owner(of: value), stale != key, updates[stale] == nil {
                entries[stale] = nil
            }
        }
        for (key, value) in updates { entries[key] = value }
        let movedLocal = followLocalTasks(from: source, to: destination)
        return !updates.isEmpty || movedLocal
    }

    /// Follows a move with what it says about the folder of new journals: one that was it by default gets the role.
    mutating func follow(_ move: FolderRoleStore.Move) {
        follow(from: move.source, to: move.destination)
        guard move.takesNewJournals, let destination = move.destination, self[.newJournals] == nil else { return }
        // A place no role can have (a hidden folder) leaves the default.
        try? set(.newJournals, to: destination)
    }

    /// The folders with the role "Tasks only in notes" at or below `source` move along (or end, `destination` nil).
    private mutating func followLocalTasks(from source: String, to destination: String?) -> Bool {
        let sourceCount = VaultPath.components(source).count
        var result: [String] = []
        var changed = false
        for path in localTasks {
            guard VaultPath.isDescendant(path, of: source) else {
                result.append(path)
                continue
            }
            changed = true
            guard let destination else { continue }
            let rest = VaultPath.components(path).dropFirst(sourceCount)
            let moved = (VaultPath.components(destination) + rest).joined(separator: "/")
            guard let usable = Self.usable(moved) else { continue }
            let taken = result.contains { VaultPath.normalized($0) == VaultPath.normalized(usable) }
            if !taken { result.append(usable) }
        }
        localTasks = result
        return changed
    }

    /// Equal including the spelling of the paths: `==` of `String` treats NFC and NFD as one, but on a file system
    /// that tells them apart a changed spelling names another folder and has to be written.
    func hasSameSpelling(as other: FolderRoles) -> Bool {
        unused == other.unused
            && localTasks.map { Array($0.unicodeScalars) } == other.localTasks.map { Array($0.unicodeScalars) }
            && entries.mapValues { Array($0.unicodeScalars) } == other.entries.mapValues { Array($0.unicodeScalars) }
    }

    /// The key of whichever role (known or not) has this folder.
    private func owner(of path: String) -> String? {
        let wanted = VaultPath.normalized(path)
        return entries.first { VaultPath.normalized($0.value) == wanted }?.key
    }

    private func contains(path: String) -> Bool {
        let wanted = VaultPath.normalized(path)
        return entries.values.contains { VaultPath.normalized($0) == wanted }
    }

    /// A folder path a role can have: relative, not the root, without `.`, `..` and hidden components. The
    /// spelling is kept as it is (a folder name may begin or end with a space), only empty components and a
    /// trailing slash are dropped.
    static func usable(_ path: String) -> String? {
        guard !path.hasPrefix("/"), !path.unicodeScalars.contains("\0") else { return nil }
        let parts = VaultPath.components(path)
        guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." || $0.hasPrefix(".") }) else {
            return nil
        }
        return parts.joined(separator: "/")
    }
}

/// The roles of a vault, shared by all copies of the (struct) ``Vault``.
final class FolderRoleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var roles: FolderRoles
    private var pendingMoves: [Move] = []

    struct Move {
        let source: String
        let destination: String?
        /// The folder was the one of new journals by default, see ``FolderRoles/follow(_:)``.
        var takesNewJournals = false
    }

    init(_ roles: FolderRoles) { self.roles = roles }

    private final class WeakStore {
        weak var store: FolderRoleStore?
        init(_ store: FolderRoleStore) { self.store = store }
    }
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: WeakStore] = [:]

    /// The store of the vault folder `root`: the one the other opened ``Vault`` values of that folder in this process
    /// already use (they then all see a change of a role at once, docs/01 "Role složek"), else a new one. An opener
    /// that joins takes the roles it just read from `vault.json` as the current ones (pending moves stay applied).
    static func shared(forRoot root: String, roles: FolderRoles) -> FolderRoleStore {
        registryLock.withLock {
            registry = registry.filter { $0.value.store != nil }
            if let live = registry[root]?.store {
                live.commit(roles, replayed: 0)
                return live
            }
            let store = FolderRoleStore(roles)
            registry[root] = WeakStore(store)
            return store
        }
    }

    var value: FolderRoles {
        get { lock.withLock { roles } }
        set { lock.withLock { roles = newValue } }
    }

    /// A folder moved but `vault.json` could not be written: the roles follow in memory and the move is replayed by the
    /// next write. One step, so a concurrent ``commit(_:replayed:)`` cannot drop it.
    func followWithoutWriting(from source: String, to destination: String?, takesNewJournals: Bool = false) {
        let move = Move(source: source, destination: destination, takesNewJournals: takesNewJournals)
        lock.withLock {
            roles.follow(move)
            pendingMoves.append(move)
        }
    }

    /// The roles as they are now in the file (`fresh`), after a write or a read that replayed the first `replayed`
    /// pending moves. Moves that arrived since stay pending and apply to `fresh` in memory.
    func commit(_ fresh: FolderRoles, replayed: Int) {
        lock.withLock {
            pendingMoves.removeFirst(min(replayed, pendingMoves.count))
            var result = fresh
            for move in pendingMoves { result.follow(move) }
            roles = result
        }
    }

    /// Moves that happened but could not be written to `vault.json` yet; they are replayed by the next write.
    var pending: [Move] {
        get { lock.withLock { pendingMoves } }
        set { lock.withLock { pendingMoves = newValue } }
    }
}

/// A weak view of the folder roles of one opened vault: it reads them while some copy of that ``Vault`` is alive and
/// answers `nil` after the last copy is gone (a closed window), so a holder never keeps stale roles alive.
public struct FolderRolesHandle: Sendable {
    private final class Box: @unchecked Sendable {
        weak var store: FolderRoleStore?
        init(_ store: FolderRoleStore) { self.store = store }
    }
    private let box: Box

    init(_ store: FolderRoleStore) { box = Box(store) }

    /// The roles as they are now, or `nil` when the vault they belong to is no longer open.
    public var roles: FolderRoles? { box.store?.value }
}

extension Vault {
    /// A handle that follows the roles of this vault without keeping the vault open.
    public var folderRolesHandle: FolderRolesHandle { FolderRolesHandle(folderRoleStore) }

    /// The folder roles as they are now (docs/01). A role may name a folder that no longer exists (it was moved or
    /// removed outside the app): ``folder(for:)`` tells.
    public var folderRoles: FolderRoles { folderRoleStore.value }

    /// The folder of `role` when it exists as a real folder in the vault, else `nil`.
    public func folder(for role: FolderRole) -> String? {
        guard let path = folderRoles[role], let url = try? url(for: path),
            FileKind.of(path: url.path) == .directory
        else { return nil }
        return path
    }

    /// Names of the folders directly inside the folder of `role` (the areas or the projects), sorted, without
    /// hidden items and links. Empty when the role has no existing folder.
    public func subfolderNames(of role: FolderRole) -> [String] {
        guard let path = folder(for: role), let base = try? url(for: path),
            let names = try? FileManager.default.contentsOfDirectory(atPath: base.path)
        else { return [] }
        return names.filter { name in
            !name.hasPrefix(".") && FileKind.of(path: base.path + "/" + name) == .directory
        }.sorted()
    }

    /// Reads the roles from `vault.json` again (another opener or device may have changed them) and replays the
    /// moves that could not be written; ``folderRoles`` is current afterwards. A file that cannot be read or locked
    /// leaves the roles as they are.
    ///
    /// With `replayingMoves` false (the main thread) the file is only read, without the lock, which can wait: the
    /// moves that wait for a write stay pending and apply to what was read in memory.
    public func refreshFolderRoles(replayingMoves: Bool = true) {
        if replayingMoves, !folderRoleStore.pending.isEmpty {
            try? updateFolderRoles { _ in }
            return
        }
        let url = rootURL.appendingPathComponent(Self.metadataFolderName).appendingPathComponent("vault.json")
        guard let manifest = try? Self.readManifestAndBytesOnce(at: url).manifest else { return }
        folderRoleStore.commit(
            FolderRoles(
                stored: manifest.folderRoles, unused: manifest.unusedRoles, localTasks: manifest.localTaskFolders),
            replayed: 0)
    }

    /// Chooses not to use `role` (or uses it again) and writes `vault.json`. A role that is not used has no folder.
    public func setFolderRole(_ role: FolderRole, unused: Bool) throws {
        try updateFolderRoles { $0.setUnused(role, unused) }
    }

    /// The settings with the daily folder of the role ``FolderRole/journal`` (docs/01); without the role the folder
    /// of `settings.json` stays (`Journal` by default).
    public func resolvingFolderRoles(_ settings: VaultSettings) -> VaultSettings {
        var result = settings
        if let folder = folderRoles[.journal] { result.dailyFolder = folder }
        return result
    }

    /// Migration: a vault with a `dailyFolder` of its own and no journal role gets the role on that folder (when it
    /// exists and has no other role). `dailyFolder` stays as the fallback for older versions.
    public func adoptJournalRole(from settings: VaultSettings) {
        let roles = folderRoles
        guard roles[.journal] == nil, !roles.isUnused(.journal), settings.dailyFolderWasSet,
            folder(for: .journal) == nil, roles.role(of: settings.dailyFolder) == nil,
            let url = try? url(for: settings.dailyFolder), FileKind.of(path: url.path) == .directory
        else { return }
        try? setFolderRole(.journal, to: settings.dailyFolder)
    }

    /// Gives `role` the folder `path`, or takes the role away for `nil`, and writes `vault.json`.
    /// - Throws: ``VaultError/notFound(_:)`` when the folder does not exist, ``VaultError/invalidPath(_:)`` for a
    ///   path that cannot be a role folder (root, hidden, `..`, a file), ``VaultError/alreadyExists(_:)`` when
    ///   the folder has another role, ``VaultError/symbolicLink(_:)``.
    public func setFolderRole(_ role: FolderRole, to path: String?) throws {
        // Checked under the lock of the roles, so a move that is just running is either done before the check
        // (the old folder is refused) or after the assignment (which then follows it).
        try updateFolderRoles { roles in
            if let path {
                let url = try url(for: path)
                switch FileKind.of(path: url.path) {
                case .directory: break
                case .missing: throw VaultError.notFound(path)
                default: throw VaultError.invalidPath(path)
                }
            }
            try roles.set(role, to: path.map(actualSpelling(of:)))
        }
    }

    /// The path with every component spelled as the directory listing has it. On a case-insensitive volume `areas`
    /// and `Areas` are one folder, and a role has to carry the spelling the paths of the notes use, or it would
    /// neither match them nor follow a move; on a case-sensitive one a name that exists as given is kept.
    func actualSpelling(of path: String) -> String {
        var base = rootURL.path
        var result: [String] = []
        for part in VaultPath.components(path) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
            let actual =
                names.contains { $0.unicodeScalars.elementsEqual(part.unicodeScalars) }
                ? part : (names.first { VaultPath.folded($0) == VaultPath.folded(part) } ?? part)
            result.append(actual)
            base += "/" + actual
        }
        return result.joined(separator: "/")
    }

    /// Reads the roles from `vault.json` (another device or opener may have changed them), replays the moves that
    /// could not be written before, applies `change` and writes the file atomically under a lock, so a concurrent
    /// change of the roles is never lost and the rest of the file stays as it is. Nothing is written when the roles
    /// stay as they are.
    func updateFolderRoles(_ change: (inout FolderRoles) throws -> Void) throws {
        try serializingFolderRoles(requireLock: true) { _ in try applyFolderRoleChange(change) }
    }

    /// Runs `body` while holding the lock of the roles (`.note62/vault.json.lock`); `body` is told whether it holds
    /// it. With `requireLock` a lock that cannot be taken is an error. Without it (a physical move, which must not
    /// fail because of the roles) `body` runs unlocked and must not write `vault.json`.
    func serializingFolderRoles<T>(requireLock: Bool, _ body: (_ locked: Bool) throws -> T) throws -> T {
        let lockPath = rootURL.path + "/" + Self.metadataFolderName + "/vault.json.lock"
        var outcome: Result<T, Error>?
        do {
            try AtomicFile.withLock(at: lockPath) { outcome = Result { try body(true) } }
        } catch {
            if outcome == nil && !requireLock { return try body(false) }
            throw error
        }
        return try outcome!.get()
    }

    /// The part of ``updateFolderRoles(_:)`` that runs under the lock (the caller holds it).
    func applyFolderRoleChange(_ change: (inout FolderRoles) throws -> Void) throws {
        do {
            let manifestURL = rootURL.appendingPathComponent(Self.metadataFolderName)
                .appendingPathComponent("vault.json")
            var (current, existing) = try Self.readManifestAndBytes(at: manifestURL)
            let before = FolderRoles(
                stored: current.folderRoles, unused: current.unusedRoles, localTasks: current.localTaskFolders)
            var roles = before
            let pending = folderRoleStore.pending
            for move in pending { roles.follow(move) }
            try change(&roles)
            if !roles.hasSameSpelling(as: before) {
                current.folderRoles = roles.stored
                current.unusedRoles = roles.storedUnused
                current.localTaskFolders = roles.storedLocalTasks
                let data = try Self.encodeManifest(current, keepingUnknownKeysOf: existing)
                let directory = try openDirectory([Self.metadataFolderName], create: false, path: manifestURL.path)
                defer { close(directory) }
                try AtomicFile.write(data, inDirectory: directory, name: "vault.json", path: manifestURL.path)
            }
            // Only the moves this write replayed are done; one that came in meanwhile (without the lock) stays.
            folderRoleStore.commit(roles, replayed: pending.count)
        }
    }

    /// Called after a folder was moved (`destination`) or trashed (`nil`): the roles follow it. The decision is
    /// made on the roles in `vault.json`, not on this value's snapshot, because another opener may have assigned
    /// a role since. The move itself has happened, so a failure to write the file is not an error of the move: the
    /// roles are then right in memory and the move is replayed by the next write.
    ///
    /// With `takesNewJournals` the folder was the one of new journals by default: it gets the role, so that it stays it.
    func followFolderRoles(
        from source: String, to destination: String?, locked: Bool, takesNewJournals: Bool = false
    ) {
        if locked {
            do {
                try applyFolderRoleChange {
                    $0.follow(.init(source: source, destination: destination, takesNewJournals: takesNewJournals))
                }
                return
            } catch {}
        }
        folderRoleStore.followWithoutWriting(
            from: source, to: destination, takesNewJournals: takesNewJournals)
    }
}
