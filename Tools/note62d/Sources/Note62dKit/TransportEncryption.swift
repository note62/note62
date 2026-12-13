import Foundation
import SyncKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Where the server keeps what the encrypted transport needs (docs/13, ADR 0008): a folder `encryption` in the
/// state folder of the vault, which is outside of every vault, so neither MCP, nor the agents, nor the sync tree can
/// see it. The header is the file the clients get as `n62-vault.json`; the key is the vault key itself (never the
/// password), in a file of its own that the configuration may put elsewhere (`key_file`).
struct TransportFiles: Sendable, Equatable {
    let directory: URL
    let keyFile: URL

    /// - Parameters:
    ///   - state: the state folder of the vault.
    ///   - keyFile: the `key_file` of the configuration, if any.
    init(state: URL, keyFile configured: String?) {
        directory = state.appendingPathComponent("encryption", isDirectory: true)
        keyFile = configured.map { URL(fileURLWithPath: $0) } ?? directory.appendingPathComponent("vault.key")
    }

    var header: URL { directory.appendingPathComponent(VaultHeader.fileName) }
    /// The header before the last replacement: a client that damaged the header (a password change that went
    /// wrong, a hostile proxy that changed what the client sent) leaves this to put back by hand.
    var previousHeader: URL { directory.appendingPathComponent(VaultHeader.fileName + ".previous") }
}

/// The vault key in its file: 32 bytes as Base64, with a line feed. Written with `0600` from the first moment.
enum TransportKeyFile {
    static func write(_ key: VaultKey, to url: URL) throws {
        var text = Data((key.exportedBytes().base64EncodedString() + "\n").utf8)
        defer { text.resetBytes(in: 0..<text.count) }
        try SecretFile.write(text, to: url, replacing: false)
    }

    static func read(from url: URL) throws -> VaultKey {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw ConfigurationError("The key file \(url.path) cannot be read.")
        }
        let text = (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bytes = Data(base64Encoded: text), let key = try? VaultKey(rawBytes: bytes) else {
            throw ConfigurationError("The key file \(url.path) does not hold a vault key.")
        }
        return key
    }

    /// True when the group or others can read or write the file (a secret mounted by a container is often `0444`:
    /// that is reported, not refused).
    static func isOpenToOthers(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        return info.st_mode & 0o077 != 0
    }
}

/// What the WebDAV endpoint of a vault does about encryption.
enum TransportMode: Sendable {
    /// No header: the plain WebDAV server.
    case off
    /// Header and a key that fits it: the clients see an encrypted store.
    case encrypted(EncryptedTransport)
    /// There is a header but no usable key (missing or wrong key file, damaged header): everything of the
    /// synchronization interface is refused. It never serves the vault as a plain store, because a client that
    /// expects encryption would send readable files to the proxy that is the reason for the encryption.
    case locked(String)

    /// Looks at the folder at the start of the server.
    static func load(
        _ files: TransportFiles, policy: VaultEncryptionPolicy = .standard,
        log: @Sendable (String) -> Void = { _ in }
    ) -> TransportMode {
        guard FileManager.default.fileExists(atPath: files.header.path) else { return .off }
        do {
            let transport = try EncryptedTransport.open(files, policy: policy)
            if TransportKeyFile.isOpenToOthers(files.keyFile) {
                log("the key file \(files.keyFile.path) can be read by other users: use the rights 0600")
            }
            return .encrypted(transport)
        } catch let error as VaultEncryptionError {
            return .locked("the vault header or its key does not fit (\(error))")
        } catch let error as ConfigurationError {
            return .locked(error.message)
        } catch {
            return .locked("the encrypted transport cannot be opened")
        }
    }
}

/// The header the server hands out and takes (`n62-vault.json`), one at a time: a replacement compares the version
/// and writes under one lock, so of two clients that change the password at once exactly one succeeds.
actor TransportHeader {
    struct Version: Sendable, Equatable {
        var etag: String
        var size: Int64
        var modified: Date
    }

    private let files: TransportFiles
    private var data: Data
    private var modified: Date

    init(files: TransportFiles) throws {
        self.files = files
        guard let data = FileManager.default.contents(atPath: files.header.path) else {
            throw ConfigurationError("The header \(files.header.path) cannot be read.")
        }
        self.data = data
        modified = Self.modificationTime(files.header)
    }

    var content: Data { data }
    var version: Version { Version(etag: Self.etag(of: data), size: Int64(data.count), modified: modified) }

    /// The version (ETag) of header bytes: derived from the content, so it is the same after a restart.
    static func etag(of data: Data) -> String { "\"" + ContentHash.sha256Hex(data).prefix(32) + "\"" }

    static func modificationTime(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)
            ?? Date(timeIntervalSince1970: 0)
    }

    enum ReplaceFailure: Error { case versionMismatch, unwritable }

    /// Replaces the header by `new` if the client saw the current one (`matching` holds its ETags). The old one is
    /// kept as `n62-vault.json.previous`.
    func replace(with new: Data, matching tags: [String]) throws -> Version {
        let current = Self.etag(of: data)
        guard tags.contains("*") || tags.contains(where: { $0 == current || $0 == "W/" + current }) else {
            throw ReplaceFailure.versionMismatch
        }
        do {
            try SecretFile.write(data, to: files.previousHeader, replacing: true)
            try SecretFile.write(new, to: files.header, replacing: true)
        } catch {
            throw ReplaceFailure.unwritable
        }
        data = new
        modified = Date()
        return version
    }
}

