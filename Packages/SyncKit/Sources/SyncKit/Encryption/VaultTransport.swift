import Foundation
import LockKit

/// The server's side of an encrypted vault (`docs/adr/0008-sifrovany-prenos-note62d.md`): a server that holds the
/// vault key and stores the files readable presents itself to the clients as the encrypted store of ADR 0007. It
/// encrypts what it sends (paths and content, the same format as ``EncryptedSyncAdapter``) and opens what it gets.
///
/// This type only does the cryptography and the checks of a header; it keeps no state and never touches a store.
public struct VaultTransportCipher: Sendable {
    /// Bytes an encrypted file is larger than its content.
    public static let fileOverhead = Int64(VaultCrypto.fileOverhead)

    public let vaultID: String
    private let key: VaultKey
    private let random: any LockRandom
    private let policy: VaultEncryptionPolicy

    /// - Throws: ``VaultEncryptionError/keyDoesNotMatch`` when `key` does not belong to `header`.
    public init(
        key: VaultKey, header: VaultHeader, policy: VaultEncryptionPolicy = .standard,
        random: any LockRandom = SystemLockRandom()
    ) throws {
        guard header.matches(key) else { throw VaultEncryptionError.keyDoesNotMatch }
        self.key = key
        self.random = random
        self.policy = policy
        vaultID = header.vaultID
    }

    /// The name of a vault path on the wire (`a/b` as one token per component). The path must be in NFC.
    public func encryptPath(_ path: String) throws -> String { try VaultCrypto.encryptPath(path, key: key) }

    /// The vault path of a name on the wire. Nothing that is not a name of this vault gives a path (a token of
    /// another folder, another vault, a changed one), and neither does a path that is not in NFC.
    public func decryptPath(_ name: String) throws -> String {
        let path = try VaultCrypto.decryptPath(name, key: key)
        guard path.unicodeScalars.elementsEqual(path.precomposedStringWithCanonicalMapping.unicodeScalars) else {
            throw VaultEncryptionError.invalidPath
        }
        return path
    }

    /// The content of the file `path` as it goes over the wire.
    public func seal(_ content: Data, path: String) throws -> Data {
        let bytes = random.bytes(VaultCrypto.saltLength)
        guard bytes.count == VaultCrypto.saltLength else { throw VaultEncryptionError.randomSourceFailure }
        return try VaultCrypto.encryptFile(content, path: path, key: key, salt: Data(bytes))
    }

    /// The content of what a client sent for the file `path`; anything that is not a file of this vault written for
    /// this very path is ``VaultEncryptionError/corrupted(path:)``.
    public func open(_ sealed: Data, path: String) throws -> Data {
        try VaultCrypto.decryptFile(sealed, path: path, key: key)
    }

    /// Checks a header a client wants to store in place of the current one (a password change, a new recovery key):
    /// it must be a valid header of the same vault, with the key check of the key this server holds and a key
    /// derivation within the limits. What the wraps hold cannot be checked (the server has neither the password
    /// nor the recovery key); they are authenticated for the clients, who open them.
    public func acceptedReplacement(_ data: Data) throws -> VaultHeader {
        let header = try VaultHeader.parse(data)
        guard header.vaultID == vaultID, header.matches(key) else { throw VaultEncryptionError.vaultChanged }
        guard header.kdf.alg == VaultHeader.PasswordKDF.pbkdf2 else { throw VaultEncryptionError.unsupportedKDF }
        guard (policy.minimumIterations...policy.maximumIterations).contains(header.kdf.iterations),
            (16...64).contains(header.kdf.salt.count)
        else { throw VaultEncryptionError.kdfParametersOutOfRange }
        return header
    }
}
