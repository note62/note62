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
    private let identity: @Sendable (URL) -> FileID?
    private let renamer: @Sendable (String, String) -> Int32
    private let log: @Sendable (String) -> Void
    private let changes = DispatchQueue(label: "note62d.dav.changes")
    private let reads = DispatchQueue(label: "note62d.dav.reads", attributes: .concurrent)

    /// - Parameter excludedFolders: vault-relative folders that are not served (the exclusions of the configuration).
    /// - Parameters:
    ///   - identity: the device and inode of a path (the system's, replaced only by the tests).
    ///   - renamer: `rename(2)` (replaced only by the tests, to make a step fail).
    ///   - log: told what went wrong that nobody else will see (a path inside the vault, never content).
    init(
        root: URL, excludedFolders: [String] = [],
        identity: @escaping @Sendable (URL) -> FileID? = DAVStore.systemIdentity,
        renamer: @escaping @Sendable (String, String) -> Int32 = { rename($0, $1) },
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.identity = identity
        self.renamer = renamer
        self.log = log
        self.root = root.standardizedFileURL
        let parts = excludedFolders.map { $0.split(separator: "/").map(String.init) }.filter { !$0.isEmpty }
        hidden = parts + [[Self.metadataName]]
        hiddenKeys = hidden.map { $0.map(Self.key) }
    }

    /// A name without case and Unicode normalization differences, for comparing against the exclusions (macOS
    /// volumes are usually case-insensitive, so `private/x.md` would open a file in an excluded `Private`). Where the
    /// file system knows more aliases than this, the identity check in ``isHidden(_:)`` catches them.
    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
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

    private func url(of parts: some Sequence<String>) -> URL {
        var url = root
        for part in parts { url.appendPathComponent(part) }
        return url
    }

    /// Is the path (or a folder above it) hidden: by its name, or because a folder on the way is the very folder
    /// of an exclusion (found through another spelling of its name)?
    private func isHidden(_ parts: [String]) -> Bool {
        guard !parts.isEmpty else { return false }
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
            let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw Failure.forbidden }
        }
        return url
    }

    private func attributes(_ url: URL, path: String) -> Entry? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
            let type = values[.type] as? FileAttributeType
        else { return nil }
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

    private func run<T: Sendable>(
        on queue: DispatchQueue, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: Reading

    /// The entry of a path (the root is `""`), nil when it does not exist.
    func lookup(_ path: String) async throws -> Entry? {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path) else { throw Failure.forbidden }
            if isHidden(parts) { return nil }
            return attributes(try resolve(parts), path: parts.joined(separator: "/"))
        }
    }

    /// The entries inside a folder (not the folder itself), sorted by name. Links and special files are left out.
    func children(of path: String) async throws -> [Entry] {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path) else { throw Failure.forbidden }
            if isHidden(parts) { throw Failure.notFound }
            let url = try resolve(parts)
            guard let entry = attributes(url, path: parts.joined(separator: "/")), entry.isDirectory else {
                throw Failure.notFound
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return names.sorted().compactMap { name -> Entry? in
                if name.hasPrefix(Self.temporaryPrefix) { return nil }
                if isHidden(parts + [name]) { return nil }
                return attributes(url.appendingPathComponent(name), path: (parts + [name]).joined(separator: "/"))
            }
        }
    }

    /// An open file, read in pieces. The bytes are those of the version in ``entry``: a rewrite replaces the file
    /// (a new inode), the open handle keeps reading the old one.
    final class Reader: @unchecked Sendable {
        let entry: Entry
        private let handle: FileHandle
        private let queue: DispatchQueue
        private var closed = false

        fileprivate init(entry: Entry, handle: FileHandle, queue: DispatchQueue) {
            self.entry = entry
            self.handle = handle
            self.queue = queue
        }

        /// The next piece (at most `length` bytes), empty at the end of the file.
        func next(_ length: Int = 256 * 1024) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(
                        with: Result {
                            do {
                                return try self.handle.read(upToCount: length) ?? Data()
                            } catch {
                                throw Failure.io("read")
                            }
                        })
                }
            }
        }

        func close() {
            queue.async {
                if !self.closed {
                    self.closed = true
                    try? self.handle.close()
                }
            }
        }

        /// A reader nobody closed (the client went away before the body was written) gives its descriptor back here.
        deinit {
            if !closed { try? handle.close() }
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
                guard let entry = attributes(url, path: parts.joined(separator: "/")) else { throw Failure.notFound }
                guard !entry.isDirectory else { throw Failure.notAllowed }
                guard let handle = try? FileHandle(forReadingFrom: url) else { throw Failure.io("open") }
                if let again = attributes(url, path: entry.path), again.etag == entry.etag {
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

    /// A file being received: the bytes go to a temporary file next to the target, which replaces it on ``commit``.
    final class Upload: @unchecked Sendable {
        fileprivate let temporary: URL
        fileprivate let handle: FileHandle
        fileprivate let path: [String]
        fileprivate(set) var written = 0
        fileprivate var finished = false

        fileprivate init(temporary: URL, handle: FileHandle, path: [String]) {
            self.temporary = temporary
            self.handle = handle
            self.path = path
        }
    }

    /// Starts an upload to `path`. Fails at once when the path cannot be written (hidden, a link, a folder in the
    /// way, a missing parent folder), before any byte of the body is read.
    func beginUpload(_ path: String) async throws -> Upload {
        try await run(on: reads) { [self] in
            guard let parts = Self.components(of: path), !parts.isEmpty, !isHidden(parts) else {
                throw Failure.forbidden
            }
            let url = try resolve(parts)
            let parent = try resolve(Array(parts.dropLast()))
            guard let folder = attributes(parent, path: ""), folder.isDirectory else { throw Failure.conflict }
            if let existing = attributes(url, path: ""), existing.isDirectory { throw Failure.notAllowed }
            let temporary = parent.appendingPathComponent(Self.temporaryPrefix + UUID().uuidString)
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil),
                let handle = try? FileHandle(forWritingTo: temporary)
            else { throw Failure.io("write") }
            return Upload(temporary: temporary, handle: handle, path: parts)
        }
    }

    func append(_ upload: Upload, _ data: Data, limit: Int) async throws {
        try await run(on: reads) {
            upload.written += data.count
            guard upload.written <= limit else { throw Failure.tooLarge }
            do {
                try upload.handle.write(contentsOf: data)
            } catch {
                throw Failure.io("write")
            }
        }
    }

    /// Throws the upload away (a failed or refused request). Safe to call after a commit.
    func abort(_ upload: Upload) async {
        _ = try? await run(on: changes) {
            guard !upload.finished else { return }
            upload.finished = true
            try? upload.handle.close()
            try? FileManager.default.removeItem(at: upload.temporary)
        }
    }

    /// Replaces the target with the upload if the condition holds. Returns the new entry and whether it was created.
    func commit(_ upload: Upload, condition: Condition) async throws -> (entry: Entry, created: Bool) {
        do {
            return try await run(on: changes) { [self] in
                guard !isHidden(upload.path) else { throw Failure.forbidden }
                let url = try resolve(upload.path)
                let existing = attributes(url, path: upload.path.joined(separator: "/"))
                if let existing, existing.isDirectory { throw Failure.notAllowed }
                try check(condition, existing: existing)
                if let permissions = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] {
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: permissions], ofItemAtPath: upload.temporary.path)
                }
                // The bytes reach the disk before the name does, so a crash leaves the old or the new file.
                do {
                    try upload.handle.synchronize()
                    try upload.handle.close()
                } catch {
                    throw Failure.io("sync")
                }
                try moveItem(upload.temporary, url)
                upload.finished = true
                syncFolder(url.deletingLastPathComponent())
                guard let entry = attributes(url, path: upload.path.joined(separator: "/")) else {
                    throw Failure.io("write")
                }
                return (entry, existing == nil)
            }
        } catch {
            await abort(upload)
            throw error
        }
    }

    /// Writes the entry of the folder itself to disk (the rename is only durable after this).
    private func syncFolder(_ url: URL) {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }

    /// Creates a folder (not its parents).
    func makeFolder(_ path: String) async throws {
        try await run(on: changes) { [self] in
            guard let parts = Self.components(of: path), !parts.isEmpty else { throw Failure.notAllowed }
            if isHidden(parts) { throw Failure.forbidden }
            let url = try resolve(parts)
            guard let folder = attributes(try resolve(Array(parts.dropLast())), path: ""), folder.isDirectory else {
                throw Failure.conflict
            }
            guard attributes(url, path: "") == nil else { throw Failure.notAllowed }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } catch {
                throw Failure.io("mkdir")
            }
            syncFolder(url.deletingLastPathComponent())
        }
    }

    /// Deletes a file or a folder with everything in it. The root cannot be deleted, and neither can a folder that
    /// has a hidden folder in it (the client does not know it is there).
    func delete(_ path: String, condition: Condition) async throws {
        try await run(on: changes) { [self] in
            guard let parts = Self.components(of: path), !parts.isEmpty else { throw Failure.forbidden }
            if isHidden(parts) { throw Failure.notFound }
            let url = try resolve(parts)
            guard let existing = attributes(url, path: parts.joined(separator: "/")) else { throw Failure.notFound }
            try check(condition, existing: existing)
            if existing.isDirectory && containsHidden(parts) { throw Failure.forbidden }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw Failure.io("delete")
            }
            syncFolder(url.deletingLastPathComponent())
        }
    }

    /// Moves a file or a folder. Returns whether the destination was created (not replaced).
    ///
    /// Refused (403) before anything is touched: the same path, a destination inside the source or the source inside the
    /// destination, a folder with a hidden folder in it (as source or as the destination to replace). A file replaces a
    /// file with one atomic `rename`; a folder replacing a folder is set aside first and deleted only after the move
    /// worked. The kinds must match (409). A rename that only changes the case of a name is a rename, not a replace.
    func move(from source: String, to destination: String, overwrite: Bool) async throws -> Bool {
        try await run(on: changes) { [self] in
            guard let from = Self.components(of: source), !from.isEmpty,
                let to = Self.components(of: destination), !to.isEmpty
            else { throw Failure.forbidden }
            if isHidden(to) { throw Failure.forbidden }
            if isHidden(from) { throw Failure.notFound }
            if from == to { throw Failure.forbidden }
            let fromKeys = from.map(Self.key)
            let toKeys = to.map(Self.key)
            let inside = toKeys.count > fromKeys.count && toKeys.starts(with: fromKeys)
            let around = fromKeys.count > toKeys.count && fromKeys.starts(with: toKeys)
            if inside || around { throw Failure.forbidden }
            let sourceURL = try resolve(from)
            let destinationURL = try resolve(to)
            guard let sourceEntry = attributes(sourceURL, path: "") else { throw Failure.notFound }
            guard let folder = attributes(try resolve(Array(to.dropLast())), path: ""), folder.isDirectory else {
                throw Failure.conflict
            }
            if sourceEntry.isDirectory && containsHidden(from) { throw Failure.forbidden }
            defer { syncFolder(destinationURL.deletingLastPathComponent()) }
            guard let existing = attributes(destinationURL, path: "") else {
                try moveItem(sourceURL, destinationURL)
                return true
            }
            // The same file under another spelling of its name (a case-insensitive file system).
            if let a = fileID(sourceURL), a == fileID(destinationURL) {
                try moveItem(sourceURL, destinationURL)
                return false
            }
            guard overwrite else { throw Failure.preconditionFailed }
            guard existing.isDirectory == sourceEntry.isDirectory else { throw Failure.conflict }
            if existing.isDirectory {
                if containsHidden(to) { throw Failure.forbidden }
                try replaceFolder(source: sourceURL, destination: destinationURL, path: to)
            } else {
                try moveItem(sourceURL, destinationURL)
            }
            return false
        }
    }

    private func moveItem(_ from: URL, _ to: URL) throws {
        guard renamer(from.path, to.path) == 0 else { throw Failure.io(String(cString: strerror(errno))) }
    }

    private func check(_ condition: Condition, existing: Entry?) throws {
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

}

