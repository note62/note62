import Foundation

/// Reads and writes the key metadata of a vault: `.note62/locked.json` and `.note62/lock-keys/<kid>.json`.
/// Key files are never deleted by this type (retired pairs must stay, see `docs/16`).
public struct LockKeyStorage: Sendable {
    public let vaultRoot: URL

    public init(vaultRoot: URL) {
        self.vaultRoot = vaultRoot
    }

    var indexURL: URL { vaultRoot.appendingPathComponent(".note62/locked.json") }
    var keysDirectory: URL { vaultRoot.appendingPathComponent(".note62/lock-keys", isDirectory: true) }

    public func keyFileURL(kid: String) throws -> URL {
        guard LockBytes.isValidKeyID(kid) else { throw LockError.invalidKeyID }  // also blocks path traversal
        return keysDirectory.appendingPathComponent("\(kid).json")
    }

    /// The primary pair index, or `nil` when locking was never set up in this vault.
    public func loadIndex() throws -> LockedIndex? {
        guard let data = try read(indexURL) else { return nil }
        let index = try decode(LockedIndex.self, from: data, what: "locked.json")
        guard index.version == LockedIndex.currentVersion, LockBytes.isValidKeyID(index.primaryKid) else {
            throw LockError.invalidKeyFile("locked.json")
        }
        return index
    }

    public func save(_ index: LockedIndex) throws {
        try LockAtomicFile.write(Self.encode(index), to: indexURL)
    }

    /// All key files (primary, concurrent and retired pairs). A file whose name does not match its `kid` is an error.
    public func loadKeyFiles() throws -> [LockKeyFile] {
        guard FileManager.default.fileExists(atPath: keysDirectory.path) else { return [] }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: keysDirectory.path) } catch {
            throw LockError.io("cannot list lock-keys")
        }
        var files: [LockKeyFile] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard let data = try read(keysDirectory.appendingPathComponent(name)) else { continue }
            let file = try decode(LockKeyFile.self, from: data, what: name)
            try file.validateStructure()
            guard name == "\(file.kid).json" else { throw LockError.invalidKeyFile("file name does not match kid") }
            files.append(file)
        }
        return files
    }

    /// Writes a key file atomically. Overwriting is only meant for a changed password, a recovery key or a retirement.
    public func save(_ file: LockKeyFile) throws {
        try file.validateStructure()
        try LockAtomicFile.write(Self.encode(file), to: keyFileURL(kid: file.kid))
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        encoder.dataEncodingStrategy = .base64
        do { return try encoder.encode(value) } catch { throw LockError.io("cannot encode") }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, what: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.dataDecodingStrategy = .base64
        // swift-foundation's JSONDecoder traps on invalid UTF-8 (seen on Linux), so reject it first.
        guard String(bytes: data, encoding: .utf8) != nil else { throw LockError.invalidKeyFile(what) }
        do { return try decoder.decode(type, from: data) } catch { throw LockError.invalidKeyFile(what) }
    }

    private func read(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try Data(contentsOf: url) } catch { throw LockError.io("cannot read \(url.lastPathComponent)") }
    }
}

/// File-level helpers: `Note.md` <-> `Note.md.n62lock`, and atomic encrypt / decrypt of files.
public enum LockedFileIO {
    /// `Note.md` becomes `Note.md.n62lock`.
    public static func lockedURL(for url: URL) -> URL {
        url.appendingPathExtension(LockedFile.pathExtension)
    }

    /// `Note.md.n62lock` becomes `Note.md`; throws for a name without the suffix.
    public static func originalURL(for lockedURL: URL) throws -> URL {
        guard lockedURL.pathExtension == LockedFile.pathExtension,
            lockedURL.deletingPathExtension().lastPathComponent != ""
        else {
            throw LockError.notALockedFileName
        }
        return lockedURL.deletingPathExtension()
    }

    /// Encrypts `source` into `source + ".n62lock"` (atomic write) and returns the new URL.
    /// The plaintext original is **not** removed: deleting it safely (history, sync state) is the caller's job.
    @discardableResult
    public static func encryptFile(
        at source: URL, to key: LockPublicKey, random: any LockRandom = SystemLockRandom()
    ) throws -> URL {
        let plaintext: Data
        do { plaintext = try Data(contentsOf: source) } catch {
            throw LockError.io("cannot read \(source.lastPathComponent)")
        }
        let destination = lockedURL(for: source)
        try LockAtomicFile.write(try LockedFile.encrypt(plaintext, to: key, random: random), to: destination)
        return destination
    }

    /// Decrypts `locked` into the original file name (atomic write) and returns its URL. The locked file is kept.
    @discardableResult
    public static func decryptFile(at locked: URL, with session: LockSession) throws -> URL {
        let destination = try originalURL(for: locked)
        let data: Data
        do { data = try Data(contentsOf: locked) } catch {
            throw LockError.io("cannot read \(locked.lastPathComponent)")
        }
        try LockAtomicFile.write(try session.decrypt(data), to: destination)
        return destination
    }
}

/// Atomic file replacement: write to a temporary file in the same directory, `fsync`, `rename`.
/// (`VaultKit` does not provide this yet; once it does, LockKit can switch to it.)
enum LockAtomicFile {
    static func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let manager = FileManager.default
        do { try manager.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
            throw LockError.io("cannot create \(directory.lastPathComponent)")
        }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw LockError.io("cannot create temporary file")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            try? manager.removeItem(at: temporary)
            throw LockError.io("cannot write \(url.lastPathComponent)")
        }
        guard rename(temporary.path, url.path) == 0 else {
            try? manager.removeItem(at: temporary)
            throw LockError.io("cannot replace \(url.lastPathComponent)")
        }
        syncDirectory(directory)
    }

    /// Best effort: persist the rename itself.
    private static func syncDirectory(_ directory: URL) {
        let descriptor = open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        _ = close(descriptor)
    }
}
