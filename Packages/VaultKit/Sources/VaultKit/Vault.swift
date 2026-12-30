import Foundation

/// Content of `.note62/vault.json`.
public struct VaultManifest: Codable, Sendable, Equatable {
    /// Format version written by this build.
    public static let currentFormatVersion = 1

    /// Stable identity of the vault, survives moving or renaming the folder.
    public var vaultID: UUID
    /// Version of the vault format (`docs/02-format.md`). A newer version than this build knows is refused.
    public var formatVersion: Int
    /// Display name (the folder name when the vault was created).
    public var name: String
    /// Folder roles by role name, each value a vault path (docs/01, "Role složek"); `nil` for a vault that has
    /// none, which keeps the file as it was. Use ``FolderRoles`` to read it; unknown keys are kept as written.
    public var folderRoles: [String: String]?
    /// Roles the user chose not to use ("Don't use"), by role name: different from a role that has no folder
    /// yet, which falls back to its default folder. `nil` when there are none.
    public var unusedRoles: [String]?
    /// Folders with the role "Tasks only in notes" (docs/07): their tasks stay out of the overviews. Unlike the
    /// roles in ``folderRoles`` any number of folders may have it. `nil` when there are none.
    public var localTaskFolders: [String]?
    /// The home page of the vault (docs/09), by key (`kind`, `path`); `nil` for none. Use ``HomePage`` to read it.
    public var homePage: [String: String]?
    /// The note of the quick note (docs/09), a vault path; `nil` for none yet. Use ``Vault/loadQuickNote()``.
    public var quickNote: String?
}

/// A folder opened as a Note62 vault.
///
/// A vault is an ordinary folder plus a hidden `.note62/` folder (see `docs/01-architektura.md`). All paths
/// in the API are relative to the root (`/`-separated, see ``VaultPath``). Operations are synchronous and
/// blocking; call them off the main thread for large vaults.
///
/// Symbolic links are never followed: a link to a folder or a file is not part of the vault (the tree
/// reports it as an issue), and read/write/move operations refuse to go through one.
public struct Vault: Sendable {
    /// Name of the hidden metadata folder.
    public static let metadataFolderName = ".note62"
    /// Name of the vault's trash folder (at the vault root, ignored by tree and watchers).
    public static let trashFolderName = ".trash"

    public let rootURL: URL
    public let manifest: VaultManifest
    /// The folder roles, shared by all copies of this value and by every other ``Vault`` opened on the same folder
    /// in this process, and kept current by ``setFolderRole(_:to:)`` and by moves, see ``folderRoles``. (`manifest` stays as it was read when the vault was opened.)
    let folderRoleStore: FolderRoleStore
    public private(set) var ignoreRules: IgnoreRules
    /// What knows which files are not downloaded and downloads them (``SystemCloudFileSource``).
    public let cloud: any CloudFileSource
    /// Open descriptor of the root folder, shared by all copies of this value, see ``verifyRoot()``.
    let rootHandle: RootHandle
    /// The notes this app wrote lately, shared by all copies of this value: what the watcher reports back of them
    /// is no change by somebody else.
    public let ownWrites = OwnWrites()
    /// The notes being locked right now, shared by every window on this folder; every note write checks it.
    public let lockGate: NoteLockGate

    public var id: UUID { manifest.vaultID }
    public var name: String { manifest.name }

    init(
        rootURL: URL, manifest: VaultManifest, ignoreRules: IgnoreRules, rootHandle: RootHandle,
        cloud: any CloudFileSource
    ) {
        self.cloud = cloud
        self.rootHandle = rootHandle
        self.rootURL = rootURL
        self.manifest = manifest
        lockGate = NoteLockGate.shared(forRoot: rootURL)
        // One store per vault folder in the process: a role changed in one window is the role of every window.
        folderRoleStore = FolderRoleStore.shared(
            forRoot: rootURL.path,
            roles: FolderRoles(
                stored: manifest.folderRoles, unused: manifest.unusedRoles, localTasks: manifest.localTaskFolders))
        self.ignoreRules = ignoreRules
    }

