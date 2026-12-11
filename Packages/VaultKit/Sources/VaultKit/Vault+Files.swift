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
    static func write(_ data: Data, to destination: URL) throws {
        let temporary = TemporaryFile.url(besides: destination)
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            let existing = try? FileManager.default.attributesOfItem(atPath: destination.path)
            if let permissions = existing?[.posixPermissions] as? NSNumber {
                try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            }
            // Extended attributes (Finder tags), ACL and owner of the replaced file; best effort.
            if existing != nil { FileMetadata.copy(from: destination.path, to: temporary.path) }
            sync(temporary)
            guard rename(temporary.path, destination.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            sync(destination.deletingLastPathComponent())  // make the rename itself durable
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw VaultError.io(destination.path, error)
        }
    }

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

    /// A creation lock older than this is taken over (its creator crashed).
    static let staleLockAge: TimeInterval = 10
    private static let lockAttempts = 200
    private static let lockRetryDelay: TimeInterval = 0.025

    /// Creates `destination` only when it does not exist yet. Returns `false` when another creator was first
    /// (the file then holds *its* content, complete). Only complete content is ever published:
    ///
    /// 1. The data is written to a temporary file and `fsync`ed.
    /// 2. Normally it is published with `link`, which fails with `EEXIST` instead of replacing.
    /// 3. Where hard links are unsupported (FAT, exFAT, some network volumes) a lock file
    ///    (`<destination>.lock`, created with `O_CREAT | O_EXCL`) serializes the creators; under it the
    ///    non-existence is checked and the temporary file is `rename`d into place, then the lock is removed.
    ///    Waiting is bounded, a lock older than ``staleLockAge`` seconds is taken over.
    static func createExclusively(_ data: Data, at destination: URL) throws -> Bool {
        let temporary = TemporaryFile.url(besides: destination)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
        } catch {
            throw VaultError.io(destination.path, error)
        }
        sync(temporary)
        if linkHook.link(temporary.path, destination.path) == 0 { return true }
        if errno == EEXIST { return false }
        return try publishUnderLock(temporary: temporary, destination: destination)
    }

    private static func publishUnderLock(temporary: URL, destination: URL) throws -> Bool {
        let lockPath = destination.path + ".lock"
        guard try acquireLock(at: lockPath, destination: destination) else { return false }
        defer { unlink(lockPath) }
        if FileKind.of(path: destination.path) != .missing { return false }
        guard rename(temporary.path, destination.path) == 0 else {
            throw VaultError.io(path: destination.path, message: String(cString: strerror(errno)))
        }
        sync(destination.deletingLastPathComponent())
        return true
    }

    /// Takes the creation lock. Returns `false` when the destination appeared while waiting (nothing left to do).
    private static func acquireLock(at lockPath: String, destination: URL) throws -> Bool {
        for _ in 0..<lockAttempts {
            let descriptor = open(lockPath, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if descriptor >= 0 {
                close(descriptor)
                return true
            }
            guard errno == EEXIST else {
                throw VaultError.io(path: lockPath, message: String(cString: strerror(errno)))
            }
            if FileKind.of(path: destination.path) != .missing { return false }
            if isStale(lockPath) { unlink(lockPath) } else { Thread.sleep(forTimeInterval: lockRetryDelay) }
        }
        // Waited long enough: the holder is alive but slow. Prefer the manifest if it exists by now.
        if FileKind.of(path: destination.path) != .missing { return false }
        throw VaultError.io(path: lockPath, message: "timed out waiting for the creation lock")
    }

    private static func isStale(_ path: String) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let modified = attributes?[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(modified) > staleLockAge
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

    /// Reads a note as UTF-8 text (BOM dropped, line endings untouched).
    /// - Throws: ``VaultError/notFound(_:)``, ``VaultError/notUTF8(_:)``, ``VaultError/symbolicLink(_:)``.
    public func readNote(at path: String) throws -> String {
        let url = try url(for: path)
        let data: Data
        switch FileKind.of(path: url.path) {
        case .missing: throw VaultError.notFound(path)
        case .file: break
        default: throw VaultError.invalidPath(path)
        }
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VaultError.io(path, error)
        }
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
        try createFolders(for: url.deletingLastPathComponent())
        let normalized = NoteText.normalized(text)
        try AtomicFile.write(Data(normalized.utf8), to: url)
        return normalized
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
        try AtomicFile.write(Data(text.utf8), to: url)
    }

    /// Creates a folder (and missing parents). Succeeds when it already exists.
    public func createDirectory(at path: String) throws {
        let url = try url(for: path)
        try createFolders(for: url)
    }

    private func createFolders(for url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw VaultError.io(url.path, error)
        }
    }

    // MARK: Move, rename, trash

    /// Moves or renames a file or folder. Fails when the destination exists (except for a change of letter
    /// case on a case-insensitive volume) or lies inside the source. Missing destination folders are created.
    public func move(from source: String, to destination: String) throws {
        let from = try url(for: source)
        let to = try url(for: destination)
        guard FileKind.of(path: from.path) != .missing else { throw VaultError.notFound(source) }
        if VaultPath.isDescendant(destination, of: source) { throw VaultError.invalidPath(destination) }
        if FileKind.of(path: to.path) != .missing && !Self.isSameItem(from, to) {
            throw VaultError.alreadyExists(destination)
        }
        try createFolders(for: to.deletingLastPathComponent())
        try moveItem(from, to)
    }

    /// Moves a file or folder into `.trash/` at the vault root, keeping its relative path
    /// (`Notes/a.md` becomes `.trash/Notes/a.md`); a name collision gets a numeric suffix
    /// (`a 2.md`). Returns the path inside the trash, relative to the vault root.
    @discardableResult
    public func moveToTrash(_ path: String) throws -> String {
        let source = try url(for: path)
        guard FileKind.of(path: source.path) != .missing else { throw VaultError.notFound(path) }
        let parts = try VaultPath.validatedComponents(path)
        try requireUsableTrash()
        let target = try trashTarget(for: parts)
        let destination = try resolve(target, allowTrash: true)
        try createFolders(for: destination.deletingLastPathComponent())
        try moveItem(source, destination)
        return target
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
            let kind = try FileKind.inspect(path: try resolve(candidate, allowTrash: true).path)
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

    private func moveItem(_ from: URL, _ to: URL) throws {
        do {
            try FileManager.default.moveItem(at: from, to: to)
        } catch {
            throw VaultError.io(from.path, error)
        }
    }

    private static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        func identity(_ url: URL) -> [NSNumber?]? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            return [attributes[.systemNumber] as? NSNumber, attributes[.systemFileNumber] as? NSNumber]
        }
        guard let left = identity(a), let right = identity(b), left[1] != nil else { return false }
        return left == right
    }
}
