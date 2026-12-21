import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The files of the vault as WebDAV sees them (docs/13): one folder tree, addressed by relative paths. Everything
/// the sync client of the app needs is here (listing, reading, conditional writes, folders, moves, deletion); the
/// HTTP side is ``DAVEndpoint``.
///
/// **Concurrency.** The blocking file system calls never run on the cooperative pool: reads go to a concurrent
/// queue, every change (a commit of an upload, `DELETE`, `MKCOL`, `MOVE`) to one serial queue. Because changes are
/// serialized, a conditional write compares the version and replaces the file in one step: of two writes with the
/// same `If-Match` exactly one succeeds. Other programs writing into the folder are not excluded; they get the
/// protection a plain file system gives (a file is replaced atomically, never half written).
///
/// **Paths** are untrusted. A path has no empty, `.` or `..` component, no NUL, and no component is a symbolic link:
/// a link in the vault is never followed, so nothing outside the vault can be reached through one. Excluded folders
/// and `.note62/` do not exist for the clients; they are found by name (case and normalization insensitive) and by
/// the identity of the folder (device and inode), so any other spelling of the same folder is hidden too.
final class DAVStore: Sendable {
    struct Entry: Sendable, Equatable {
        var path: String
        var isDirectory: Bool
        var size: Int64
        var modified: Date
        var etag: String
    }

    enum Failure: Error, Equatable {
        /// 404
        case notFound
        /// 409: a folder on the way is missing, or the kinds of source and target differ
        case conflict
        /// 405: the target is of the other kind, or exists (MKCOL)
        case notAllowed
        /// 412: a condition did not hold
        case preconditionFailed
        /// 403: a path that is not allowed (a link, `..`, a name of the server, an overlap)
        case forbidden
        /// 413: the upload went over the limit
        case tooLarge
        /// 507 or an I/O error
        case io(String)
        /// 503: another process (`note62d restore`) holds the lock of the vault for too long; try again
        case busy
    }

    /// The prefix of the temporary files of a write; they are not listed and not served.
    static let temporaryPrefix = ".n62d-tmp-"
    /// A replaced folder is set aside under this prefix (and a note of its name next to it) until the move worked.
    static let asidePrefix = temporaryPrefix + "aside-"
    static let asideNoteSuffix = ".origin"
    /// The name of the folder of the extensions (`.note62d/changes`); it is not a folder of the vault.
    static let reservedName = ".note62d"
    /// The folder of the vault's own metadata: never served.
    static let metadataName = ".note62"

    let root: URL
    /// The folders that do not exist for the clients, as components (the exclusions and `.note62`).
    private let hidden: [[String]]
    private let hiddenKeys: [[String]]
    /// The exclusions alone (no `.note62`): they also hide what the lock state of `.note62` lets through.
    private let excluded: [[String]]
    private let excludedKeys: [[String]]
    private let identity: @Sendable (URL) -> FileID?
    /// The folder the vault was opened as (device and inode); checked before every operation.
    private let rootIdentity: FileID?
    private let renamer: @Sendable (String, String) -> Int32
    let log: @Sendable (String) -> Void
    /// A lock file between processes held while a change is made (`note62d restore` takes the same one).
    private let commitLock: URL?
    let changes = DispatchQueue(label: "note62d.dav.changes")
    let reads = DispatchQueue(label: "note62d.dav.reads", attributes: .concurrent)
    /// The versions of the folders (see ``FolderVersions``): every change below goes through here.
    let folderVersions: FolderVersions