/// The encrypted transport of one vault: the cipher of the key the server holds and the header it gives out.
struct EncryptedTransport: Sendable {
    let cipher: VaultTransportCipher
    let header: TransportHeader

    /// Names of folders the clients never synchronize (the defaults of the sync client): they are hidden as well
    /// when the names are encrypted, because the client cannot tell them from the other names any more.
    static let hiddenFolders: Set<String> = [".git", ".trash"]
    /// The folders of the capability probe of the client (`WebDAVAdapter.probeFolderPrefix`): they pass through
    /// readable (they hold nothing of the vault) and are never listed.
    static let probePrefix = WebDAVAdapter.probeFolderPrefix

    static func open(_ files: TransportFiles, policy: VaultEncryptionPolicy) throws -> EncryptedTransport {
        guard let data = FileManager.default.contents(atPath: files.header.path) else {
            throw ConfigurationError("The header \(files.header.path) cannot be read.")
        }
        let header = try VaultHeader.parse(data)
        let key = try TransportKeyFile.read(from: files.keyFile)
        return EncryptedTransport(
            cipher: try VaultTransportCipher(key: key, header: header, policy: policy),
            header: try TransportHeader(files: files))
    }

    /// Where a path of a request leads.
    enum Target: Equatable {
        case root
        case header
        /// A folder of the probe, which passes through as it is.
        case probe(String)
        /// A path of the vault (the plain one, in NFC).
        case vault(String)
        /// Not a name of this vault (it does not open, or it is a name the clients never see).
        case unknown
    }

    func resolve(_ relative: String) -> Target {
        if relative.isEmpty { return .root }
        if relative == VaultHeader.fileName { return .header }
        // A name on the wire never has a dot, so a probe folder is recognised by its plain name only.
        if relative.hasPrefix(Self.probePrefix) { return .probe(relative) }
        guard let plain = try? cipher.decryptPath(relative), Self.isShown(plain) else { return .unknown }
        return .vault(plain)
    }

    /// Does a client see this plain path at all?
    static func isShown(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts == [VaultHeader.fileName] { return false }
        return !parts.contains { hiddenFolders.contains($0) || $0.hasPrefix(probePrefix) }
    }

    /// The name on the wire of a path of the vault, `nil` when the client does not see it (a hidden name, a name
    /// too long or not usable, and on a file system that keeps the bytes of a name, one that is not in NFC: the
    /// client could not address it by the name it gets).
    func wirePath(of path: String) -> String? {
        let normalized = path.precomposedStringWithCanonicalMapping
        #if !canImport(Darwin)
        guard normalized.unicodeScalars.elementsEqual(path.unicodeScalars) else { return nil }
        #endif
        guard Self.isShown(normalized) else { return nil }
        return try? cipher.encryptPath(normalized)
    }

    /// An entry of the store as the client sees it: the name on the wire, the size of the encrypted file. The
    /// version stays the version of the server (it changes with the content and not with the random salt).
    func wireEntry(_ entry: DAVStore.Entry) -> DAVStore.Entry? {
        guard let name = wirePath(of: entry.path) else { return nil }
        var shown = entry
        shown.path = name
        if !entry.isDirectory { shown.size += VaultTransportCipher.fileOverhead }
        return shown
    }

    func headerEntry() async -> DAVStore.Entry {
        let version = await header.version
        return DAVStore.Entry(
            path: VaultHeader.fileName, isDirectory: false, size: version.size, modified: version.modified,
            etag: version.etag)
    }

    /// The changed paths of the log as the client gets them: the header as it is, the others as names on the wire
    /// (one the client does not see is left out, as it is from the listings).
    func wireChanges(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for path in paths {
            let name = path == VaultHeader.fileName ? path : wirePath(of: path)
            if let name, seen.insert(name).inserted { result.append(name) }
        }
        return result
    }
}
