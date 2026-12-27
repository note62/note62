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
    ///   - keyFile: the `key_file` of the configuration (an absolute path), if any.
    init(state: URL, keyFile configured: String?) {
        directory = state.appendingPathComponent("encryption", isDirectory: true)
        keyFile = configured.map { URL(fileURLWithPath: $0) } ?? directory.appendingPathComponent("vault.key")
    }

    var header: URL { directory.appendingPathComponent(VaultHeader.fileName) }
    /// The header `init` made, kept for ever: whatever a client does to the header, the owner can put this one
    /// back (or wrap the key anew with `note62d encryption password`).
    var original: URL { directory.appendingPathComponent(VaultHeader.fileName + ".original") }
    /// Every header a client replaced, the last ``TransportHeader/historyLimit`` of them.
    var history: URL { directory.appendingPathComponent("headers", isDirectory: true) }
    var lock: URL { directory.appendingPathComponent("header.lock") }
    /// The fingerprints of all the headers stored so far (no limit; see ``TransportHeader/replace(with:matching:)``).
    var seen: URL { directory.appendingPathComponent("headers.seen") }
    /// The folder the probe of the client writes to (it is not the vault).
    var probe: URL { directory.appendingPathComponent("probe", isDirectory: true) }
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

/// What the configuration says about the encrypted transport of one vault.
struct TransportSettings: Sendable {
    /// The vault must be served encrypted: without a header and a key the server is locked, never plain.
    var required = false
    /// A client may replace the header (change the password) over the network.
    var headerWrites = true
    var policy = VaultEncryptionPolicy.standard
    /// How many times in a minute the header may be replaced over the network (`[limits] writes_per_minute`).
    var headerWritesPerMinute = 60
    /// The server empties the folder of the probe and makes it when it starts; a command that only looks (status)
    /// touches nothing.
    var preparesProbe = true
}

/// What the WebDAV endpoint of a vault does about encryption.
enum TransportMode: Sendable {
    /// No header and none required: the plain WebDAV server.
    case off
    /// Header and a key that fits it: the clients see an encrypted store.
    case encrypted(EncryptedTransport)
    /// The encryption is required or begun, but there is no usable key or header (missing or wrong key file, damaged
    /// or unreadable header, a state folder that is not there): everything of the synchronization interface is
    /// refused. It never serves the vault as a plain store, because a client that expects encryption would send
    /// readable files to the proxy that is the reason for the encryption.
    case locked(String)

    /// What the connection of a remote agent must be: sealed wherever the transport is, and refused when locked.
    var agentSecurity: AgentChannelSecurity {
        switch self {
        case .off: .plain
        case .encrypted(let transport): transport.cipher.agentChannelSecurity
        case .locked: .encrypted(key: nil, vaultID: "")
        }
    }