    /// Opens `folder` as a vault and creates `.note62/vault.json` (new `vaultID`, current format version) when
    /// it is missing.
    ///
    /// - Parameter ignore: extra ignore rules. When `nil`, the `ignore` array (strings) from
    ///   `.note62/settings.json` is used; only a missing file or a file without the key means "no extra patterns".
    /// - Throws: ``VaultError/invalidManifest(_:)`` when `vault.json` exists but is unreadable,
    ///   ``VaultError/unsupportedFormatVersion(_:)`` when it comes from a newer format,
    ///   ``VaultError/notDownloaded(_:)``, ``VaultError/unreadableSettings(_:)`` or
    ///   ``VaultError/damagedSettings(_:)`` when the ignore rules are not known: nothing that may be ignored is
    ///   then indexed, shown or synchronized (#1321).
    public static func open(
        at folder: URL, ignore: IgnoreRules? = nil, cloud: any CloudFileSource = SystemCloudFileSource()
    ) throws -> Vault {
        var root = URL(fileURLWithPath: folder.standardizedFileURL.path, isDirectory: true)
        // A root that is itself a symbolic link is resolved once, here; from then on the root must be a real
        // folder (see `verifyRoot`).
        if FileKind.of(path: root.path) == .symbolicLink, let resolved = realpath(root.path, nil) {
            root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            free(resolved)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            throw VaultError.notFound(root.path)
        }
        guard isDirectory.boolValue else { throw VaultError.invalidPath(root.path) }
        guard let handle = RootHandle(path: root.path) else { throw VaultError.vaultRootChanged(root.path) }

        let metadata = root.appendingPathComponent(metadataFolderName, isDirectory: true)
        let manifestURL = metadata.appendingPathComponent("vault.json")
        // The metadata folder and the manifest must be real items: a symbolic link would make the vault
        // identity (or a freshly created manifest) live outside the selected folder.
        for item in [metadata, manifestURL] where FileKind.of(path: item.path) == .symbolicLink {
            throw VaultError.symbolicLink(item.path)
        }
        // A manifest or settings that are only a placeholder must not be taken for missing: a new manifest would
        // give the vault another identity, and no ignore rules would let ignored files be synchronized.
        for item in [manifestURL, metadata.appendingPathComponent("settings.json")]
        where CloudPlaceholder.standsIn(for: item.path) {
            cloud.requestDownload(of: item)
            throw VaultError.notDownloaded(item.lastPathComponent)
        }
        let manifest: VaultManifest
        if FileKind.of(path: manifestURL.path) != .missing {
            manifest = try readManifest(at: manifestURL)
        } else {
            do {
                try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
            } catch {
                throw VaultError.io(metadata.path, error)
            }
            let created = VaultManifest(
                vaultID: UUID(), formatVersion: VaultManifest.currentFormatVersion, name: root.lastPathComponent)
            // Exclusive creation: when another opener (thread or process) wins the race, adopt its manifest.
            if try AtomicFile.createExclusively(encodeManifest(created), at: manifestURL) {
                manifest = created
            } else {
                manifest = try readManifest(at: manifestURL)
            }
        }
        var vault = Vault(
            rootURL: root, manifest: manifest, ignoreRules: ignore ?? IgnoreRules(patterns: []), rootHandle: handle,
            cloud: cloud)
        if ignore == nil { vault.ignoreRules = IgnoreRules(patterns: try vault.readIgnorePatterns()) }
        return vault
    }

    /// Reads the manifest of an existing vault. An empty or half-written file (another opener is just
    /// creating it on a file system without atomic publishing) is retried briefly before it is an error.
    static func readManifest(at url: URL) throws -> VaultManifest {
        var attempt = 0
        while true {
            do {
                return try readManifestOnce(at: url)
            } catch VaultError.invalidManifest where attempt < 40 {
                attempt += 1
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    private static func readManifestOnce(at url: URL) throws -> VaultManifest {
        try readManifestAndBytesOnce(at: url).manifest
    }

    /// One read of the file, decoded and returned together with the bytes it was decoded from, so a caller that
    /// needs both (the unknown keys) never mixes two versions of the file.
    static func readManifestAndBytesOnce(at url: URL) throws -> (manifest: VaultManifest, data: Data) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VaultError.invalidManifest("\(url.path): \((error as NSError).localizedDescription)")
        }
        let manifest: VaultManifest
        do {
            manifest = try JSONDecoder().decode(VaultManifest.self, from: data)
        } catch {
            throw VaultError.invalidManifest("\(url.path): \(error)")
        }
        guard manifest.formatVersion <= VaultManifest.currentFormatVersion else {
            throw VaultError.unsupportedFormatVersion(manifest.formatVersion)
        }
        return (manifest, data)
    }

    /// Like ``readManifest(at:)`` with the bytes it was read from.
    static func readManifestAndBytes(at url: URL) throws -> (manifest: VaultManifest, data: Data) {
        var attempt = 0
        while true {
            do {
                return try readManifestAndBytesOnce(at: url)
            } catch VaultError.invalidManifest where attempt < 40 {
                attempt += 1
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    static func encodeManifest(_ manifest: VaultManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(manifest) + Data("\n".utf8)
        } catch {
            throw VaultError.invalidManifest("\(error)")
        }
    }

    /// Like ``encodeManifest(_:)``, but the keys of the top level that `existing` (the file as it is) has and
    /// ``VaultManifest`` does not know stay as they are, so a newer version's data is not lost by a write of this one.
    static func encodeManifest(_ manifest: VaultManifest, keepingUnknownKeysOf existing: Data?) throws -> Data {
        let plain = try encodeManifest(manifest)
        guard let existing, var merged = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any],
            let known = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any]
        else { return plain }
        let knownKeys = [
            "vaultID", "formatVersion", "name", "folderRoles", "unusedRoles", "localTaskFolders", "homePage",
            "quickNote",
        ]
        for key in knownKeys { merged[key] = known[key] }
        for (key, value) in known { merged[key] = value }
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: merged, options: options) else { return plain }
        return data + Data("\n".utf8)
    }

