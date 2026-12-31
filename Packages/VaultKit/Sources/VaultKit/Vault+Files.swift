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
        let temporaryName = try stageReplacement(data, inDirectory: directory, name: name, path: path)
        guard renameat(directory, temporaryName, directory, name) == 0 else {
            let failure = posixError()
            unlinkat(directory, temporaryName, 0)
            throw VaultError.io(path, failure)
        }
        _ = fsync(directory)  // make the rename itself durable (best effort)
    }

    /// Writes `data` to a new temporary file next to `name` (complete, `fsync`ed, with the metadata of the file it
    /// is going to replace) and returns its name inside `directory`. On a failure the temporary file is removed.
    static func stageReplacement(
        _ data: Data, inDirectory directory: Int32, name: String, path: String
    ) throws -> String {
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
            return temporaryName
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

    static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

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

    /// Like ``withLock(at:_:)`` but gives up after `attempts` tries (about 25 ms apart) instead of waiting for a
    /// busy holder: returns `false` without running `body` when the lock stayed taken.
    static func withLockIfFree(at lockPath: String, attempts: Int, _ body: () -> Void) throws -> Bool {
        var tries = 0
        let held = try acquireLock(
            at: lockPath,
            shouldGiveUp: {
                tries += 1
                return tries >= attempts
            })
        guard let held else { return false }
        defer { release(held) }
        body()
        return true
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

/// Text conventions of note files: UTF-8 without BOM, `\n` line endings, exactly one trailing `\n` for a new note.
/// A note that exists keeps its BOM and its line endings when it is saved (``stored(_:like:)``).
public enum NoteText {
    /// Normalizes text the way ``Vault/writeNote(_:to:)`` stores it: drops a BOM, converts `\r\n` and `\r`
    /// to `\n`, and ends a non-empty text with exactly one `\n` (empty or newline-only text becomes empty).
    public static func normalized(_ text: String) -> String {
        // Most text is stored in this form already (and is normalized again on every save): one scan of the bytes
        // is enough to see that.
        if isNormalized(text) { return text }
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

    /// ``normalized(_:)`` for the file at `path`: a data file (JSON, YAML, #832) keeps every line at the end as it is,
    /// because the lines can mean something there (`|+` in YAML); only the BOM and the line endings are normalized.
    public static func normalized(_ text: String, at path: String) -> String {
        DataFile.isDataFile(path) ? normalizedKeepingEnd(text) : normalized(text)
    }

    /// The BOM and the line endings normalized, the end of the text untouched.
    static func normalizedKeepingEnd(_ text: String) -> String {
        if !text.utf8.contains(0x0D), text.unicodeScalars.first != "\u{FEFF}" { return text }
        return withLineFeeds(text)
    }

    /// Whether ``normalized(_:)`` would return `text` as it is.
    private static func isNormalized(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard bytes.count != 1 else { return false }
            if bytes.isEmpty { return true }
            if bytes[bytes.count - 1] != 0x0A || bytes[bytes.count - 2] == 0x0A { return false }
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { return false }
            return !bytes.contains(0x0D)
        }
    }

    /// Decodes file content as strict UTF-8 (a leading BOM is dropped). Returns `nil` for invalid UTF-8.
    public static func decode(_ data: Data) -> String? {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let bytes = data.starts(with: bom) ? Array(data.dropFirst(3)) : Array(data)
        return String(validating: bytes, as: UTF8.self)
    }
}

extension Vault {
    /// The suffix of the file of a locked note (`Note.md` -> `Note.md.n62lock`).
    public static let lockedSuffix = ".n62lock"

    // MARK: Reading and writing

    /// Reads a note as UTF-8 text (BOM dropped, line endings untouched). The file is opened without following
    /// links, relative to the folder it lives in.
    /// - Throws: ``VaultError/notFound(_:)``, ``VaultError/notUTF8(_:)``, ``VaultError/symbolicLink(_:)``.
    ///
    /// With `maxBytes` the file is never read beyond that size: a larger one throws ``VaultError/fileTooLarge(_:)``.
    public func readNote(at path: String, maxBytes: Int? = nil) throws -> String {
        _ = try url(for: path)
        let data = try readFileData(
            components: try VaultPath.validatedComponents(path), path: path, maxBytes: maxBytes)
        guard let text = NoteText.decode(data) else { throw VaultError.notUTF8(path) }
        return text
    }

    /// Like ``readNote(at:maxBytes:)``, and tells whether the file started with a UTF-8 BOM (it is not in the text).
    /// For edits that write the note back with ``replaceNote(_:at:ifUnchangedFrom:)`` and must keep the BOM: the BOM
    /// and the text come from one read, so they cannot disagree.
    public func readNoteKeepingBOM(at path: String, maxBytes: Int? = nil) throws -> (text: String, hasBOM: Bool) {
        _ = try url(for: path)
        let data = try readFileData(
            components: try VaultPath.validatedComponents(path), path: path, maxBytes: maxBytes)
        guard let text = NoteText.decode(data) else { throw VaultError.notUTF8(path) }
        return (text, data.starts(with: [0xEF, 0xBB, 0xBF]))
    }

    /// Writes a note atomically (temporary file next to it, then `rename`), creating missing folders.
    /// The text is stored normalized, see ``NoteText/normalized(_:)``, and an existing note keeps its BOM and line
    /// endings (``NoteText/stored(_:like:)``). Returns the normalized text that was written, so the caller can
    /// compare it with what is on disk later.
    @discardableResult
    public func writeNote(_ text: String, to path: String) throws -> String {
        try lockGate.write(to: path) { try writeNoteUngated(text, to: path) }
    }

    private func writeNoteUngated(_ text: String, to path: String) throws -> String {
        let url = try url(for: path)
        try requireDownloaded(path)
        let kind = FileKind.of(path: url.path)
        if kind != .missing && kind != .file { throw VaultError.invalidPath(path) }
        // A note that is locked (`Note.md.n62lock`, docs/16) is never written again as a plain file: a late autosave
        // of a note that was being locked would put its text back on the disk.
        if kind == .missing, FileKind.of(path: url.path + Self.lockedSuffix) != .missing {
            throw VaultError.alreadyExists(path)
        }
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: true, path: path)
        defer { close(directory) }
        let normalized = NoteText.normalized(text, at: path)
        // An existing note keeps its BOM and line endings (``NoteText/stored(_:like:)``).
        let existing = kind == .file ? try? readFileData(components: parts, path: path) : nil
        let stored = NoteText.stored(text, like: existing, at: path)
        // A note that already has exactly these bytes is not rewritten (no new modification time, no event). No own
        // write is recorded either: nothing is written, so no event comes that it would have to recognize.
        if let existing, existing == stored { return normalized }
        try AtomicFile.write(stored, inDirectory: directory, name: parts[parts.count - 1], path: url.path)
        ownWrites.record(normalized, at: path)
        return normalized
    }

    /// Writes a note like ``writeNote(_:to:)`` (normalized text in the form of the file, atomically), but only while
    /// the file is still what the caller last saw: `expected` is compared with the file after
    /// ``NoteText/normalized(_:)`` on both sides, as
    /// in ``replaceNote(_:at:ifUnchangedFrom:)``, which does the check at the moment of the replacement. This is the
    /// save of an editor: a change made by another program that nobody has reported yet is not overwritten.
    ///
    /// A note that does not exist is created (the editor keeps the text of a note that was deleted or renamed away
    /// and writes it again), but never over a file that appeared meanwhile.
    /// - Parameter whenWritten: Runs with the text that was written as a part of the write: a locking that begins
    ///   meanwhile waits for it too.
    /// - Returns: The normalized text that was written.
    /// - Throws: ``VaultError/conflict(_:)`` when the file differs from `expected`, ``VaultError/invalidPath(_:)``
    ///   when the path is a folder or a link, and what ``writeNote(_:to:)`` throws.
    @discardableResult
    public func writeNote(
        _ text: String, to path: String, ifUnchangedFrom expected: String, whenWritten: (String) -> Void = { _ in }
    ) throws -> String {
        try lockGate.write(to: path) {
            let written = try writeNoteUngated(text, to: path, ifUnchangedFrom: expected)
            whenWritten(written)
            return written
        }
    }

    func writeNoteUngated(_ text: String, to path: String, ifUnchangedFrom expected: String) throws -> String {
        let url = try url(for: path)
        try requireDownloaded(path)
        let normalized = NoteText.normalized(text, at: path)
        // A note can disappear between the two cases; the second round then creates it.
        for _ in 0..<3 {
            switch FileKind.of(path: url.path) {
            case .file:
                do {
                    try replaceNoteKeepingFormUngated(text, at: path, ifUnchangedFrom: expected)
                    return normalized
                } catch VaultError.notFound {
                    continue
                }
            case .missing:
                if FileKind.of(path: url.path + Self.lockedSuffix) != .missing { throw VaultError.alreadyExists(path) }
                do {
                    try createFile(Data(normalized.utf8), at: path)
                } catch VaultError.alreadyExists {
                    // Somebody created the note after the check: that is their change.
                    throw VaultError.conflict(path)
                }
                ownWrites.record(normalized, at: path)
                return normalized
            default:
                throw VaultError.invalidPath(path)
            }
        }
        throw VaultError.conflict(path)
    }

    /// Creates a file with arbitrary content (an attachment) atomically and never replaces: the content is
    /// written to a temporary file, `fsync`ed and published only while `path` does not exist, so a reader sees
    /// either nothing or the whole file. Missing folders are created.
    /// - Throws: ``VaultError/alreadyExists(_:)`` when `path` exists (also when another writer was first),
    ///   ``VaultError/invalidPath(_:)``, ``VaultError/symbolicLink(_:)``.
    public func createFile(_ data: Data, at path: String) throws {
        _ = try url(for: path)
        let parts = try VaultPath.validatedComponents(path)
        // A placeholder is that file: it is not replaced by a new one.
        if CloudPlaceholder.standsIn(for: rootURL.appendingPathComponent(path).path) {
            throw VaultError.alreadyExists(path)
        }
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
        try lockGate.write(to: path) { try replaceNoteUngated(text, at: path) }
    }

    private func replaceNoteUngated(_ text: String, at path: String) throws {
        let url = try url(for: path)
        try requireDownloaded(path)
        switch FileKind.of(path: url.path) {
        case .missing: throw VaultError.notFound(path)
        case .file: break
        default: throw VaultError.invalidPath(path)
        }
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
        defer { close(directory) }
        let data = Data(text.utf8)
        if (try? readFileData(components: parts, path: path)) == data { return }  // already exactly this
        try AtomicFile.write(data, inDirectory: directory, name: parts[parts.count - 1], path: url.path)
        ownWrites.record(text, at: path)
    }

    /// Replaces the content of an existing note atomically with exactly this text (like
    /// ``replaceNote(_:at:)``, nothing is normalized), but only while the note still has the content the caller
    /// saw: `expected` is compared with the file as ``readNote(at:maxBytes:)`` returns it, after
    /// ``NoteText/normalized(_:)`` on both sides (line endings and the final newline do not count as a change).
    ///
    /// The check is not a separate step in front of the write: the new file is exchanged with the note in one
    /// atomic step and what was replaced is checked afterwards; on a difference it is put back. A concurrent
    /// change therefore never gets overwritten. On file systems without an exchange a window of microseconds
    /// between the last check and the rename remains (docs/01).
    /// - Throws: ``VaultError/conflict(_:)`` when the note differs from `expected` or was removed meanwhile,
    ///   ``VaultError/notFound(_:)`` when it does not exist, ``VaultError/symbolicLink(_:)``,
    ///   ``VaultError/invalidPath(_:)``.
    public func replaceNote(_ text: String, at path: String, ifUnchangedFrom expected: String) throws {
        try lockGate.write(to: path) { try replaceNoteUngated(text, at: path, ifUnchangedFrom: expected) }
    }

    /// ``replaceNote(_:at:ifUnchangedFrom:)`` for the operation that is locking the note itself: the gate refuses
    /// every other writer of a note being locked, but the locking rewrites the links in the note (an attachment that
    /// became an encrypted copy) before it encrypts it. Only the operation that holds `path` in ``lockGate`` calls it.
    public func replaceNoteWhileLocking(_ text: String, at path: String, ifUnchangedFrom expected: String) throws {
        try replaceNoteUngated(text, at: path, ifUnchangedFrom: expected)
    }

    private func replaceNoteUngated(_ text: String, at path: String, ifUnchangedFrom expected: String) throws {
        let url = try url(for: path)
        try requireDownloaded(path)
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
        defer { close(directory) }
        let wantedBytes = Array(NoteText.normalized(expected, at: path).utf8)
        let wantedData = Data(wantedBytes)
        let target = AtomicFile.ReplaceTarget(
            directory: directory, name: parts[parts.count - 1], path: path, hookKey: url.path)
        try AtomicFile.replaceIfUnchanged(
            Data(text.utf8), in: target,
            // Compared by bytes: `String ==` treats canonically equivalent text (NFC and NFD) as equal and would
            // hide a change that only recomposes characters.
            // A file that already has the normalized form (most notes) is compared as it is, without decoding it.
            matches: { data in
                data == wantedData
                    || NoteText.decode(data).map { Array(NoteText.normalized($0).utf8) } == wantedBytes
            })
        ownWrites.record(text, at: path)
    }

    /// Replaces the content of an existing file (an encrypted note, docs/16) atomically, but only while the file still
    /// has exactly the bytes the caller read: the check is part of the replacement (the exchange is checked afterwards
    /// and put back on a difference, see ``replaceNote(_:at:ifUnchangedFrom:)``), so a writer that changed the file
    /// in between (a synchronization) makes this a conflict, never a loss. Goes through ``lockGate``.
    /// - Throws: ``VaultError/conflict(_:)`` when the file differs from `expected`.
    public func replaceFile(_ data: Data, at path: String, ifBytesUnchangedFrom expected: Data) throws {
        try lockGate.write(to: path) {
            let url = try url(for: path)
            try requireDownloaded(path)
            let parts = try VaultPath.validatedComponents(path)
            let directory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
            defer { close(directory) }
            let target = AtomicFile.ReplaceTarget(
                directory: directory, name: parts[parts.count - 1], path: path, hookKey: url.path)
            try AtomicFile.replaceIfUnchanged(data, in: target, matches: { $0 == expected })
        }
    }

    /// Creates a folder (and missing parents). Succeeds when it already exists.
    public func createDirectory(at path: String) throws {
        _ = try url(for: path)
        let directory = try openDirectory(try VaultPath.validatedComponents(path), create: true, path: path)
        close(directory)
    }
}
