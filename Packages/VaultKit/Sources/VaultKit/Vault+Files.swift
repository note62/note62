import Foundation

/// Names of VaultKit's own temporary files (ignored by tree and watchers).
enum TemporaryFile {
    static let prefix = ".n62tmp-"

    static func url(besides destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(prefix + UUID().uuidString)
    }
}

/// Atomic file replacement: temporary file in the same folder, `fsync`, `rename`.
enum AtomicFile {
    /// Replaces (or creates) the file `name` inside the open folder `directory` atomically: temporary file in
    /// the same folder, `fsync`, `renameat`. Everything is done relative to `directory`, so a folder swapped
    /// for a link after the path was checked cannot redirect the write.
    ///
    /// - Parameter path: the path shown in errors (and used by the test hooks).
    static func write(_ data: Data, inDirectory directory: Int32, name: String, path: String) throws {
        let temporaryName = TemporaryFile.prefix + UUID().uuidString
        do {
            var existing = stat()
            let replacing = fstatat(directory, name, &existing, AT_SYMLINK_NOFOLLOW) == 0
            if replacing && existing.st_mode & mode_t(S_IFMT) != mode_t(S_IFREG) {
                throw VaultError.invalidPath(path)  // a link (swapped in meanwhile) or something else
            }
            // A replacement is created readable by its owner only and gets the original mode after everything
            // else (owner, ACL, extended attributes) is in place, so the content is never exposed more widely
            // than the original, not even for a moment. A brand new file has no original: it is created with
            // the default mode `0666` and the kernel applies the process umask. The umask is never read or
            // changed here (changing it is process wide and races with other threads).
            let descriptor = openat(
                directory, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                replacing ? 0o600 : 0o666)
            guard descriptor >= 0 else { throw posixError() }
            defer { close(descriptor) }
            try writeAll(data, to: descriptor, path: path)
            if replacing {
                let original = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if original >= 0 {
                    FileMetadata.copy(from: original, to: descriptor)
                    close(original)
                }
                _ = fchown(descriptor, existing.st_uid, existing.st_gid)  // needs privileges for the owner; best effort
                guard fchmod(descriptor, existing.st_mode & 0o7777) == 0 else { throw posixError() }
            }
            guard renameat(directory, temporaryName, directory, name) == 0 else { throw posixError() }
            _ = fsync(directory)  // make the rename itself durable (best effort)
        } catch let error as VaultError {
            unlinkat(directory, temporaryName, 0)
            throw error
        } catch {
            unlinkat(directory, temporaryName, 0)
            throw VaultError.io(path, error)
        }
    }

