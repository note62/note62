import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// How the data key of a locked file (and the private key of a retired pair) is wrapped to a vault key pair.
///
/// A key pair has exactly one suite for its whole life; every locked file records the suite it was wrapped with in its `wrap`
/// field, and the suite is bound into the HPKE `info`, so a file cannot be switched to another suite without failing to open.
public enum LockKeySuite: String, Sendable, Equatable, CaseIterable {
    /// HPKE (RFC 9180) with DHKEM(X25519, HKDF-SHA256). Not resistant to a quantum attacker. Read and kept for old files.
    case classical = "X25519"
    /// HPKE with the X-Wing KEM (ML-KEM-768 + X25519 combined, draft-connolly-cfrg-xwing-kem), HKDF-SHA256 and AES-256-GCM.
    /// The standard hybrid suite of CryptoKit (macOS / iOS 26) and swift-crypto (4.0); the data key stays safe if either
    /// ML-KEM or X25519 holds. The private key of a pair is the 32-byte X-Wing seed.
    case hybrid = "XWING-MLKEM768-X25519"

    /// Value of the `wrap` field of the `.n62lock` metadata.
    public var wrapAlgorithm: String {
        switch self {
        case .classical: "HPKE-X25519"
        case .hybrid: "HPKE-XWING"
        }
    }

    /// Length of the raw public key of a pair.
    public var publicKeyLength: Int {
        switch self {
        case .classical: 32
        case .hybrid: 1216
        }
    }

    /// Length of the HPKE encapsulated key (`enc`) at the start of a wrapped key.
    var encapsulatedKeyLength: Int {
        switch self {
        case .classical: 32
        case .hybrid: 1120
        }
    }

    /// `enc || HPKE seal` of a 32-byte secret (16-byte GCM tag).
    var wrappedKeyLength: Int { encapsulatedKeyLength + 32 + LockedFile.tagLength }

    /// Version of the key file of a pair with this suite: 1 is the original X25519 format, 2 adds the `suite` field.
    var keyFileVersion: Int {
        switch self {
        case .classical: 1
        case .hybrid: 2
        }
    }

    /// Whether this device and build can use the suite. The classical suite always works. The hybrid suite needs
    /// macOS / iOS 26 (CryptoKit has X-Wing from then on); on Linux it needs swift-crypto 4, which this package does not
    /// use yet (it is pinned below 4.0, see `docs/adr/0009-postkvantove-baleni-klice.md`).
    public var isSupportedHere: Bool {
        switch self {
        case .classical: true
        case .hybrid: HybridBackend.isAvailable
        }
    }

    /// The suite for a new key pair where the caller may choose by what the device can do: hybrid when this device has X-Wing,
    /// classical otherwise. This is for callers that announce the result to the user (the settings of the app, `n62 lock`);
    /// nothing else in LockKit chooses a suite for the caller, and an existing hybrid pair is never moved to the classical one.
    public static var preferredForNewPairs: LockKeySuite { hybrid.isSupportedHere ? .hybrid : .classical }

    init?(wrapAlgorithm: String) {
        guard let suite = LockKeySuite.allCases.first(where: { $0.wrapAlgorithm == wrapAlgorithm }) else { return nil }
        self = suite
    }

    /// Fails with ``LockError/hybridUnsupported`` when this device cannot use the suite. Never substitutes another suite.
    func requireSupport() throws {
        guard isSupportedHere else { throw LockError.hybridUnsupported }
    }
}

/// The X-Wing backend. Compiled only where the crypto library has it (CryptoKit); everything else reports
/// ``LockError/hybridUnsupported``, so reading classical files works everywhere and nothing is ever written with a weaker suite.
enum HybridBackend {
    static var isAvailable: Bool {
        if LockTesting.hybridUnavailable { return false }
        #if canImport(CryptoKit)
        if #available(macOS 26.0, iOS 26.0, *) { return true }
        #endif
        return false
    }