// MARK: Start-up

extension DAVStore {
    /// Replaces the folder `destination` with `source`. The old folder is set aside under a name that says where it
    /// came from (a note next to it), so that a crash in the middle can be undone at the next start.
    private func replaceFolder(source sourceURL: URL, destination destinationURL: URL, path to: [String]) throws {
        let parent = destinationURL.deletingLastPathComponent()
        let asideName = Self.asidePrefix + UUID().uuidString
        let aside = parent.appendingPathComponent(asideName)
        let note = parent.appendingPathComponent(asideName + Self.asideNoteSuffix)
        guard (try? Data(destinationURL.lastPathComponent.utf8).write(to: note)) != nil else {
            throw Failure.io("note")
        }
        do {
            try moveItem(destinationURL, aside)
        } catch {
            try? FileManager.default.removeItem(at: note)
            throw error
        }
        do {
            try moveItem(sourceURL, destinationURL)
        } catch {
            if (try? moveItem(aside, destinationURL)) == nil {
                log(
                    "could not put back the folder '\(to.joined(separator: "/"))': it is set aside as \(asideName)"
                )
            } else {
                try? FileManager.default.removeItem(at: note)
            }
            throw error
        }
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.removeItem(at: note)
    }

    /// Cleans up what a crash left behind, before serving:
    /// - a folder that was set aside while it was being replaced goes back to its place when nothing took it (else
    ///   it is deleted: the move had worked),
    /// - temporary files of uploads (`.n62d-tmp-*`) older than a minute are deleted.
    ///
    /// Only the visible part of the vault is looked at (not `.note62/`, not the excluded folders), and only files with
    /// the prefix of this server: the names of other programs are left alone.
    func removeOrphanedTemporaryFiles(olderThan age: TimeInterval = 60, now: Date = Date()) {
        let fileManager = FileManager.default
        func visit(_ folder: URL, _ parts: [String]) {
            guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names.sorted() {
                let url = folder.appendingPathComponent(name)
                if name.hasPrefix(Self.asidePrefix) {
                    if !name.hasSuffix(Self.asideNoteSuffix) { restoreAside(url, in: folder, parts: parts) }
                } else if name.hasPrefix(Self.temporaryPrefix) {
                    let modified =
                        (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? nil
                    if let modified, now.timeIntervalSince(modified) > age { try? fileManager.removeItem(at: url) }
                } else if !isHidden(parts + [name]), let entry = attributes(url, path: ""), entry.isDirectory {
                    visit(url, parts + [name])
                }
            }
        }
        visit(root, [])
    }

    private func restoreAside(_ aside: URL, in folder: URL, parts: [String]) {
        let fileManager = FileManager.default
        let note = folder.appendingPathComponent(aside.lastPathComponent + Self.asideNoteSuffix)
        guard let data = try? Data(contentsOf: note), let name = String(data: data, encoding: .utf8),
            !name.isEmpty, !name.contains("/")
        else {
            let place = (parts + [aside.lastPathComponent]).joined(separator: "/")
            log("a folder set aside by an interrupted move has no note and is left alone: \(place)")
            return
        }
        defer { try? fileManager.removeItem(at: note) }
        let target = folder.appendingPathComponent(name)
        if attributes(target, path: "") == nil {
            if (try? moveItem(aside, target)) == nil {
                log("could not put back the folder '\((parts + [name]).joined(separator: "/"))'")
            }
        } else {
            try? fileManager.removeItem(at: aside)
        }
    }
}