    private func readIgnorePatterns() throws -> [String] {
        let file = "\(Self.metadataFolderName)/settings.json"
        switch VaultSettings.readFile(of: self) {
        case .missing: return []
        case .read(_, let patterns): return patterns
        case .notDownloaded:
            cloud.requestDownload(of: rootURL.appendingPathComponent(file))
            throw VaultError.notDownloaded("settings.json")
        case .unreadable: throw VaultError.unreadableSettings(file)
        case .damaged: throw VaultError.damagedSettings(file)
        }
    }

    // MARK: Root identity

    /// The number (inode) of the vault folder on its volume, as it was opened. A moved or renamed folder keeps it, a
    /// copy has another one.
    public var rootFileNumber: UInt64 { rootHandle.identity.inode }

    /// Checks that the vault folder is still the folder that was opened: `lstat` of the root path must report
    /// a real folder (not a symbolic link) with the same device and inode as the descriptor that is kept open
    /// since ``open(at:ignore:)``. Holding the descriptor keeps the original inode allocated, so a deleted and
    /// recreated folder can never get the same inode number (file systems recycle them at once otherwise). Every operation on content and every
    /// scan calls this first, so a vault that was moved away and replaced by another folder or a symbolic link
    /// is refused instead of being followed to wherever the link points.
    ///
    /// Moves and trash operations are done with `renameat` relative to that descriptor, so they cannot be
    /// redirected by swapping the root path after the check. Reads, writes and folder creation still go
    /// through Foundation's path based APIs: for them the check and the operation are two system calls, and an
    /// attacker who can write to the vault's *parent* folder and wins that race could swap the root in between
    /// (the same applies to the per-component symbolic link check in ``url(for:)``).
    ///
    /// - Throws: ``VaultError/vaultRootChanged(_:)``.
    public func verifyRoot() throws {
        guard RootIdentity.read(path: rootURL.path) == rootHandle.identity else {
            throw VaultError.vaultRootChanged(rootURL.path)
        }
    }