    /// - Parameter excludedFolders: vault-relative folders that are not served (the exclusions of the configuration).
    /// - Parameters:
    ///   - identity: the device and inode of a path (the system's, replaced only by the tests).
    ///   - renamer: `rename(2)` (replaced only by the tests, to make a step fail).
    ///   - log: told what went wrong that nobody else will see (a path inside the vault, never content).
    init(
        root: URL, excludedFolders: [String] = [],
        identity: @escaping @Sendable (URL) -> FileID? = DAVStore.systemIdentity,
        renamer: @escaping @Sendable (String, String) -> Int32 = { rename($0, $1) },
        log: @escaping @Sendable (String) -> Void = { _ in }, commitLock: URL? = nil,
        folderVersions: FolderVersions = FolderVersions()
    ) {
        self.folderVersions = folderVersions
        self.commitLock = commitLock
        self.identity = identity
        self.renamer = renamer
        self.log = log
        self.root = root.standardizedFileURL
        rootIdentity = Self.followedIdentity(root.standardizedFileURL)
        let parts = excludedFolders.map { $0.split(separator: "/").map(String.init) }.filter { !$0.isEmpty }
        excluded = parts
        excludedKeys = parts.map { $0.map(Self.key) }
        hidden = parts + [[Self.metadataName]]
        hiddenKeys = hidden.map { $0.map(Self.key) }
    }

    // MARK: Paths

