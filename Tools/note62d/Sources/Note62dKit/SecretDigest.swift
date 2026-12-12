import Foundation
import SyncKit

/// A secret in the configuration is either the secret itself or its SHA-256 digest written as `sha256:<64 hex>`.
/// A digest is all the server needs to recognise a token (the secrets are long random strings, so no salt or slow
/// hash is needed), and a leaked configuration or token store then does not hand out working tokens.
enum SecretDigest {
    static let prefix = "sha256:"

    /// True for `sha256:` and 64 lowercase hexadecimal digits.
    static func isDigest(_ stored: String) -> Bool {
        guard stored.hasPrefix(prefix) else { return false }
        let hex = stored.dropFirst(prefix.count)
        return hex.utf8.count == 64 && hex.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    static func digest(of secret: String) -> String {
        prefix + ContentHash.sha256Hex(Data(secret.utf8))
    }

    /// The digest form of a stored secret, so that a plain secret and the digest of the same secret are seen as one.
    static func canonical(_ stored: String) -> String {
        isDigest(stored) ? stored : digest(of: stored)
    }

    /// Whether the secret a client sent is the stored one. The time does not tell how much of it was right: a
    /// digest is compared whole after the sent secret is hashed, a plain secret byte by byte over its whole length.
    static func matches(stored: String, presented: String) -> Bool {
        if isDigest(stored) { return ConstantTime.equal(stored, digest(of: presented)) }
        return ConstantTime.equal(stored, presented)
    }

    /// A new random secret (32 bytes from the system generator, 64 hexadecimal digits).
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }
}

extension AccessToken {
    func matches(_ presented: String) -> Bool {
        SecretDigest.matches(stored: secret, presented: presented)
    }
}

extension CalendarFeed {
    func matches(_ presented: String) -> Bool {
        SecretDigest.matches(stored: secret, presented: presented)
    }
}