    /// Where the root folder is now, asked of the open descriptor, so it follows the folder when it is moved (for
    /// instance to the Trash). `nil` when the folder is deleted or the system cannot tell.
    public func currentRootLocation() -> URL? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(rootHandle.descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        // Not `String(bytes:encoding:)`: bytes that are not UTF-8 are repaired, not refused.
        // swiftlint:disable:next optional_data_string_conversion
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self), isDirectory: true)
        #else
        // Linux: the link of the open descriptor names where the folder is now.
        guard
            let path = try? FileManager.default.destinationOfSymbolicLink(
                atPath: "/proc/self/fd/\(rootHandle.descriptor)")
        else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
        #endif
    }

    // MARK: Paths

    /// True when the item is not part of the vault's content: the `.note62/` folder at the root or something
    /// matched by the ignore rules.
    public func isExcluded(_ path: String, isDirectory: Bool) -> Bool {
        let parts = VaultPath.components(path)
        if let first = parts.first, VaultPath.folded(first) == Self.metadataFolderName { return true }
        return ignoreRules.isIgnoredWithAncestors(path, isDirectory: isDirectory)
    }

    /// Absolute URL of a vault-relative path. Never follows symbolic links.
    ///
    /// - Throws: ``VaultError/invalidPath(_:)`` for empty, absolute or `..` paths and for anything inside
    ///   `.note62/` or `.trash/` (those have their own API), ``VaultError/symbolicLink(_:)`` when the path
    ///   or one of its existing parents is a symbolic link.
    public func url(for path: String) throws -> URL {
        try resolve(path, allowTrash: false)
    }

    /// - Parameter finalMayBeLink: the last component may be a symbolic link (it is then just an occupied name, as
    ///   for the destination of a move); links in the parent components are always refused.
    func resolve(_ path: String, allowTrash: Bool, finalMayBeLink: Bool = false) throws -> URL {
        try verifyRoot()
        let parts = try VaultPath.validatedComponents(path)
        let first = VaultPath.folded(parts[0])
        if first == Self.metadataFolderName || (!allowTrash && first == Self.trashFolderName) {
            throw VaultError.invalidPath(path)
        }
        var current = rootURL.path
        for (index, part) in parts.enumerated() {
            current += "/" + part
            if finalMayBeLink && index == parts.count - 1 { continue }
            if FileKind.of(path: current) == .symbolicLink { throw VaultError.symbolicLink(path) }
        }
        // Defense in depth: whatever the validation above let through, the final path must lie strictly below
        // the vault root, compared by whole components of the standardized path.
        // Lexical comparison on purpose: `standardizedFileURL` resolves symbolic links of existing items only
        // (`/var` vs `/private/var`), which would make root and not-yet-existing results disagree.
        let result = URL(fileURLWithPath: current)
        let rootComponents = VaultPath.components(rootURL.path)
        let resultComponents = VaultPath.components(result.path)
        guard resultComponents.count > rootComponents.count,
            zip(rootComponents, resultComponents).allSatisfy({ $0.unicodeScalars.elementsEqual($1.unicodeScalars) })
        else { throw VaultError.invalidPath(path) }
        return result
    }

    /// Relative path of a file URL inside the vault, or `nil` when it lies outside. A path that reaches the vault
    /// through a symbolic link (`/tmp` for `/private/tmp`, a linked parent folder) is resolved before it is
    /// compared, so it gives the same answer as the real path.
    public func relativePath(of url: URL) -> String? {
        relativePath(root: rootURL.path, path: url.standardizedFileURL.path)
            ?? relativePath(root: Self.resolvingSymlinks(rootURL.path), path: Self.resolvingSymlinks(url.path))
    }

    private func relativePath(root: String, path: String) -> String? {
        let rootParts = VaultPath.components(root)
        let urlParts = VaultPath.components(path)
        guard VaultPath.isDescendant(urlParts.joined(separator: "/"), of: rootParts.joined(separator: "/")),
            urlParts.count >= rootParts.count
        else { return nil }
        return urlParts.dropFirst(rootParts.count).joined(separator: "/")
    }

    /// `path` with the symbolic links of its existing part resolved: the deepest ancestor that exists is resolved
    /// and the rest is appended as it is. A link at the very end is kept (it is the item itself, not its target).
    private static func resolvingSymlinks(_ path: String) -> String {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        var rest: [String] = []
        while url.path != "/" {
            rest.insert(url.lastPathComponent, at: 0)
            url = url.deletingLastPathComponent()
            if let resolved = realpath(url.path, nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                return (base == "/" ? "" : base) + "/" + rest.joined(separator: "/")
            }
        }
        return path
    }
}

/// Device and inode of the vault root folder.
struct RootIdentity: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64

    /// Identity of a real folder at `path` (`lstat`, so a symbolic link yields `nil`), or `nil`.
    static func read(path: String) -> RootIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }
        return RootIdentity(
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino))
    }
}

/// Keeps the root folder open. A class so that every copy of the (struct) ``Vault`` shares one descriptor, which
/// is closed when the last copy goes away.
final class RootHandle: @unchecked Sendable {
    let descriptor: Int32
    let identity: RootIdentity

    init?(path: String) {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            close(fd)
            return nil
        }
        descriptor = fd
        identity = RootIdentity(
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino))
    }

    deinit { close(descriptor) }
}

/// Kind of a file system item as seen by `lstat` (links are not followed).
enum FileKind: Equatable {
    case file, directory, symbolicLink, other, missing

    /// Like ``of(path:)``, but an item that cannot be inspected (anything but "does not exist") is an error
    /// instead of being treated as present.
    static func inspect(path: String) throws -> FileKind {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            let code = (error as NSError).code
            if code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT) {
                return .missing
            }
            throw VaultError.io(path, error)
        }
        return of(path: path)
    }

    static func of(path: String) -> FileKind {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            // Only "does not exist" is `missing`; an item we cannot stat (permissions, I/O) is treated as
            // present, so callers never write over or through something they could not inspect.
            let code = (error as NSError).code
            let noSuchFile = code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT)
            return noSuchFile ? .missing : .other
        }
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular: return .file
        case .typeDirectory: return .directory
        case .typeSymbolicLink: return .symbolicLink
        default: return .other
        }
    }
}