    /// The components of a relative path, or nil when it is not allowed.
    static func components(of path: String) -> [String]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts {
            if part == "." || part == ".." || part.unicodeScalars.contains("\0") { return nil }
            if part.hasPrefix(temporaryPrefix) { return nil }
        }
        if parts.first == reservedName { return nil }
        return parts
    }

    /// Would a client be allowed to see this path (a valid path, not temporary, not hidden)? Used to decide what goes
    /// into the log of changes.
    func isVisible(_ path: String) -> Bool {
        guard let parts = Self.components(of: path), !parts.isEmpty else { return false }
        return !isHidden(parts)
    }

    struct FileID: Hashable, Sendable {
        var device: UInt64
        var node: UInt64
    }

    static let systemIdentity: @Sendable (URL) -> FileID? = { url in
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileID(device: UInt64(truncatingIfNeeded: info.st_dev), node: UInt64(truncatingIfNeeded: info.st_ino))
    }

    private func fileID(_ url: URL) -> FileID? { identity(url) }

    /// The identity of what a path leads to now (links followed, unlike ``systemIdentity``).
    private static func followedIdentity(_ url: URL) -> FileID? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return FileID(device: UInt64(truncatingIfNeeded: info.st_dev), node: UInt64(truncatingIfNeeded: info.st_ino))
    }

    /// The folder of the vault must still be the one that was opened: when it was moved away and a link (or another
    /// folder) put in its place, every path would lead somewhere else. Refused (500) and logged.
    func verifyRoot() throws {
        guard let rootIdentity, Self.followedIdentity(root) == rootIdentity else {
            log("the folder of the vault is not the one that was opened: refusing to touch it")
            throw Failure.io("the vault folder changed")
        }
    }

    func url(of parts: some Sequence<String>) -> URL {
        var url = root
        for part in parts { url.appendPathComponent(part) }
        return url
    }

    /// Is the path (or a folder above it) hidden: by its name, or because a folder on the way is the very folder
    /// of an exclusion (found through another spelling of its name)? `.note62/` is hidden except for the files and
    /// folders of the lock state (``LockMetadata``, spelled exactly so).
    func isHidden(_ parts: [String]) -> Bool {
        guard !parts.isEmpty else { return false }
        if LockMetadata.isAllowed(parts) { return isHidden(parts, among: excluded, keys: excludedKeys) }
        return isHidden(parts, among: hidden, keys: hiddenKeys)
    }

    private func isHidden(_ parts: [String], among hidden: [[String]], keys hiddenKeys: [[String]]) -> Bool {
        let keys = parts.map(Self.key)
        if hiddenKeys.contains(where: { keys.starts(with: $0) }) { return true }
        let identities = Set(hidden.compactMap { fileID(url(of: $0)) })
        if identities.isEmpty { return false }
        var current = root
        for part in parts {
            current.appendPathComponent(part)
            guard let id = fileID(current) else { return false }
            if identities.contains(id) { return true }
        }
        return false
    }

    /// Does a hidden folder lie below this path? Deleting or moving the path would delete or expose it.
    private func containsHidden(_ parts: [String]) -> Bool {
        let keys = parts.map(Self.key)
        if hiddenKeys.contains(where: { $0.count > keys.count && $0.starts(with: keys) }) { return true }
        guard let target = fileID(url(of: parts)) else { return false }
        for folder in hidden {
            var current = root
            for part in folder.dropLast() {
                current.appendPathComponent(part)
                if fileID(current) == target { return true }
            }
        }
        return false
    }

    /// The real URL of a path; a symbolic link on the way is refused.
    private func resolve(_ parts: [String]) throws -> URL {
        var url = root
        for part in parts {
            url.appendPathComponent(part)
            var info = stat()
            if lstat(url.path, &info) == 0 {
                if info.st_mode & S_IFMT == S_IFLNK { throw Failure.forbidden }
            } else if errno != ENOENT && errno != ENOTDIR {
                throw Failure.io("stat")
            }
        }
        return url
    }

    /// The entry of a file or a folder, nil when there is none (or it is a link or a special file). A path that
    /// cannot be examined (permissions, I/O) is an error, never "nothing there".
    func attributes(_ url: URL, path: String) throws -> Entry? {
        let values: [FileAttributeKey: Any]
        do {
            values = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            var info = stat()
            if lstat(url.path, &info) != 0, errno == ENOENT || errno == ENOTDIR { return nil }
            throw Failure.io("stat")
        }
        guard let type = values[.type] as? FileAttributeType else { throw Failure.io("stat") }
        guard type == .typeRegular || type == .typeDirectory else { return nil }
        let isDirectory = type == .typeDirectory
        let size = (values[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (values[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let node = (values[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        // Size, time and the inode: a rewrite replaces the file (new inode), so even two writes of the same size
        // within one clock tick get different versions.
        let sizePart = String(UInt64(bitPattern: size), radix: 16)
        let timePart = String(modified.timeIntervalSince1970.bitPattern, radix: 16)
        let nodePart = String(node, radix: 16)
        let tag = "\"\(sizePart)-\(timePart)-\(nodePart)\""
        return Entry(path: path, isDirectory: isDirectory, size: size, modified: modified, etag: tag)
    }

    func run<T: Sendable>(
        on queue: DispatchQueue, locked: Bool = true, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let lock = locked && queue === changes ? commitLock : nil
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        try self.verifyRoot()
                        guard let lock else { return try work() }
                        do {
                            return try ProcessLock.exclusiveBlocking(at: lock, work)
                        } catch let failure as ProcessLock.Failure {
                            throw failure.timedOut ? Failure.busy : Failure.io("lock")
                        }
                    })
            }
        }
    }

    // MARK: Reading

    /// The entry of a path (the root is `""`), nil when it does not exist.
    func lookup(_ path: String) async throws -> Entry? {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path) else { throw Failure.forbidden }
            if isHidden(parts) { return nil }
            let entry = try attributes(try resolve(parts), path: parts.joined(separator: "/"))
            return entry.map { versioned($0, parts) }
        }
    }

    /// The entries inside a folder (not the folder itself), sorted by name. Links and special files are left out.
    func children(of path: String) async throws -> [Entry] {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path) else { throw Failure.forbidden }
            if isHidden(parts) { throw Failure.notFound }
            let url = try resolve(parts)
            guard let entry = try attributes(url, path: parts.joined(separator: "/")), entry.isDirectory else {
                throw Failure.notFound
            }
            // A folder that cannot be listed is an error: an empty answer would say "nothing is here".
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            } catch {
                throw Failure.io("list")
            }
            var result: [Entry] = []
            // What `lookup` refuses is not listed: the name of the extensions at the root, the temporary files and
            // the hidden folders.
            for name in names.sorted() {
                if name.hasPrefix(Self.temporaryPrefix) || (parts.isEmpty && name == Self.reservedName) { continue }
                if isHidden(parts + [name]) { continue }
                let child = url.appendingPathComponent(name)
                if let entry = try attributes(child, path: (parts + [name]).joined(separator: "/")) {
                    result.append(versioned(entry, parts + [name]))
                }
            }
            return result
        }
    }

    /// Opens a file for reading, with its entry (the version of exactly these bytes).
    func openFile(_ path: String) async throws -> Reader {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path) else { throw Failure.forbidden }
            if isHidden(parts) { throw Failure.notFound }
            let url = try resolve(parts)
            // The entry is taken before and after the open: when a rewrite slipped in between, ask again.
            for _ in 0..<3 {
                guard let entry = try attributes(url, path: parts.joined(separator: "/")) else {
                    throw Failure.notFound
                }
                guard !entry.isDirectory else { throw Failure.notAllowed }
                guard let handle = Self.openRegular(url) else { throw Failure.io("open") }
                if let again = try attributes(url, path: entry.path), again.etag == entry.etag {
                    return Reader(entry: entry, handle: handle, queue: reads)
                }
                try? handle.close()
            }
            throw Failure.io("changed while opening")
        }
    }

    // MARK: Writing

    enum Condition: Sendable, Equatable {
        case none
        /// `If-None-Match: *`
        case createOnly
        /// `If-Match: <etags>` (any of them)
        case matches([String])
    }

    /// Starts an upload to `path`. Fails at once when the path cannot be written (hidden, a link, a folder in the
    /// way, a missing parent folder), before any byte of the body is read.
    func beginUpload(_ path: String) async throws -> Upload {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path), !parts.isEmpty, !isHidden(parts),
                !LockMetadata.isFolder(parts)
            else { throw Failure.forbidden }
            let url = try resolve(parts)
            let parent = try resolve(Array(parts.dropLast()))
            guard let folder = try attributes(parent, path: ""), folder.isDirectory else { throw Failure.conflict }
            if let existing = try attributes(url, path: ""), existing.isDirectory { throw Failure.notAllowed }
            let temporary = parent.appendingPathComponent(Self.temporaryPrefix + UUID().uuidString)
            // Only the owner may read what is being received, whatever the target's permissions will be.
            let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Failure.io("write") }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            return Upload(temporary: temporary, handle: handle, path: parts)
        }
    }

    /// Replaces the target with the upload if the condition holds. Returns the new entry and whether it was created.
    /// `allowed` is asked inside the serialized operation, right before the rename: a rule of the caller that can
    /// change while the upload is made (a note locked by another client) is not checked on a stale answer.
    func commit(
        _ upload: Upload, condition: Condition, allowed: (@Sendable () -> Bool)? = nil
    ) async throws -> (entry: Entry, created: Bool) {
        do {
            return try await run(on: changes) { [self] in
                guard !isHidden(upload.path), !LockMetadata.isFolder(upload.path) else { throw Failure.forbidden }
                if let allowed, !allowed() { throw Failure.forbidden }
                let url = try resolve(upload.path)
                let existing = try attributes(url, path: upload.path.joined(separator: "/"))
                if let existing, existing.isDirectory { throw Failure.notAllowed }
                if LockMetadata.isVaultIDFile(upload.path) { try ServerVaultID.check(upload, exists: existing != nil) }
                try check(condition, existing: existing)
                // The target's permissions (or the usual ones for a new file) are set before the rename.
                let permissions =
                    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions])
                    ?? Self.newFileMode
                try? FileManager.default.setAttributes(
                    [.posixPermissions: permissions], ofItemAtPath: upload.temporary.path)
                // The bytes reach the disk before the name does, so a crash leaves the old or the new file.
                do {
                    try upload.handle.synchronize()
                    try upload.handle.close()
                } catch {
                    throw Failure.io("sync")
                }
                try moveItem(upload.temporary, url)
                folderVersions.changed(file: upload.path)
                upload.finished = true
                syncFolder(url.deletingLastPathComponent())
                guard let entry = try attributes(url, path: upload.path.joined(separator: "/")) else {
                    throw Failure.io("write")
                }
                return (entry, existing == nil)
            }
        } catch {
            await abort(upload)
            throw error
        }
    }

    /// Creates a folder (not its parents).
    func makeFolder(_ path: String, allowed: (@Sendable () -> Bool)? = nil) async throws {
        try await run(on: changes) { [self] in
            guard let parts = Self.components(of: path), !parts.isEmpty else { throw Failure.notAllowed }
            if isHidden(parts) { throw Failure.forbidden }
            if let allowed, !allowed() { throw Failure.forbidden }
            let url = try resolve(parts)
            guard let folder = try attributes(try resolve(Array(parts.dropLast())), path: ""), folder.isDirectory else {
                throw Failure.conflict
            }
            guard try attributes(url, path: "") == nil else { throw Failure.notAllowed }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                folderVersions.changed(subtree: parts)
            } catch {
                throw Failure.io("mkdir")
            }
            syncFolder(url.deletingLastPathComponent())
        }
    }

    /// Deletes a file or a folder with everything in it. The root cannot be deleted, and neither can a folder that
    /// has a hidden folder in it (the client does not know it is there). `onlyIfEmpty` deletes only an empty folder,
    /// in one step with the check (`rmdir`), so a file put into it by anyone meanwhile stays: anything else is
    /// `preconditionFailed` (#1017).
    func delete(
        _ path: String, condition: Condition, onlyIfEmpty: Bool = false, allowed: (@Sendable () -> Bool)? = nil
    ) async throws {
        try await run(on: changes) { [self] in
            guard let parts = Self.components(of: path), !parts.isEmpty else { throw Failure.forbidden }
            if isHidden(parts) { throw Failure.notFound }
            if LockMetadata.isFolder(parts) || LockMetadata.isVaultIDFile(parts) { throw Failure.forbidden }
            if let allowed, !allowed() { throw Failure.forbidden }
            let url = try resolve(parts)
            guard let existing = try attributes(url, path: parts.joined(separator: "/")).map({ versioned($0, parts) })
            else { throw Failure.notFound }
            try check(condition, existing: existing)
            if existing.isDirectory && containsHidden(parts) { throw Failure.forbidden }
            // Recorded whether or not the removal got through: a folder half deleted has changed too.
            defer { folderVersions.record(existing.isDirectory, parts) }
            if onlyIfEmpty { return try removeEmptyFolder(url, isDirectory: existing.isDirectory) }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw Failure.io("delete")
            }
            syncFolder(url.deletingLastPathComponent())
        }
    }

    /// Moves a file or a folder. Returns whether the destination was created (not replaced). A `condition` that
    /// does not hold for the source is `preconditionFailed` (412) and nothing is touched.
    ///
    /// Refused (403) before anything is touched: the same path, a destination inside the source or the source inside the
    /// destination, a folder with a hidden folder in it (as source or as the destination to replace). A file replaces a
    /// file with one atomic `rename`; a folder replacing a folder is set aside first and deleted only after the move
    /// worked. The kinds must match (409). A rename that only changes the case of a name is a rename, not a replace.
    func move(
        from source: String, to destination: String, overwrite: Bool, condition: Condition = .none
    ) async throws -> Bool {
        try await run(on: changes) { [self] in
            guard let from = Self.components(of: source), !from.isEmpty,
                let to = Self.components(of: destination), !to.isEmpty
            else { throw Failure.forbidden }
            if isHidden(to) { throw Failure.forbidden }
            if isHidden(from) { throw Failure.notFound }
            // Nothing is moved into, out of or inside `.note62/`: the files of the lock state are only written.
            // (Only a CSS snippet may be renamed, to the name of another one: a rename by case is one.)
            let touchesMetadata = LockMetadata.isInside(from.map(Self.key)) || LockMetadata.isInside(to.map(Self.key))
            if touchesMetadata && !(LockMetadata.isSnippetFile(from) && LockMetadata.isSnippetFile(to)) {
                throw Failure.forbidden
            }
            if from == to { throw Failure.forbidden }
            let fromKeys = from.map(Self.key)
            let toKeys = to.map(Self.key)
            let inside = toKeys.count > fromKeys.count && toKeys.starts(with: fromKeys)
            let around = fromKeys.count > toKeys.count && fromKeys.starts(with: toKeys)
            if inside || around { throw Failure.forbidden }
            let sourceURL = try resolve(from)
            let destinationURL = try resolve(to)
            guard let sourceEntry = try attributes(sourceURL, path: "").map({ versioned($0, from) }) else {
                throw Failure.notFound
            }
            // `If-Match` of MOVE is about the source: checked here, in the same serialized step as the rename.
            try check(condition, existing: sourceEntry)
            guard let folder = try attributes(try resolve(Array(to.dropLast())), path: ""), folder.isDirectory else {
                throw Failure.conflict
            }
            if sourceEntry.isDirectory && containsHidden(from) { throw Failure.forbidden }
            defer { syncFolder(destinationURL.deletingLastPathComponent()) }
            // Recorded whether or not the move got through: a step that failed in the middle changed things too.
            defer {
                folderVersions.record(sourceEntry.isDirectory, from)
                folderVersions.record(sourceEntry.isDirectory, to)
            }
            guard let existing = try attributes(destinationURL, path: "") else {
                try moveItem(sourceURL, destinationURL)
                return true
            }
            // The same file under another spelling of its name (a case-insensitive file system).
            // Only a rename that changes the spelling of the name (same folder, same name once case and
            // normalization are ignored) can be the very same item; two hard links to one inode are two items.
            // The folders are compared by identity, not by how their paths are spelled (`Dir/x.md` and `dir/x.md`
            // are one file on a volume that ignores case).
            let parentID = fileID(try resolve(Array(from.dropLast())))
            let otherParentID = fileID(try resolve(Array(to.dropLast())))
            let sameParent = parentID != nil && parentID == otherParentID
            let respelled = sameParent && Self.key(from.last!) == Self.key(to.last!)
            if respelled, let a = fileID(sourceURL), a == fileID(destinationURL) {
                try moveItem(sourceURL, destinationURL)
                return false
            }
            guard overwrite else { throw Failure.preconditionFailed }
            guard existing.isDirectory == sourceEntry.isDirectory else { throw Failure.conflict }
            if existing.isDirectory {
                if containsHidden(to) { throw Failure.forbidden }
                try replaceFolder(source: sourceURL, destination: destinationURL, path: to)
            } else {
                try moveFile(sourceURL, destinationURL)
            }
            return false
        }
    }

    /// Moves a file over another. `rename` between two links of one inode does nothing and the source would stay;
    /// a move leaves one name, so the source is removed then.
    private func moveFile(_ from: URL, _ to: URL) throws {
        try moveItem(from, to)
        guard let id = fileID(from), id == fileID(to) else { return }
        do {
            try FileManager.default.removeItem(at: from)
        } catch {
            throw Failure.io("move")
        }
    }

    func moveItem(_ from: URL, _ to: URL) throws {
        guard renamer(from.path, to.path) == 0 else { throw Failure.io(String(cString: strerror(errno))) }
    }
}

