import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// SHA-256 of file content, the identity of content in the sync state (`docs/06-sync.md`). CryptoKit on Apple
/// platforms, swift-crypto on Linux.
public enum ContentHash {
    /// Lowercase hexadecimal digest (64 characters).
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// SHA-256 of content that arrives in pieces (an upload), so it never has to be in memory whole.
public struct IncrementalContentHash {
    private var hasher = SHA256()

    public init() {}

    public mutating func update(_ data: Data) { hasher.update(data: data) }

    /// Lowercase hexadecimal digest of everything so far, as ``ContentHash/sha256Hex(_:)``.
    public func hex() -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