    /// Creates the file `name` inside the open folder `directory` only when it does not exist: the content goes
    /// to a temporary file in the same folder (`openat`, `O_EXCL | O_NOFOLLOW`), is `fsync`ed and then published
    /// with the no-replace rename of ``AtomicMove`` (`renameatx_np(RENAME_EXCL)` / `renameat2(RENAME_NOREPLACE)`,
    /// else `linkat`, else the lock file). Everything is relative to `directory`, so a link swapped in for a
    /// folder cannot redirect the write, and a link at `name` is an occupied name that is never followed.
    /// - Throws: ``VaultError/alreadyExists(_:)`` when `name` exists or another creator was first.
    static func create(
        _ data: Data, inDirectory directory: Int32, name: String, path: String, lockPath: String
    ) throws {
        let temporaryName = TemporaryFile.prefix + UUID().uuidString
        do {
            let descriptor = openat(
                directory, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
            guard descriptor >= 0 else { throw posixError() }
            defer { close(descriptor) }
            try writeAll(data, to: descriptor, path: path)
            try AtomicMove.renameWithoutReplacing(
                from: AtomicMove.Location(directory: directory, name: temporaryName),
                to: AtomicMove.Location(directory: directory, name: name),
                isDirectory: false, lockPath: lockPath)
            _ = fsync(directory)  // make the new name durable (best effort)
        } catch let failure as POSIXFailure {
            unlinkat(directory, temporaryName, 0)
            if failure.code == EEXIST { throw VaultError.alreadyExists(path) }
            throw VaultError.io(path: path, message: failure.message)
        } catch let error as VaultError {
            unlinkat(directory, temporaryName, 0)
            throw error
        } catch {
            unlinkat(directory, temporaryName, 0)
            throw VaultError.io(path, error)
        }
    }

    /// Writes all of `data` and `fsync`s the descriptor. A failure of any step (`ENOSPC`, `EIO`, ...) is thrown,
    /// so the caller never replaces a note with a file that may be incomplete.
    private static func writeAll(_ data: Data, to descriptor: Int32, path: String) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Foundation.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw posixError()
                }
                offset += written
            }
        }
        guard fsyncHook.fsync(descriptor, path: path) == 0 else { throw posixError() }
    }

    /// Creates `url` exclusively with `mode` (the kernel applies the umask), writes `data` and `fsync`s it. A failure of any step
    /// (`ENOSPC`, `EIO`, ...) is thrown, so the caller never replaces a note with a file that may be incomplete.
    private static func writeTemporary(_ data: Data, at url: URL, mode: mode_t) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw posixError() }
        defer { close(descriptor) }
        try writeAll(data, to: descriptor, path: url.path)
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    /// Test hook for `fsync` of the temporary file (simulates a full or failing disk). It only applies to files
    /// below `prefix`, so a test cannot disturb other tests running at the same time.
    final class FsyncHook: @unchecked Sendable {
        private let lock = NSLock()
        private var replacements: [String: @Sendable (Int32) -> Int32] = [:]

        /// One hook per prefix, so tests running in parallel in different folders do not replace each other.
        func set(prefix: String, _ function: (@Sendable (Int32) -> Int32)?) {
            lock.lock()
            replacements[prefix] = function
            lock.unlock()
        }

        func fsync(_ descriptor: Int32, path: String) -> Int32 {
            lock.lock()
            let match = replacements.first { path.hasPrefix($0.key) }?.value
            lock.unlock()
            return match?(descriptor) ?? Foundation.fsync(descriptor)
        }
    }

    static let fsyncHook = FsyncHook()

    /// Test hook for `flock` (simulates a file system without lock support), per path prefix.
    final class FlockHook: @unchecked Sendable {
        private let lock = NSLock()
        private var failures: [String: Int32] = [:]

        /// Makes `flock` below `prefix` fail with `code`; `nil` removes the hook.
        func set(prefix: String, failingWith code: Int32?) {
            lock.lock()
            failures[prefix] = code
            lock.unlock()
        }

        func lockFile(_ descriptor: Int32, _ operation: Int32, path: String) -> Int32 {
            lock.lock()
            let code = failures.first { path.hasPrefix($0.key) }?.value
            lock.unlock()
            if let code {
                errno = code
                return -1
            }
            return flock(descriptor, operation)
        }
    }

    static let flockHook = FlockHook()

    /// Test hook for the `link` call (to simulate file systems without hard links).
    final class LinkHook: @unchecked Sendable {
        private let lock = NSLock()
        private var replacement: (@Sendable (String, String) -> Int32)?

        func set(_ function: (@Sendable (String, String) -> Int32)?) {
            lock.lock()
            replacement = function
            lock.unlock()
        }

        func link(_ source: String, _ destination: String) -> Int32 {
            lock.lock()
            let function = replacement
            lock.unlock()
            return function?(source, destination) ?? Foundation.link(source, destination)
        }
    }

    static let linkHook = LinkHook()

    /// A lock file older than this is taken over by the `O_EXCL` fallback (its creator crashed).
    static let staleLockAge: TimeInterval = 10
    private static let lockAttempts = 200
    private static let lockRetryDelay: TimeInterval = 0.025

    /// Creates `destination` only when it does not exist yet. Returns `false` when another creator was first
    /// (the file then holds *its* content, complete). Only complete content is ever published:
    ///
    /// 1. The data is written to a temporary file and `fsync`ed.
    /// 2. Normally it is published with `link`, which fails with `EEXIST` instead of replacing.
    /// 3. Where hard links are unsupported (FAT, exFAT, some network volumes) a lock (`flock` on
    ///    `<destination>.lock`) serializes the creators; under it the non-existence is checked and the
    ///    temporary file is `rename`d into place, then the lock is released. Waiting is bounded.
    static func createExclusively(_ data: Data, at destination: URL) throws -> Bool {
        let temporary = TemporaryFile.url(besides: destination)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try writeTemporary(data, at: temporary, mode: 0o666)
        } catch {
            throw VaultError.io(destination.path, error)
        }
        if linkHook.link(temporary.path, destination.path) == 0 { return true }
        if errno == EEXIST { return false }
        return try publishUnderLock(temporary: temporary, destination: destination)
    }

    private static func publishUnderLock(temporary: URL, destination: URL) throws -> Bool {
        let lockPath = destination.path + ".lock"
        let appeared = { FileKind.of(path: destination.path) != .missing }
        guard let held = try acquireLock(at: lockPath, shouldGiveUp: appeared) else { return false }
        defer { release(held) }
        if FileKind.of(path: destination.path) != .missing { return false }
        guard rename(temporary.path, destination.path) == 0 else {
            throw VaultError.io(path: destination.path, message: String(cString: strerror(errno)))
        }
        sync(destination.deletingLastPathComponent())
        return true
    }

    /// Runs `body` while holding the lock `lockPath`. Waiting is bounded; if the lock cannot be taken the error
    /// is thrown. See ``acquireLock(at:shouldGiveUp:)`` for how the lock works.
    static func withLock<T>(at lockPath: String, _ body: () throws -> T) throws -> T {
        guard let held = try acquireLock(at: lockPath, shouldGiveUp: { false }) else {
            throw VaultError.io(path: lockPath, message: "lock not acquired")
        }
        defer { release(held) }
        return try body()
    }

    private struct HeldLock {
        let descriptor: Int32
        let path: String
        /// `true`: advisory `flock` on the open file. `false`: the lock is the existence of the file itself.
        let usesFlock: Bool
    }

    /// Takes the lock. Returns `nil` when `shouldGiveUp` says the work became unnecessary while waiting.
    ///
    /// The lock is an advisory `flock(LOCK_EX)` on `lockPath`. The kernel drops it when the holder exits or
    /// crashes, so there are no stale locks to take over and therefore nothing that could delete somebody
    /// else's fresh lock. The file is removed at release while it is still locked; a waiter that gets the
    /// lock of an already removed file notices (`fstat` vs `stat` of the path) and starts again.
    ///
    /// Only where `flock` is not supported (some network volumes) the lock falls back to the existence of the
    /// file (`O_CREAT | O_EXCL`), where a lock older than ``staleLockAge`` is taken over; that variant cannot
    /// be perfectly safe against a holder that is slow but alive, which is why it is the last resort.
    private static func acquireLock(at lockPath: String, shouldGiveUp: () -> Bool) throws -> HeldLock? {
        for _ in 0..<lockAttempts {
            // Create exclusively first, so that we know whether the file is ours: a file that only exists
            // because of this attempt must not stay behind when `flock` turns out to be unsupported.
            var createdByUs = true
            var descriptor = open(lockPath, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
            if descriptor < 0 && errno == EEXIST {
                createdByUs = false
                descriptor = open(lockPath, O_RDWR | O_CLOEXEC)
                if descriptor < 0 && errno == ENOENT { continue }  // removed meanwhile: look again
            }
            guard descriptor >= 0 else {
                throw VaultError.io(path: lockPath, message: String(cString: strerror(errno)))
            }
            if flockHook.lockFile(descriptor, LOCK_EX | LOCK_NB, path: lockPath) == 0 {
                if isStillAtPath(descriptor, lockPath) {
                    return HeldLock(descriptor: descriptor, path: lockPath, usesFlock: true)
                }
                close(descriptor)  // the previous holder removed the file meanwhile: look again
                continue
            }
            let code = errno
            // `flock` unsupported (EOPNOTSUPP, ENOTSUP, ENOLCK, ...): remove the file this attempt created
            // (same device and inode), otherwise the fallback would wait for our own leftover.
            if createdByUs && code != EWOULDBLOCK && code != EAGAIN && isStillAtPath(descriptor, lockPath) {
                unlink(lockPath)
            }
            close(descriptor)
            guard code == EWOULDBLOCK || code == EAGAIN else {
                return try acquireByExclusiveFile(at: lockPath, shouldGiveUp: shouldGiveUp)
            }
            if shouldGiveUp() { return nil }
            Thread.sleep(forTimeInterval: lockRetryDelay)
        }
        // Waited long enough: the holder is alive but slow. Prefer the result of its work if it is there.
        if shouldGiveUp() { return nil }
        throw VaultError.io(path: lockPath, message: "timed out waiting for the lock")
    }

    private static func isStillAtPath(_ descriptor: Int32, _ path: String) -> Bool {
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0, stat(path, &current) == 0 else { return false }
        return opened.st_ino == current.st_ino && opened.st_dev == current.st_dev
    }

    private static func acquireByExclusiveFile(at lockPath: String, shouldGiveUp: () -> Bool) throws -> HeldLock? {
        for _ in 0..<lockAttempts {
            let descriptor = open(lockPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
            if descriptor >= 0 { return HeldLock(descriptor: descriptor, path: lockPath, usesFlock: false) }
            guard errno == EEXIST else {
                throw VaultError.io(path: lockPath, message: String(cString: strerror(errno)))
            }
            if shouldGiveUp() { return nil }
            if let age = lockAge(lockPath), age > staleLockAge {
                removeIfUnchanged(lockPath)
            } else {
                Thread.sleep(forTimeInterval: lockRetryDelay)
            }
        }
        if shouldGiveUp() { return nil }
        throw VaultError.io(path: lockPath, message: "timed out waiting for the lock")
    }

    /// Removes a stale lock file only if it is still the very file that was judged stale (same device and
    /// inode, still old); narrows, but cannot close, the window of the fallback variant.
    private static func removeIfUnchanged(_ path: String) {
        var before = stat()
        guard stat(path, &before) == 0, let age = lockAge(path), age > staleLockAge else { return }
        var after = stat()
        guard stat(path, &after) == 0, after.st_ino == before.st_ino, after.st_dev == before.st_dev else { return }
        unlink(path)
    }

    private static func release(_ held: HeldLock) {
        unlink(held.path)  // while still locked, so that waiters see a removed file
        close(held.descriptor)  // also drops the flock
    }

    private static func lockAge(_ path: String) -> TimeInterval? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let modified = attributes?[.modificationDate] as? Date else { return nil }
        return Date().timeIntervalSince(modified)
    }

    private static func sync(_ url: URL) {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }
}