extension DAVStore {
    func check(_ condition: Condition, existing: Entry?) throws {
        switch condition {
        case .none: break
        case .createOnly:
            if existing != nil { throw Failure.preconditionFailed }
        case .matches(let tags):
            guard let existing, tags.contains("*") || tags.contains(where: { Self.sameTag($0, existing.etag) }) else {
                throw Failure.preconditionFailed
            }
        }
    }

    /// ETags compared strongly: a weak tag (`W/"x"`) never matches in `If-Match`.
    static func sameTag(_ candidate: String, _ etag: String) -> Bool {
        !candidate.hasPrefix("W/") && candidate == etag
    }

    /// Writes the entry of the folder itself to disk (the rename is only durable after this).
    func syncFolder(_ url: URL) {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }

    /// A name without case and Unicode normalization differences, for comparing against the exclusions (macOS
    /// volumes are usually case-insensitive, so `private/x.md` would open a file in an excluded `Private`). Where the
    /// file system knows more aliases than this, the identity check in ``isHidden(_:)`` catches them.
    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
    }
}

extension DAVStore {
    /// Opens a regular file for reading, nil for anything else. The type seen by ``attributes(_:path:)`` is only a
    /// first look: a pipe put in the place of the file since then must not hold the thread (a blocking open of a
    /// pipe waits for a writer for ever), and a link must not be followed. So the file is opened without blocking
    /// and the type is checked on the open descriptor.
    static func openRegular(_ url: URL) -> FileHandle? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