    /// Public key (1216 bytes) of the key pair with this 32-byte seed.
    static func publicKey(seed: Data) throws -> Data {
        #if canImport(CryptoKit)
        guard !LockTesting.hybridUnavailable, #available(macOS 26.0, iOS 26.0, *) else {
            throw LockError.hybridUnsupported
        }
        guard seed.count == 32 else { throw LockError.cryptoFailure("hybrid private key length") }
        let key = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
        return Data(Array(key.publicKey.rawRepresentation))
        #else
        throw LockError.hybridUnsupported
        #endif
    }

    /// Parses the public key where the library can; on a device without X-Wing only the length was checked.
    static func validate(publicKey: Data) throws {
        #if canImport(CryptoKit)
        if !LockTesting.hybridUnavailable, #available(macOS 26.0, iOS 26.0, *) {
            _ = try XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKey)
        }
        #endif
    }

    /// HPKE seal of `secret` to the hybrid public key: `enc (1120 B) || ciphertext || tag`.
    static func seal(_ secret: Data, to publicKey: Data, info: Data, aad: Data) throws -> Data {
        #if canImport(CryptoKit)
        guard !LockTesting.hybridUnavailable, #available(macOS 26.0, iOS 26.0, *) else {
            throw LockError.hybridUnsupported
        }
        let key = try XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKey)
        var sender = try HPKE.Sender(
            recipientKey: key, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: info)
        return sender.encapsulatedKey + (try sender.seal(secret, authenticating: aad))
        #else
        throw LockError.hybridUnsupported
        #endif
    }

    /// Opens a seal made by ``seal(_:to:info:aad:)``. Any failure of the key schedule or the AEAD is an authentication failure.
    static func open(_ sealed: Data, seed: Data, info: Data, aad: Data) throws -> Data {
        #if canImport(CryptoKit)
        guard !LockTesting.hybridUnavailable, #available(macOS 26.0, iOS 26.0, *) else {
            throw LockError.hybridUnsupported
        }
        let encLength = LockKeySuite.hybrid.encapsulatedKeyLength
        guard sealed.count > encLength else { throw LockError.authenticationFailed }
        do {
            let key = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
            var recipient = try HPKE.Recipient(
                privateKey: key, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: info,
                encapsulatedKey: Data(Array(sealed.prefix(encLength))))
            return try recipient.open(Data(Array(sealed.dropFirst(encLength))), authenticating: aad)
        } catch {
            throw LockError.authenticationFailed
        }
        #else
        throw LockError.hybridUnsupported
        #endif
    }
}

/// HPKE wrapping of a 32-byte secret (a data key, or the private key of a retired pair) to a key pair, in either suite.
enum LockKeyWrap {
    static func seal(_ secret: Data, to key: LockPublicKey, info: Data, aad: Data) throws -> Data {
        try lockGuard {
            switch key.suite {
            case .classical:
                let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.rawRepresentation)
                var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: LockedFile.suite, info: info)
                return sender.encapsulatedKey + (try sender.seal(secret, authenticating: aad))
            case .hybrid:
                return try HybridBackend.seal(secret, to: key.rawRepresentation, info: info, aad: aad)
            }
        }
    }

    static func open(_ sealed: Data, with key: UnlockedKey, info: Data, aad: Data) throws -> Data {
        switch key.suite {
        case .classical:
            guard sealed.count > key.suite.encapsulatedKeyLength else { throw LockError.authenticationFailed }
            do {
                let privateKey = try key.secret.withBytes {
                    try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0)
                }
                var recipient = try HPKE.Recipient(
                    privateKey: privateKey, ciphersuite: LockedFile.suite, info: info,
                    encapsulatedKey: sealed.prefix(key.suite.encapsulatedKeyLength))
                return try recipient.open(sealed.dropFirst(key.suite.encapsulatedKeyLength), authenticating: aad)
            } catch {
                throw LockError.authenticationFailed
            }
        case .hybrid:
            return try key.secret.withBytes { try HybridBackend.open(sealed, seed: $0, info: info, aad: aad) }
        }
    }
}

/// Test hook: makes this module behave as on a device without X-Wing, so the "no hybrid suite" paths are testable on a new system.
/// A task-local value, so parallel tests do not see each other's setting; it is never set in production code.
@_spi(Testing) public enum LockTesting {
    @TaskLocal public static var hybridUnavailable = false
}
