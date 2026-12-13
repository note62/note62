import Foundation
import SyncKit

/// `note62d encryption init|status|disable` (docs/13, ADR 0008): setting up the encrypted transport of a vault is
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
    }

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
        let files = try self.files(configuration, vault: name)
        guard !FileManager.default.fileExists(atPath: files.header.path) else {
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
        // The key first: a key without a header does nothing, a header without a key would lock the server.
        try TransportKeyFile.write(vault.key, to: files.keyFile)
        do {
            try SecretFile.write(try vault.header.encoded(), to: files.header, replacing: false)
        } catch {
            try? FileManager.default.removeItem(at: files.keyFile)
            throw error
        }
        return Created(
            recoveryPhrase: vault.recoveryPhrase ?? "", keyFile: files.keyFile.path, headerFile: files.header.path)
    }

    /// What the server would do with the files now, one line each. Nothing secret is in it.
    public static func status(
        configuration: ServerConfiguration, vault name: String? = nil,
        encryption: VaultEncryptionConfiguration = .standard
    ) throws -> [String] {
        let files = try self.files(configuration, vault: name)
        var lines: [String] = []
        switch TransportMode.load(files, policy: encryption.policy) {
        case .off:
            lines.append("Encrypted transport: off (no header at \(files.header.path))")
        case .encrypted:
            lines.append("Encrypted transport: on")
        case .locked(let reason):
            lines.append("Encrypted transport: LOCKED, \(reason)")
            lines.append("The synchronization interface refuses every request until this is fixed.")
        }
        let data = FileManager.default.contents(atPath: files.header.path)
        if let data, let header = try? VaultHeader.parse(data) {
            lines.append("Vault ID: \(header.vaultID)")
            lines.append("Key derivation: \(header.kdf.alg), \(header.kdf.iterations) iterations")
            lines.append("Recovery key: \(header.recoveryWrap == nil ? "not set" : "set")")
            lines.append("Header: \(files.header.path)")
            let exists = FileManager.default.fileExists(atPath: files.keyFile.path)
            var key = "Key file: \(files.keyFile.path) (\(exists ? "present" : "missing")"
            if exists, TransportKeyFile.isOpenToOthers(files.keyFile) { key += ", readable by other users" }
            lines.append(key + ")")
        }
        if !configuration.davEnabled { lines.append("WebDAV is off ([dav] enabled), so nothing is synchronized.") }
        return lines
    }

    /// Back to the plain WebDAV server. The notes were never encrypted on the disk, so nothing is converted; the
    /// clients that were set up with the password cannot use the server as they are (they see a plain store).
    public static func disable(configuration: ServerConfiguration, vault name: String? = nil) throws -> [String] {
        let files = try self.files(configuration, vault: name)
        guard FileManager.default.fileExists(atPath: files.header.path) else {
            throw ConfigurationError("The encrypted transport is not set up (no header at \(files.header.path)).")
        }
        try FileManager.default.removeItem(at: files.header)
        try? FileManager.default.removeItem(at: files.previousHeader)
        var lines = ["The encrypted transport is switched off. Restart the server for it to take effect."]
        if FileManager.default.fileExists(atPath: files.keyFile.path) {
            do {
                try FileManager.default.removeItem(at: files.keyFile)
                lines.append("The key file \(files.keyFile.path) was removed.")
            } catch {
                lines.append("The key file \(files.keyFile.path) could not be removed: remove it yourself.")
            }
        }
        lines.append("Clients that were set up with the vault password have to be set up again as a plain server.")
        return lines
    }

    private static func files(_ configuration: ServerConfiguration, vault name: String?) throws -> TransportFiles {
        let opened = try NoteServer.openedVault(configuration, named: name)
        return TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
    }
}
