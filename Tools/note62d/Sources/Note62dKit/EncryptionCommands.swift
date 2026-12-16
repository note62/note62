import Foundation
import SyncKit

/// `note62d encryption init|status|password|disable` (docs/13, ADR 0008): setting up the encrypted transport of a vault is
/// done at the server, never over the network. The password is read here and used once, to wrap the vault key in the
/// header; the server keeps the header and the vault key, not the password. Run it before the server starts or
/// restart the server afterwards: the mode is read at the start.
public enum EncryptionCommands {
    /// The header is public to whoever sits on the way (that is the reason for the encryption), so a short password
    /// would be guessed offline. A length is the one thing the server can check.
    public static let minimumPasswordLength = 12

    public struct Created: Sendable {
        /// The 24 words, to be shown once on the console and written down by the owner.
        public var recoveryPhrase: String
        public var keyFile: String
        public var headerFile: String
        public var originalFile: String
        public var markFile: String
    }

    /// What `init` tells the owner next to the recovery key: without it a missing state folder would let the server
    /// start as a plain one.
    public static let requiredHint =
        "The vault is marked (.note62/encryption-required): a server that cannot find the header or the key is "
        + "locked instead of serving the vault as a plain store, also when the state folder is lost. "
        + "`[encryption] required = true` says the same in the configuration; `note62d encryption disable` removes "
        + "the mark."