/// Text conventions of note files: UTF-8 without BOM, `\n` line endings, exactly one trailing `\n`.
public enum NoteText {
    /// Normalizes text the way ``Vault/writeNote(_:to:)`` stores it: drops a BOM, converts `\r\n` and `\r`
    /// to `\n`, and ends a non-empty text with exactly one `\n` (empty or newline-only text becomes empty).
    public static func normalized(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        var previousWasCR = false
        for (index, scalar) in text.unicodeScalars.enumerated() {
            if index == 0 && scalar == "\u{FEFF}" { continue }
            if scalar == "\r" {
                output.append("\n")
                previousWasCR = true
                continue
            }
            if !(previousWasCR && scalar == "\n") { output.append(scalar) }
            previousWasCR = false
        }
        while output.last == "\n" { output.removeLast() }
        if !output.isEmpty { output.append("\n") }
        return String(output)
    }

    /// Decodes file content as strict UTF-8 (a leading BOM is dropped). Returns `nil` for invalid UTF-8.
    public static func decode(_ data: Data) -> String? {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let bytes = data.starts(with: bom) ? Array(data.dropFirst(3)) : Array(data)
        return String(validating: bytes, as: UTF8.self)
    }
}

extension Vault {
    // MARK: Reading and writing

    /// Reads a note as UTF-8 text (BOM dropped, line endings untouched). The file is opened without following
    /// links, relative to the folder it lives in.
    /// - Throws: ``VaultError/notFound(_:)``, ``VaultError/notUTF8(_:)``, ``VaultError/symbolicLink(_:)``.
    public func readNote(at path: String) throws -> String {
        _ = try url(for: path)
        let data = try readFileData(components: try VaultPath.validatedComponents(path), path: path)
        guard let text = NoteText.decode(data) else { throw VaultError.notUTF8(path) }
        return text
    }

