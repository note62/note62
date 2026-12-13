import Foundation
import LockKit

/// Why the encryption layer refused to go on (`docs/adr/0007-sifrovani-vaultu.md`). The cases carry no secrets: no
/// password, no key and no file content, only what the user may see anyway.
public enum VaultEncryptionError: Error, Equatable, Sendable, CustomStringConvertible {
    case emptyPassword
    /// The password is wrong, or the wrapped key in the header was modified (the two cannot be told apart).
    case wrongPassword
    /// The recovery key is wrong, or the wrapped key in the header was modified.
    case wrongRecoveryKey
    /// The vault was set up without a recovery key.
    case noRecoveryKey
    /// The remote store holds files but no encryption header: it is not an encrypted vault, nothing was written.
    case remoteNotEncrypted
    /// The remote store is an encrypted vault but this client works without encryption: nothing was written.
    case remoteIsEncrypted
    /// Encryption can only be set up on an empty remote store (turning it on later means uploading everything again).
    case remoteNotEmpty
    /// The remote store already has an encryption header.
    case alreadyEncrypted
    /// The header is not valid (malformed, inconsistent sizes; fields it does not know are ignored, a newer format has a newer version).
    case invalidHeader(String)
    /// The header or a file was written by a newer version of the format.
    case unsupportedVersion(Int)
    case unsupportedKDF
    /// KDF parameters outside the accepted range: too weak (a hostile server lowering them) or so strong that they
    /// would stall the app.
    case kdfParametersOutOfRange
    /// The key does not belong to the header of this remote store (the vault was created again, or a wrong account).
    case keyDoesNotMatch
    /// A complete listing of an encrypted remote store lacks the header: the server was reset or tampered with.
    case headerMissing
    /// The header of the remote store now belongs to another vault than the one this client opened.
    case vaultChanged
    /// The header was changed by another device while this one wrote it (password change, recovery key).
    case headerChanged
    /// The file on the server is not what was written for this path: modified, truncated, swapped with another
    /// path or not encrypted by Note62. It is not used and the local file stays as it is.
    case corrupted(path: String)
    /// A name is too long to be stored encrypted (`SyncEncryptionLimits.maximumNameBytes`).
    case nameTooLong(String)
    /// A path that cannot be encrypted (empty component, NUL).
    case invalidPath
    case invalidKey
    case randomSourceFailure

    public var description: String {
        switch self {
        case .emptyPassword: return "The password is empty."
        case .wrongPassword: return "The password is wrong."
        case .wrongRecoveryKey: return "The recovery key is wrong."
        case .noRecoveryKey: return "The vault has no recovery key."
        case .remoteNotEncrypted: return "The remote store is not an encrypted vault."
        case .remoteIsEncrypted: return "The remote store is an encrypted vault, but encryption is off on this device."
        case .remoteNotEmpty: return "The remote store is not empty, encryption can only be set up on an empty one."
        case .alreadyEncrypted: return "The remote store is already an encrypted vault."
        case .invalidHeader(let reason): return "The vault header is invalid: \(reason)."
        case .unsupportedVersion(let version): return "Unsupported encryption format version \(version)."
        case .unsupportedKDF: return "Unsupported key derivation."
        case .kdfParametersOutOfRange: return "The key derivation parameters are outside the accepted range."
        case .keyDoesNotMatch: return "The stored key does not belong to this remote vault."
        case .headerMissing: return "The encryption header is missing from the remote store."
        case .vaultChanged: return "The remote store now holds another encrypted vault."
        case .headerChanged: return "The vault header was changed by another device, try again."
        case .corrupted(let path): return "The remote file for \(path) is damaged or was replaced; it was not used."
        case .nameTooLong(let name): return "The name is too long to be stored encrypted: \(name)"
        case .invalidPath: return "The path cannot be encrypted."
        case .invalidKey: return "The vault key is not valid."
        case .randomSourceFailure: return "The random source failed."
        }
    }
}

/// Limits of the format that a user can run into.
public enum SyncEncryptionLimits {
    /// Longest name of one file or folder (UTF-8 bytes): the encrypted name (16 B tag, Base64) has to fit
    /// into the 255 characters most servers allow.
    public static let maximumNameBytes = 173
}

/// Which KDF parameters a client accepts when it opens a header (the server controls the header, so it must not be
/// able to weaken the password protection or to stall the app). Tests inject small values; the app uses ``standard``.
public struct VaultEncryptionPolicy: Sendable, Equatable {
    public var minimumIterations: Int
    public var maximumIterations: Int

    public init(minimumIterations: Int, maximumIterations: Int) {
        self.minimumIterations = minimumIterations
        self.maximumIterations = maximumIterations
    }

    /// The same bounds as the locked notes (`docs/16-zamcene-poznamky.md`).
    public static let standard = VaultEncryptionPolicy(minimumIterations: 210_000, maximumIterations: 10_000_000)
}

/// Injectable settings of the encryption: KDF cost, accepted bounds and the random source.
public struct VaultEncryptionConfiguration: Sendable {
    /// PBKDF2-HMAC-SHA256 iterations of a new header.
    public var kdfIterations: Int
    public var policy: VaultEncryptionPolicy
    public var random: any LockRandom

    public init(
        kdfIterations: Int = 600_000, policy: VaultEncryptionPolicy = .standard,
        random: any LockRandom = SystemLockRandom()
    ) {
        self.kdfIterations = kdfIterations
        self.policy = policy
        self.random = random
    }

    public static var standard: VaultEncryptionConfiguration { VaultEncryptionConfiguration() }
}
