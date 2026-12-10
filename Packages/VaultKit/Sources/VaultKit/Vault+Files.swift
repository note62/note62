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
            sync(temporary)
            guard rename(temporary.path, destination.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw VaultError.io(destination.path, error)
        }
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
        var target = VaultPath.join(Self.trashFolderName, parts.joined(separator: "/"))
        var counter = 2
        while FileKind.of(path: try resolve(target, allowTrash: true).path) != .missing {
            let name = parts[parts.count - 1]
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let numbered = ext.isEmpty || base.isEmpty ? "\(name) \(counter)" : "\(base) \(counter).\(ext)"
            target = ([Self.trashFolderName] + parts.dropLast() + [numbered]).joined(separator: "/")
            counter += 1
        }
        let destination = try resolve(target, allowTrash: true)
        try createFolders(for: destination.deletingLastPathComponent())
        try moveItem(source, destination)
        return target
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