    /// Takes the password from what was read from a file or from the standard input: without the line feed that
    /// ends the line (one, or `\r\n`), and not otherwise changed.
    public static func password(from data: Data) -> String {
        var text = String(bytes: data, encoding: .utf8) ?? ""
        // `\r\n` is one character in Swift.
        if text.hasSuffix("\r\n") || text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// Sets the encrypted transport up on a vault that may already hold notes (they stay readable on the disk; only
    /// what the clients see changes). Refused when it is set up already or a file lies in the place of the key.
    public static func initialize(
        configuration: ServerConfiguration, vault name: String? = nil, password: String,
        encryption: VaultEncryptionConfiguration = .standard
    ) throws -> Created {
        let opened = try NoteServer.openedVault(configuration, named: name)
        let files = TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
        try files.requireOwner(vault: opened.vault.rootURL)
        guard !FileManager.default.fileExists(atPath: files.header.path),
            !FileManager.default.fileExists(atPath: files.original.path)
        else {
            throw ConfigurationError(
                "The encrypted transport is set up already (\(files.header.path)). "
                    + "Switch it off first with `note62d encryption disable`.")
        }
        guard !FileManager.default.fileExists(atPath: files.keyFile.path) else {
            throw ConfigurationError(
                "A file exists at the key file path (\(files.keyFile.path)) and is not overwritten: "
                    + "remove it, or set another key_file.")
        }
        guard password.precomposedStringWithCanonicalMapping.count >= minimumPasswordLength else {
            throw ConfigurationError("The password must have at least \(minimumPasswordLength) characters.")
        }
        let vault = try VaultEncryption.makeVault(password: password, configuration: encryption)
        // Under the lock of the header, as every other change of these files: a replacement of the header that is
        // still running cannot write into what is being made here.
        try SecretFile.withLock(files.lock) {
            // What an earlier set-up left (a history of headers of another vault) does not belong to this one.
            try? FileManager.default.removeItem(at: files.history)
            try? FileManager.default.removeItem(at: files.seen)
            // The key first: a key without a header does nothing, a header without a key would lock the server.
            try TransportKeyFile.write(vault.key, to: files.keyFile)
            do {
                let encoded = try vault.header.encoded()
                // The first header is kept for good, apart from the one a client may replace.
                try SecretFile.write(encoded, to: files.original, replacing: false)
                try SecretFile.write(encoded, to: files.header, replacing: false)
                // The vault remembers that it is to be served encrypted, whatever happens to the state folder.
                try EncryptionMarker.write(vaultID: opened.vault.id, in: opened.vault.rootURL)
            } catch {
                try? FileManager.default.removeItem(at: files.keyFile)
                try? FileManager.default.removeItem(at: files.original)
                try? FileManager.default.removeItem(at: files.header)
                throw error
            }
        }
        return Created(
            recoveryPhrase: vault.recoveryPhrase ?? "", keyFile: files.keyFile.path, headerFile: files.header.path,
            originalFile: files.original.path, markFile: EncryptionMarker.url(in: opened.vault.rootURL).path)
    }

    /// The password KDF of a header as one line: Argon2id with its costs; any other algorithm (a vault made by an
    /// older version used PBKDF2) is named and marked as unsupported, so the lock of the server is explained.
    static func describe(_ kdf: VaultHeader.PasswordKDF) -> String {
        guard kdf.alg == VaultHeader.PasswordKDF.argon2id else {
            return "\(String(kdf.alg.prefix(32))) (unsupported: set the vault up again)"
        }
        let memory = kdf.memoryKiB.map { "\($0) KiB" } ?? "no memory cost"
        let lanes = kdf.parallelism.map { "\($0) lane(s)" } ?? "no lane count"
        return "\(kdf.alg), \(kdf.iterations) pass(es), \(memory), \(lanes)"
    }

    /// What the server would do with the files now, one line each. Nothing secret is in it.
    public static func status(
        configuration: ServerConfiguration, vault name: String? = nil,
        encryption: VaultEncryptionConfiguration = .standard
    ) throws -> [String] {
        let opened = try NoteServer.openedVault(configuration, named: name)
        let files = TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
        let marked = EncryptionMarker.isSet(in: opened.vault.rootURL)
        let settings = TransportSettings(
            required: opened.configuration.requiresEncryption || marked,
            headerWrites: opened.configuration.encryptionHeaderWrites, policy: encryption.policy, preparesProbe: false)
        var lines: [String] = []
        let unlisted = UnlistedScan()
        let mode = TransportMode.load(files, settings: settings, unlistable: { unlisted.add($0) })
        switch mode {
        case .off:
            lines.append("Encrypted transport: off (no header at \(files.header.path))")
        case .encrypted:
            lines.append("Encrypted transport: on")
        case .locked(let reason):
            lines.append("Encrypted transport: LOCKED, \(reason)")
            lines.append("The synchronization interface refuses every request until this is fixed.")
        }
        lines.append(
            settings.required
                ? "Required: yes (never plain: a missing header or key locks the server; "
                    + (marked ? "the vault is marked" : "set in the configuration") + ")"
                : "Required: no (a missing header means a plain server; see [encryption] required)")
        let data = FileManager.default.contents(atPath: files.header.path)
        if let data, let header = try? VaultHeader.parse(data) {
            lines.append("Vault ID: \(header.vaultID)")
            lines.append("Key derivation: \(Self.describe(header.kdf))")
            lines.append("Recovery key: \(header.recoveryWrap == nil ? "not set" : "set")")
            lines.append("Header: \(files.header.path)")
            lines.append(
                "Original header: \(FileManager.default.fileExists(atPath: files.original.path) ? "kept" : "missing")")
            let replaced = ((try? FileManager.default.contentsOfDirectory(atPath: files.history.path)) ?? []).count
            lines.append("Replaced headers kept: \(replaced)")
            lines.append(
                "Header replacement by clients: \(settings.headerWrites ? "allowed" : "refused (header_writes = false)")"
            )
            let exists = FileManager.default.fileExists(atPath: files.keyFile.path)
            var key = "Key file: \(files.keyFile.path) (\(exists ? "present" : "missing")"
            if exists, TransportKeyFile.isOpenToOthers(files.keyFile) { key += ", readable by other users" }
            lines.append(key + ")")
        }
        if case .encrypted(let transport) = mode {
            let hidden = unlistedNames(
                in: opened.vault.rootURL, excluded: opened.configuration.excludedFolders, transport: transport,
                scan: unlisted)
            lines.append(
                "Names the clients cannot see: \(hidden.count)\(hidden.count >= UnlistedScan.limit ? "+" : "")")
            for path in hidden.prefix(20) { lines.append("  \(path)") }
        }
        if !configuration.davEnabled { lines.append("WebDAV is off ([dav] enabled), so nothing is synchronized.") }
        return lines
    }

    /// Walks the vault the way a listing would and collects the names that are left out (too long, not NFC).
    private static func unlistedNames(
        in root: URL, excluded: [String], transport: EncryptedTransport, scan: UnlistedScan
    ) -> [String] {
        // The folders the configuration excludes do not exist for the clients: they are not walked.
        let store = DAVStore(root: root, excludedFolders: excluded)
        let rootPath = root.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(atPath: rootPath) else { return [] }
        while let relative = walker.nextObject() as? String {
            if scan.isFull { break }
            let parts = relative.split(separator: "/").map(String.init)
            if store.isHidden(parts) || parts.contains(where: { EncryptedTransport.hiddenFolders.contains($0) }) {
                walker.skipDescendants()
                continue
            }
            if transport.wirePath(of: relative) == nil { walker.skipDescendants() }
        }
        return scan.paths
    }

    /// Changes the vault password at the server: wraps the vault key again (from the key file) with a new password
    /// and a new recovery key, and puts the header in place of the one the clients get. It is the way back when a
    /// client (or whoever sits on the way) replaced the header, and it works while the server runs.
    public static func changePassword(
        configuration: ServerConfiguration, vault name: String? = nil, newPassword: String,
        encryption: VaultEncryptionConfiguration = .standard
    ) throws -> String {
        let opened = try NoteServer.openedVault(configuration, named: name)
        let files = TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
        try files.requireOwner(vault: opened.vault.rootURL)
        guard newPassword.precomposedStringWithCanonicalMapping.count >= minimumPasswordLength else {
            throw ConfigurationError("The password must have at least \(minimumPasswordLength) characters.")
        }
        let key: VaultKey
        do { key = try TransportKeyFile.read(from: files.keyFile) } catch {
            throw ConfigurationError(
                "The vault key cannot be read from \(files.keyFile.path): without it the password cannot be changed. "
                    + "Restore the key file, or run `note62d encryption disable` and `init` to set the vault up anew "
                    + "(the clients have to be set up again).")
        }
        let header = TransportHeader(files: files)
        let current: (data: Data, version: TransportHeader.Version)
        do { current = try header.read() } catch {
            let original = FileManager.default.fileExists(atPath: files.original.path)
            throw ConfigurationError(
                "There is no header at \(files.header.path). "
                    + (original
                        ? "Copy \(files.original.path) to that place (it is the first header of the vault), "
                        : "")
                    + "or run `note62d encryption disable` and `init` to set the vault up anew.")
        }
        let parsed = try VaultHeader.parse(current.data)
        let fresh = try VaultEncryption.rewrapped(parsed, key: key, newPassword: newPassword, configuration: encryption)
        do {
            _ = try header.replace(with: fresh.header, matching: [current.version.etag])
        } catch {
            throw ConfigurationError("The header could not be replaced (\(error)); run the command again.")
        }
        return fresh.recoveryPhrase ?? ""
    }

    /// Back to the plain WebDAV server. The notes were never encrypted on the disk, so nothing is converted; the
    /// clients that were set up with the password cannot use the server as they are (they see a plain store).
    /// It takes away whatever is left of the set-up, whichever of the files are there (the header, the first header,
    /// the history, the remembered parts, the key, the mark of the vault), so it can be run again after a failure
    /// and `init` always follows it. It runs under the lock of the header: a replacement that is under way finishes
    /// first, and a later one finds no header.
    public static func disable(configuration: ServerConfiguration, vault name: String? = nil) throws -> [String] {
        let opened = try NoteServer.openedVault(configuration, named: name)
        let files = TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
        try files.requireOwner(vault: opened.vault.rootURL)
        let manager = FileManager.default
        var lines: [String] = []
        let removal: () throws -> Void = {
            // The mark goes first: with it left behind, a failed removal of the rest would lock the server for good.
            let marked = EncryptionMarker.isSet(in: opened.vault.rootURL)
            try EncryptionMarker.remove(in: opened.vault.rootURL)
            let hadHeader = manager.fileExists(atPath: files.header.path)
            let leftovers = [files.original, files.history, files.seen].filter { manager.fileExists(atPath: $0.path) }
            let hadKey = manager.fileExists(atPath: files.keyFile.path)
            guard marked || hadHeader || hadKey || !leftovers.isEmpty else {
                lines.append("The encrypted transport is not set up; nothing to remove.")
                return
            }
            if hadHeader { try manager.removeItem(at: files.header) }
            for leftover in leftovers { try manager.removeItem(at: leftover) }
            lines.append("The encrypted transport is switched off. Restart the server for it to take effect.")
            if marked { lines.append("The mark of the vault was removed.") }
            if !hadHeader { lines.append("There was no header (the state folder was lost?).") }
            if hadKey {
                do {
                    try manager.removeItem(at: files.keyFile)
                    lines.append("The key file \(files.keyFile.path) was removed.")
                } catch {
                    lines.append(
                        "The key file \(files.keyFile.path) could not be removed: remove it yourself, "
                            + "`init` does not overwrite it.")
                }
            }
            lines.append("Clients that were set up with the vault password have to be set up again as a plain server.")
        }
        // Without the folder there is nothing to race with (and the lock would make it).
        if manager.fileExists(atPath: files.directory.path) {
            try SecretFile.withLock(files.lock, removal)
        } else {
            try removal()
        }
        return lines
    }

    private static func files(_ configuration: ServerConfiguration, vault name: String?) throws -> TransportFiles {
        let opened = try NoteServer.openedVault(configuration, named: name)
        return TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
    }
}

/// The names a walk of the vault found unlistable (told by the transport while it is asked for the wire names).
final class UnlistedScan: @unchecked Sendable {
    static let limit = 5000
    private let lock = NSLock()
    private var found: [String] = []

    func add(_ path: String) { lock.withLock { if found.count < Self.limit { found.append(path) } } }
    var isFull: Bool { lock.withLock { found.count >= Self.limit } }
    var paths: [String] { lock.withLock { found } }
}
