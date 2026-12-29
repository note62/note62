/// Typed errors of LockKit. Nothing in LockKit crashes on malformed input; every failure ends up here.
public enum LockError: Error, Equatable, Sendable {
    // Locked file container
    /// The data does not start with the `N62LOCK` magic.
    case notALockedFile
    /// The file declares a format version this build does not know.
    case unsupportedVersion(String)
    /// The header or the metadata line is malformed (also: non-canonical JSON, unknown or missing fields).
    case malformedFile(String)
    /// The file ends before the full container was read.
    case truncated
    /// An algorithm identifier in the metadata is not supported.
    case unsupportedAlgorithm(String)
    /// Authentication failed: the content or metadata was modified, or the key is not the right one.
    case authenticationFailed
    /// The file is encrypted for another key pair than the one supplied.
    case keyMismatch(expected: String, supplied: String)
    /// No unlocked key for this key ID is available in the session.
    case keyUnavailable(String)
    /// The file or key pair uses the hybrid post-quantum suite (X-Wing: ML-KEM-768 + X25519), which this device or build cannot
    /// do. Every supported system can (macOS / iOS 26, Linux with swift-crypto 4); only the test hook produces it today.
    /// Nothing was changed and no weaker suite was used instead.
    case hybridUnsupported
    /// Re-wrapping would move the data key of a hybrid file to a classical (X25519) key pair, which is never done silently.
    case downgradeRefused

    // Keys
    /// The key ID contains characters outside `[A-Za-z0-9_-]` or has a bad length (it is used as a file name).
    case invalidKeyID
    /// The key file is malformed or inconsistent (for example the public key does not match the private one).
    case invalidKeyFile(String)
    /// The password is empty.
    case emptyPassword
    /// The password is wrong (or the wrapped private key was modified; the two cannot be told apart).
    case wrongPassword
    /// The recovery key is wrong (or the wrapped private key was modified).
    case wrongRecoveryKey
    /// The key pair is retired: it has no password and no recovery key, it is opened through its successor.
    case keyRetired(String)
    /// The key pair has no recovery key set up.
    case noRecoveryKey
    /// The KDF algorithm is not supported.
    case unsupportedKDF(String)
    /// KDF parameters are outside the allowed range (too weak, or so strong that a hostile file could stall the app).
    case kdfParametersOutOfRange
    /// The recovery phrase is not valid (see ``RecoveryKeyProblem``).
    case invalidRecoveryKey(RecoveryKeyProblem)
    /// The crypto library rejected an input (for example a key of the wrong size).
    case cryptoFailure(String)
    /// The random source did not deliver the requested number of bytes.
    case randomSourceFailure

    // Storage
    /// The key file is not the one the change was made from: somebody changed it meanwhile. Nothing was written.
    case keyFileChanged
    /// The file name does not end with `.n62lock` (or has no base name).
    case notALockedFileName
    /// A file system operation failed.
    case io(String)
}

/// Why a 24-word recovery phrase was rejected.
public enum RecoveryKeyProblem: Equatable, Sendable {
    case wrongWordCount(Int)
    case wrongEntropyLength(Int)
    case unknownWord(position: Int)
    case badChecksum
}