    /// Looks at the folder at the start of the server.
    static func load(
        _ files: TransportFiles, settings: TransportSettings = TransportSettings(),
        unlistable: @escaping @Sendable (String) -> Void = { _ in }, log: @Sendable (String) -> Void = { _ in }
    ) -> TransportMode {
        switch Presence.of(files.header) {
        case .missing:
            guard settings.required else { return .off }
            return .locked(
                "the encryption is required in the configuration, but there is no header at \(files.header.path) "
                    + "(is the state folder mounted? `note62d encryption init` makes it)")
        case .unreadable(let reason):
            return .locked("the header \(files.header.path) cannot be examined (\(reason))")
        case .present:
            break
        }
        do {
            let transport = try EncryptedTransport.open(files, settings: settings, unlistable: unlistable)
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

/// Does a file exist: an error other than "not there" (rights, a stale mount) is not "no".
enum Presence {
    case present
    case missing
    case unreadable(String)

    static func of(_ url: URL) -> Presence {
        var info = stat()
        if stat(url.path, &info) == 0 { return .present }
        let reason = errno
        return reason == ENOENT || reason == ENOTDIR ? .missing : .unreadable(String(cString: strerror(reason)))
    }
}

/// The header the server hands out and takes (`n62-vault.json`). It is read from the file every time (so that
/// `note62d encryption password` and `disable` take effect at once), and a replacement compares the version, checks
/// and writes under a lock of the file, so of two clients that change the password at once exactly one succeeds.
struct TransportHeader: Sendable {
    struct Version: Sendable, Equatable {
        var etag: String
        var size: Int64
        var modified: Date
    }

    /// The header is not there or cannot be read: the server does not give one out (and does not make one).
    struct Unavailable: Error {}

    static let historyLimit = 20

    let files: TransportFiles
    /// Run under the lock after the current header was read and before the new one is written (the tests make
    /// another command start there, without any waiting on the clock).
    var beforeWrite: (@Sendable () -> Void)?

    func read() throws -> (data: Data, version: Version) {
        guard let data = FileManager.default.contents(atPath: files.header.path) else { throw Unavailable() }
        let version = Version(
            etag: Self.etag(of: data), size: Int64(data.count), modified: Self.modificationTime(files.header))
        return (data, version)
    }

    /// The version (ETag) of header bytes: derived from the content, so it is the same after a restart.
    static func etag(of data: Data) -> String { "\"" + ContentHash.sha256Hex(data).prefix(32) + "\"" }

    static func modificationTime(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)
            ?? Date(timeIntervalSince1970: 0)
    }

    enum ReplaceFailure: Error {
        case versionMismatch
        /// A part of the header was stored before (a captured one put back, wholly or in part).
        case replay
        /// The header would lose its recovery key; no client does that (it replaces the recovery key by a new one).
        case recoveryRemoved
        case unavailable
        case unwritable
    }

    /// The two things a client renews, each by itself: the wrapping by the password (the salt of the key derivation
    /// and the nonce of the wrap) and the wrapping by the recovery key (its nonce, `none` without one).
    struct Parts: Equatable {
        var password: String
        var recovery: String

        init(_ header: VaultHeader) {
            password = Self.hash([header.kdf.salt, header.passwordWrap.nonce])
            recovery = header.recoveryWrap.map { Self.hash([$0.nonce]) } ?? "none"
        }

        private static func hash(_ parts: [Data]) -> String {
            var bytes = Data()
            for part in parts {
                bytes.append(contentsOf: withUnsafeBytes(of: UInt32(part.count).bigEndian) { Array($0) })
                bytes.append(part)
            }
            return ContentHash.sha256Hex(bytes)
        }
    }

    /// Replaces the header by `new` if the client saw the current one (`tags` hold its ETags; `*` is no version). The
    /// replaced header goes to the history. A part of a header that was stored before is not taken again: each of the
    /// two parts (``Parts``) must be new or the same as in the current header, and one of them must differ. A
    /// change of the password changes the first, a new recovery key the second; an old header with only the
    /// recovery nonce changed, or the recovery wrap removed, brings back the old password and is refused. "Stored
    /// before" is meant by the salt and the nonces, not by the bytes: other spaces or another order of keys do not
    /// make an old header new. The stored bytes are the canonical encoding of the parsed header, never the body that
    /// came in.
    func replace(with new: VaultHeader, matching tags: [String]) throws -> Version {
        do {
            return try SecretFile.withLock(files.lock) {
                guard let current = FileManager.default.contents(atPath: files.header.path) else {
                    throw ReplaceFailure.unavailable
                }
                let currentTag = Self.etag(of: current)
                guard tags.contains(where: { $0 == currentTag || $0 == "W/" + currentTag }) else {
                    throw ReplaceFailure.versionMismatch
                }
                beforeWrite?()
                let now = Parts(new)
                if let header = try? VaultHeader.parse(current) {
                    guard header.recoveryWrap == nil || new.recoveryWrap != nil else {
                        throw ReplaceFailure.recoveryRemoved
                    }
                    try checkFresh(now, against: Parts(header))
                }
                let name =
                    "\(Int(Date().timeIntervalSince1970 * 1000))-\(ContentHash.sha256Hex(current).prefix(16)).json"
                try SecretFile.write(current, to: files.history.appendingPathComponent(name), replacing: true)
                prune()
                // Remembered for good, before the header is written: a crash in between loses nothing.
                try remember(now)
                try SecretFile.write(try new.encoded(), to: files.header, replacing: true)
                return try read().version
            }
        } catch let failure as ReplaceFailure {
            throw failure
        } catch {
            throw ReplaceFailure.unwritable
        }
    }

    private func checkFresh(_ now: Parts, against current: Parts) throws {
        guard now != current else { throw ReplaceFailure.replay }
        var seen = (password: Set<String>(), recovery: Set<String>())
        let original = FileManager.default.contents(atPath: files.original.path).flatMap { try? VaultHeader.parse($0) }
        if let original {
            seen.password.insert(Parts(original).password)
            seen.recovery.insert(Parts(original).recovery)
        }
        let text = FileManager.default.contents(atPath: files.seen.path).flatMap { String(bytes: $0, encoding: .utf8) }
        for line in (text ?? "").split(separator: "\n") {
            if line.hasPrefix("p ") { seen.password.insert(String(line.dropFirst(2))) }
            if line.hasPrefix("r ") { seen.recovery.insert(String(line.dropFirst(2))) }
        }
        guard now.password == current.password || !seen.password.contains(now.password),
            now.recovery == current.recovery || !seen.recovery.contains(now.recovery)
        else { throw ReplaceFailure.replay }
    }

    /// Appends what is new in the header to the file of what was stored (`O_APPEND`, then `fsync`): a line of about
    /// 66 characters per change, no limit, and nothing is rewritten.
    private func remember(_ now: Parts) throws {
        var lines = ""
        let current = FileManager.default.contents(atPath: files.header.path).flatMap { try? VaultHeader.parse($0) }
        if let current {
            // What the header being replaced held is remembered too (the first header of a vault has no line yet).
            lines += "p \(Parts(current).password)\nr \(Parts(current).recovery)\n"
        }
        lines += "p \(now.password)\nr \(now.recovery)\n"
        let descriptor = open(files.seen.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw ReplaceFailure.unwritable }
        defer { close(descriptor) }
        let bytes = Array(lines.utf8)
        guard write(descriptor, bytes, bytes.count) == bytes.count, fsync(descriptor) == 0 else {
            throw ReplaceFailure.unwritable
        }
    }

    /// Only the newest ``historyLimit`` are kept; the names start with the time, so they sort in order.
    private func prune() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: files.history.path)) ?? [])
            .filter { $0.hasSuffix(".json") }.sorted()
        for name in names.dropLast(Self.historyLimit) {
            try? FileManager.default.removeItem(at: files.history.appendingPathComponent(name))
        }
    }
}

