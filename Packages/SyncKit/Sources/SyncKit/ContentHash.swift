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