    /// Writes a note atomically (temporary file next to it, then `rename`), creating missing folders.
    /// The text is stored normalized, see ``NoteText/normalized(_:)``. Returns the normalized text that was
    /// written, so the caller can compare it with what is on disk later.
    @discardableResult
    public func writeNote(_ text: String, to path: String) throws -> String {
        let url = try url(for: path)
        let kind = FileKind.of(path: url.path)
        if kind != .missing && kind != .file { throw VaultError.invalidPath(path) }
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: true, path: path)
        defer { close(directory) }
        let normalized = NoteText.normalized(text)
        try AtomicFile.write(
            Data(normalized.utf8), inDirectory: directory, name: parts[parts.count - 1], path: url.path)
        return normalized
    }

    /// Creates a file with arbitrary content (an attachment) atomically and never replaces: the content is
    /// written to a temporary file, `fsync`ed and published only while `path` does not exist, so a reader sees
    /// either nothing or the whole file. Missing folders are created.
    /// - Throws: ``VaultError/alreadyExists(_:)`` when `path` exists (also when another writer was first),
    ///   ``VaultError/invalidPath(_:)``, ``VaultError/symbolicLink(_:)``.
    public func createFile(_ data: Data, at path: String) throws {
        _ = try url(for: path)
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: true, path: path)
        defer { close(directory) }
        try AtomicFile.create(
            data, inDirectory: directory, name: parts[parts.count - 1], path: path, lockPath: moveLockPath)
    }

    /// Replaces the content of an existing note atomically with exactly this text: no normalization of line endings,
    /// BOM or the final newline (unlike ``writeNote(_:to:)``). For edits that must not touch anything but what
    /// they change, like rewriting links in a file with Windows line endings.
    /// - Throws: ``VaultError/notFound(_:)`` when the note does not exist.
    public func replaceNote(_ text: String, at path: String) throws {
        let url = try url(for: path)
        switch FileKind.of(path: url.path) {
        case .missing: throw VaultError.notFound(path)
        case .file: break
        default: throw VaultError.invalidPath(path)
        }
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
        defer { close(directory) }
        try AtomicFile.write(
            Data(text.utf8), inDirectory: directory, name: parts[parts.count - 1], path: url.path)
    }

    /// Creates a folder (and missing parents). Succeeds when it already exists.
    public func createDirectory(at path: String) throws {
        _ = try url(for: path)
        let directory = try openDirectory(try VaultPath.validatedComponents(path), create: true, path: path)
        close(directory)
    }

    // MARK: Move, rename, trash

    /// Moves or renames a file or folder. Fails with ``VaultError/alreadyExists(_:)`` when the destination
    /// exists (except for a change of letter case of the same item on a case-insensitive volume) or lies inside
    /// the source. Missing destination folders are created.
    ///
    /// The rename is atomic and never replaces: of several concurrent moves to one destination exactly one
    /// succeeds, the others fail and keep their source (see ``AtomicMove``). Across file systems (a mount
    /// point inside the vault) it fails with ``VaultError/io(path:message:)`` (`EXDEV`).
    public func move(from source: String, to destination: String) throws {
        _ = try url(for: source)
        // A symbolic link at the destination is an occupied name (`alreadyExists`), never followed or replaced.
        _ = try resolve(destination, allowTrash: false, finalMayBeLink: true)
        let fromParts = try VaultPath.validatedComponents(source)
        let toParts = try VaultPath.validatedComponents(destination)
        let fromDirectory = try openDirectory(Array(fromParts.dropLast()), create: false, path: source)
        defer { close(fromDirectory) }
        let from = AtomicMove.Location(directory: fromDirectory, name: fromParts[fromParts.count - 1])
        var sourceInfo = stat()
        guard fstatat(from.directory, from.name, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw VaultError.notFound(source)
        }
        if VaultPath.isDescendant(destination, of: source) { throw VaultError.invalidPath(destination) }
        let toDirectory = try openDirectory(Array(toParts.dropLast()), create: true, path: destination)
        defer { close(toDirectory) }
        let to = AtomicMove.Location(directory: toDirectory, name: toParts[toParts.count - 1])
        do {
            var destinationInfo = stat()
            if fstatat(to.directory, to.name, &destinationInfo, AT_SYMLINK_NOFOLLOW) == 0 {
                // Only a rename that differs in letter case (or Unicode normalization) from the source can be the
                // very same item on a case-insensitive volume. Two hard links to one inode have different names
                // and are two items: that is `alreadyExists`, not a rename.
                let sameItem =
                    sourceInfo.st_ino == destinationInfo.st_ino && sourceInfo.st_dev == destinationInfo.st_dev
                guard sameItem, Self.differsOnlyInCase(source, destination) else {
                    throw VaultError.alreadyExists(destination)
                }
                try AtomicMove.renameSameItem(from: from, to: to)
            } else {
                try AtomicMove.renameWithoutReplacing(
                    from: from, to: to, isDirectory: sourceInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                    lockPath: moveLockPath)
            }
        } catch let failure as POSIXFailure {
            throw mapMoveFailure(failure, source: source, destination: destination)
        }
    }

    private var moveLockPath: String { rootURL.path + "/" + Self.metadataFolderName + "/move.lock" }

    private func mapMoveFailure(_ failure: POSIXFailure, source: String, destination: String) -> VaultError {
        switch failure.code {
        case EEXIST, ENOTEMPTY: return .alreadyExists(destination)
        case ENOENT: return .notFound(source)
        default: return .io(path: source, message: failure.message)
        }
    }

    /// Moves a file or folder into `.trash/` at the vault root, keeping its relative path
    /// (`Notes/a.md` becomes `.trash/Notes/a.md`); a name collision gets a numeric suffix
    /// (`a 2.md`). Returns the path inside the trash, relative to the vault root. Like ``move(from:to:)`` the
    /// rename is atomic and never replaces; losing a race for a trash name just picks the next free one.
    @discardableResult
    public func moveToTrash(_ path: String) throws -> String {
        _ = try url(for: path)
        let parts = try VaultPath.validatedComponents(path)
        let fromDirectory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
        defer { close(fromDirectory) }
        let from = AtomicMove.Location(directory: fromDirectory, name: parts[parts.count - 1])
        var sourceInfo = stat()
        guard fstatat(from.directory, from.name, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw VaultError.notFound(path)
        }
        let isDirectory = sourceInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        try requireUsableTrash()
        for _ in 0..<Self.maximumTrashAttempts {
            let target = try trashTarget(for: parts)
            let targetParts = try VaultPath.validatedComponents(target)
            let toDirectory = try openDirectory(Array(targetParts.dropLast()), create: true, path: target)
            defer { close(toDirectory) }
            do {
                try AtomicMove.renameWithoutReplacing(
                    from: from,
                    to: AtomicMove.Location(directory: toDirectory, name: targetParts[targetParts.count - 1]),
                    isDirectory: isDirectory, lockPath: moveLockPath)
                return target
            } catch let failure as POSIXFailure where failure.code == EEXIST || failure.code == ENOTEMPTY {
                continue  // someone took this name meanwhile: look for the next free one
            } catch let failure as POSIXFailure {
                throw mapMoveFailure(failure, source: path, destination: target)
            }
        }
        throw VaultError.noFreeName(parts.joined(separator: "/"))
    }

    /// Path inside `.trash/` for the item. An existing item with the same name, or an existing *file* where a
    /// parent folder would have to be, gets a numeric suffix (`a 2.md`, `Notes 2/a.md`).
    private func trashTarget(for original: [String]) throws -> String {
        var parts = original
        var index = 0
        var counter = 2
        var attempts = 0
        while index < parts.count {
            attempts += 1
            guard attempts <= Self.maximumTrashAttempts else {
                throw VaultError.noFreeName(original.joined(separator: "/"))
            }
            let candidate = ([Self.trashFolderName] + parts[...index]).joined(separator: "/")
            // `lstat`, never following: a symbolic link (also a link to a folder) in the trash is just a taken
            // name, so the next free one is chosen instead of failing, and nothing is ever written through it.
            let kind = try FileKind.inspect(path: rootURL.path + "/" + candidate)
            let isLast = index == parts.count - 1
            let conflict = isLast ? kind != .missing : (kind != .missing && kind != .directory)
            if conflict {
                parts[index] = Self.numbered(original[index], counter)
                counter += 1
            } else {
                index += 1
                counter = 2
            }
        }
        return ([Self.trashFolderName] + parts).joined(separator: "/")
    }

    /// Upper bound for the search of a free name in the trash.
    private static let maximumTrashAttempts = 10_000

    /// `.trash` must be a real folder or not exist yet; a file, link or uninspectable item is an error (the
    /// name search would otherwise never find a free slot below it).
    private func requireUsableTrash() throws {
        let trash = rootURL.path + "/" + Self.trashFolderName
        switch try FileKind.inspect(path: trash) {
        case .missing, .directory: return
        default: throw VaultError.trashUnavailable(Self.trashFolderName)
        }
    }

    private static func numbered(_ name: String, _ counter: Int) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return ext.isEmpty || base.isEmpty ? "\(name) \(counter)" : "\(base) \(counter).\(ext)"
    }

    private static func differsOnlyInCase(_ a: String, _ b: String) -> Bool {
        VaultPath.folded(a).unicodeScalars.elementsEqual(VaultPath.folded(b).unicodeScalars)
            && !a.unicodeScalars.elementsEqual(b.unicodeScalars)
    }
}