/// The encrypted transport of one vault: the cipher of the key the server holds and the header it gives out.
struct EncryptedTransport: Sendable {
    let cipher: VaultTransportCipher
    let header: TransportHeader
    let headerWrites: Bool
    /// Sealing and opening: the readable and the sealed copy of a file are in memory together.
    let gate = CryptoGate()
    /// Uploads under way: a body that is being read is in memory too, long before it is opened.
    let uploads = CryptoGate()
    let headerLimit: HeaderRateLimit
    let probeJanitor: ProbeJanitor
    /// The folder of the probe of the client, as a store of its own (it is not the vault).
    let probeStore: DAVStore
    /// Told about a name of the vault that cannot be listed (too long, not in NFC on a file system that keeps bytes).
    let unlistable: @Sendable (String) -> Void

    /// Names of folders the clients never synchronize (the defaults of the sync client): they are hidden as well
    /// when the names are encrypted, because the client cannot tell them from the other names any more.
    static let hiddenFolders: Set<String> = [".git", ".trash"]
    /// The folders of the capability probe of the client (`WebDAVAdapter.probeFolderPrefix`).
    static let probePrefix = WebDAVAdapter.probeFolderPrefix

    static func open(
        _ files: TransportFiles, settings: TransportSettings, unlistable: @escaping @Sendable (String) -> Void
    ) throws -> EncryptedTransport {
        guard let data = FileManager.default.contents(atPath: files.header.path) else {
            throw ConfigurationError("The header \(files.header.path) cannot be read.")
        }
        let header = try VaultHeader.parse(data)
        let key = try TransportKeyFile.read(from: files.keyFile)
        // What an earlier probe left (a client that went away) is gone; the folder is the server's, not the vault's.
        // A command that only looks (`status`) makes nothing: as another user it would leave a folder the server
        // cannot clean.
        if settings.preparesProbe {
            try? FileManager.default.removeItem(at: files.probe)
            try FileManager.default.createDirectory(
                at: files.probe, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Only the server writes in the folder of the probe, through this store (the janitor is told to it), so its
        // folder versions are followed from the start: the client may prove them there like on a plain vault.
        let probeStore = DAVStore(root: files.probe)
        probeStore.folderVersions.setFollowing(true)
        return EncryptedTransport(
            cipher: try VaultTransportCipher(key: key, header: header, policy: settings.policy),
            header: TransportHeader(files: files), headerWrites: settings.headerWrites,
            headerLimit: HeaderRateLimit(perMinute: settings.headerWritesPerMinute),
            probeJanitor: ProbeJanitor(directory: files.probe), probeStore: probeStore,
            unlistable: unlistable)
    }

    /// Where a path of a request leads.
    enum Target: Equatable {
        case root
        case header
        /// A path of the probe of the client, in the exact shape it has.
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
        if relative.hasPrefix(Self.probePrefix) { return Self.isProbePath(relative) ? .probe(relative) : .unknown }
        guard let plain = try? cipher.decryptPath(relative), Self.isShown(plain) else { return .unknown }
        return .vault(plain)
    }

    /// The paths the probe uses and no others: its folder (a lowercase UUID), `probe.txt`, `sub`, `sub/deep.txt`
    /// and `sub/new.txt` in it.
    static func isProbePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let folder = parts.first, folder.hasPrefix(probePrefix) else { return false }
        let id = String(folder.dropFirst(probePrefix.count))
        guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id else { return false }
        switch Array(parts.dropFirst()) {
        case [], ["probe.txt"], ["sub"], ["sub", "deep.txt"], ["sub", "new.txt"]: return true
        default: return false
        }
    }

    /// Does a client see this plain path at all?
    static func isShown(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts == [VaultHeader.fileName] { return false }
        return !parts.contains { hiddenFolders.contains($0) || $0.hasPrefix(probePrefix) }
    }

    /// The name on the wire of a path of the vault, `nil` when the client does not see it: a hidden name, a name
    /// too long or not usable, and on a file system that keeps the bytes of a name, one that is not in NFC (the
    /// client could not address it by the name it gets). A name that is left out for that reason is reported.
    func wirePath(of path: String) -> String? {
        Self.wirePath(of: path, cipher: cipher, unlistable: unlistable)
    }

    static func wirePath(
        of path: String, cipher: VaultTransportCipher, unlistable: @Sendable (String) -> Void
    ) -> String? {
        let normalized = path.precomposedStringWithCanonicalMapping
        guard isShown(normalized) else { return nil }
        #if !canImport(Darwin)
        guard normalized.unicodeScalars.elementsEqual(path.unicodeScalars) else {
            unlistable(path)
            return nil
        }
        #endif
        guard let name = try? cipher.encryptPath(normalized) else {
            unlistable(path)
            return nil
        }
        return name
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

    func headerEntry() throws -> DAVStore.Entry {
        let version = try header.read().version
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

/// The names of the vault that cannot be listed in the encrypted transport, told once each (the log gets one line per
/// name, `/metrics` the count).
final class UnlistableNames: @unchecked Sendable {
    static let limit = 1000
    private let lock = NSLock()
    private var names: Set<String> = []
    private let log: @Sendable (String) -> Void
    private let count: @Sendable (Int) -> Void

    init(log: @escaping @Sendable (String) -> Void, count: @escaping @Sendable (Int) -> Void) {
        self.log = log
        self.count = count
    }

    func note(_ path: String) {
        let total: Int? = lock.withLock {
            guard names.count < Self.limit, names.insert(path).inserted else { return nil }
            return names.count
        }
        guard let total else { return }
        log(
            "not listed for the clients of the encrypted transport (a name over \(SyncEncryptionLimits.maximumNameBytes) "
                + "bytes, or not in NFC): \(path)")
        count(total)
    }
}
