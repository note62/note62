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
    /// The header names a password KDF other than Argon2id (a vault made by an older version used PBKDF2: set it up again).
    case unsupportedKDF(String)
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
        case .unsupportedKDF(let alg):
            let hint = "only Argon2id is supported, a vault made by an older version has to be set up again"
            return "Unsupported key derivation \"\(alg)\": \(hint)."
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
    public static let maximumNameBytes = 175
}

/// Which Argon2id parameters a client accepts when it opens a header (the server controls the header, so it must not be
/// able to weaken the password protection or to stall the app). The bounds of the app are those of the locked notes
/// (`LockPolicy.standard`); tests inject small values.
public struct VaultEncryptionPolicy: Sendable, Equatable {
    public var minimumTimeCost: Int
    public var maximumTimeCost: Int
    public var minimumMemoryKiB: Int
    public var maximumMemoryKiB: Int
    public var maximumParallelism: Int

    public init(
        minimumTimeCost: Int, maximumTimeCost: Int, minimumMemoryKiB: Int, maximumMemoryKiB: Int,
        maximumParallelism: Int
    ) {
        self.minimumTimeCost = minimumTimeCost
        self.maximumTimeCost = maximumTimeCost
        self.minimumMemoryKiB = minimumMemoryKiB
        self.maximumMemoryKiB = maximumMemoryKiB
        self.maximumParallelism = maximumParallelism
    }

    /// The bounds of a ``LockPolicy``.
    public init(_ policy: LockPolicy) {
        self.init(
            minimumTimeCost: policy.minimumTimeCost, maximumTimeCost: policy.maximumTimeCost,
            minimumMemoryKiB: policy.minimumMemoryKiB, maximumMemoryKiB: policy.maximumMemoryKiB,
            maximumParallelism: policy.maximumParallelism)
    }

    /// The same bounds as the locked notes (`docs/16-zamcene-poznamky.md`).
    public static let standard = VaultEncryptionPolicy(.standard)

    var lockPolicy: LockPolicy {
        LockPolicy(
            minimumTimeCost: minimumTimeCost, maximumTimeCost: maximumTimeCost, minimumMemoryKiB: minimumMemoryKiB,
            maximumMemoryKiB: maximumMemoryKiB, maximumParallelism: maximumParallelism)
    }

    /// Throws for a KDF that is not Argon2id (``VaultEncryptionError/unsupportedKDF(_:)``) or whose parameters are
    /// outside the bounds (``VaultEncryptionError/kdfParametersOutOfRange``); nothing is derived.
    func validate(_ kdf: VaultHeader.PasswordKDF) throws {
        guard kdf.alg == VaultHeader.PasswordKDF.argon2id else {
            throw VaultEncryptionError.unsupportedKDF(String(kdf.alg.prefix(32)))
        }
        guard (16...64).contains(kdf.salt.count), let memoryKiB = kdf.memoryKiB, let parallelism = kdf.parallelism,
            lockPolicy.accepts(timeCost: kdf.iterations, memoryKiB: memoryKiB, parallelism: parallelism)
        else { throw VaultEncryptionError.kdfParametersOutOfRange }
    }
}

/// Injectable settings of the encryption: Argon2id cost, accepted bounds and the random source.
public struct VaultEncryptionConfiguration: Sendable {
    /// Argon2id passes `t` of a new header.
    public var timeCost: Int
    /// Argon2id memory `m` in KiB of a new header.
    public var memoryKiB: Int
    /// Argon2id lanes `p` of a new header.
    public var parallelism: Int
    public var policy: VaultEncryptionPolicy
    public var random: any LockRandom

    /// The defaults are those of the locked notes (`KDFParameters.standard`): 64 MiB, 3 passes, 1 lane.
    public init(
        timeCost: Int = 3, memoryKiB: Int = 65_536, parallelism: Int = 1,
        policy: VaultEncryptionPolicy = .standard, random: any LockRandom = SystemLockRandom()
    ) {
        self.timeCost = timeCost
        self.memoryKiB = memoryKiB
        self.parallelism = parallelism
        self.policy = policy
        self.random = random
    }

    public static var standard: VaultEncryptionConfiguration { VaultEncryptionConfiguration() }

    /// A new password KDF with these costs and `salt`.
    func passwordKDF(salt: Data) -> VaultHeader.PasswordKDF {
        VaultHeader.PasswordKDF(
            alg: VaultHeader.PasswordKDF.argon2id, iterations: timeCost, salt: salt, memoryKiB: memoryKiB,
            parallelism: parallelism)
    }
}
