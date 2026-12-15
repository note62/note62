import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Public key of a vault key pair: all that is needed to lock (encrypt) a file. Safe to keep unprotected.
public struct LockPublicKey: Sendable, Equatable {
    public let kid: String
    /// How files are wrapped to this key.
    public let suite: LockKeySuite
    /// Raw public key: X25519 (32 bytes) or X-Wing (1216 bytes), see ``suite``.
    public let rawRepresentation: Data

    public init(kid: String, suite: LockKeySuite = .classical, rawRepresentation: Data) throws {
        guard LockBytes.isValidKeyID(kid) else { throw LockError.invalidKeyID }
        switch suite {
        case .classical:
            // Validates the length.
            _ = try lockGuard { try Curve25519.KeyAgreement.PublicKey(rawRepresentation: rawRepresentation) }
        case .hybrid:
            // Only the length: a device without X-Wing must still be able to list the key files of a vault.
            guard rawRepresentation.count == suite.publicKeyLength else {
                throw LockError.cryptoFailure("hybrid public key length")
            }
            try lockGuard { try HybridBackend.validate(publicKey: rawRepresentation) }
        }
        self.kid = kid
        self.suite = suite
        self.rawRepresentation = rawRepresentation
    }

    /// Short fingerprint (first 16 bytes of SHA-256 over `kid`, a zero byte and the public key, as hex in groups of four).
    /// The app should pin it on the device after the first unlock and compare it before encrypting without a password,
    /// because the public key lives in a synced file and a malicious server could swap it.
    public var fingerprint: String {
        let digest = Array(SHA256.hash(data: Data(kid.utf8) + [0] + rawRepresentation).prefix(16))
        return stride(from: 0, to: digest.count, by: 2)
            .map { String(format: "%02x%02x", digest[$0], digest[$0 + 1]) }.joined(separator: " ")
    }
}

/// Container format `.n62lock`, see `docs/16-zamcene-poznamky.md`:
///
///     N62LOCK 1
///     {"alg":"AES-256-GCM","kid":"<kid>","wrap":"HPKE-XWING","encKey":"<base64>","nonce":"<base64>"}
///     <base64 of ciphertext || 16-byte GCM tag>
///
/// - Every file gets a fresh random 256-bit data key and a fresh random 96-bit nonce.
/// - The data key is wrapped with HPKE (RFC 9180, base mode, HKDF-SHA256, AES-256-GCM) to the vault public key, so locking
///   needs no password. The KEM is chosen by `wrap`, which is the suite of the key pair (``LockKeySuite``): `HPKE-XWING` is the
///   hybrid post-quantum X-Wing KEM (ML-KEM-768 + X25519; `encKey` is `enc (1120 B) || sealed data key (48 B)`) and is what
///   new files get; `HPKE-X25519` is DHKEM(X25519) (`enc (32 B) || sealed data key (48 B)`) and is only read, or written when
///   the caller explicitly locks to a classical key. A key pair never changes its suite and a file is never silently written
///   with a weaker suite than the key it is locked to.
/// - Authentication: the content AEAD authenticates `"N62LOCK 1\n" + alg + "\n" + nonce(base64)` (version, algorithm and nonce).
///   The HPKE `info` binds version, wrap algorithm and `kid`; the HPKE `aad` is the same content AAD. Together every metadata field is
///   authenticated (`encKey` and `kid` through the HPKE open, `alg` and `nonce` through the content tag), yet re-wrapping the data key
///   to another key pair leaves the ciphertext byte-for-byte untouched ("change of password / migration does not re-encrypt").
/// - The metadata line must be canonical (fixed key order, no whitespace, unknown fields rejected) and Base64 must be canonical,
///   so no two different files decode to the same content.
public enum LockedFile {
    /// File name suffix of a locked file (`Note.md` becomes `Note.md.n62lock`).
    public static let pathExtension = "n62lock"

    static let magic = "N62LOCK"
    static let version = "1"
    static let headerLine = "N62LOCK 1"
    static let contentAlgorithm = "AES-256-GCM"
    static let maximumMetadataBytes = 4096
    static let tagLength = 16

    /// The classical (X25519) HPKE suite. A computed property: swift-crypto on Linux does not mark `HPKE.Ciphersuite` as `Sendable`.
    static var suite: HPKE.Ciphersuite {
        HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_256)
    }

    struct Parsed {
        let kid: String
        let suite: LockKeySuite
        let encKey: Data
        let nonce: Data
        let nonceText: String
        let ciphertextAndTag: Data
    }

    // MARK: Public API

    /// The most bytes a locked file can take for `plainSize` bytes of content (Base64 body, tag, header and the largest
    /// metadata line). Compare the size of a container with this, never with a limit meant for the content.
    public static func maximumContainerSize(forPlainSize plainSize: Int) -> Int {
        (plainSize + tagLength + 2) / 3 * 4 + maximumMetadataBytes + headerLine.utf8.count + 3
    }

    /// Key ID the file is encrypted for (parses and validates the container structure, does not decrypt).
    public static func keyID(of data: Data) throws -> String {
        try parse(data).kid
    }

    /// Suite the data key of the file is wrapped with (parses and validates the container structure, does not decrypt).
    /// Works on every device; ``decrypt(_:with:)`` of a hybrid file needs ``LockKeySuite/isSupportedHere``.
    public static func suite(of data: Data) throws -> LockKeySuite {
        try parse(data).suite
    }

    /// Whether the data starts with the `N62LOCK` magic (a cheap check; says nothing about validity).
    public static func looksLocked(_ data: Data) -> Bool {
        data.starts(with: Data(magic.utf8))
    }

    /// Encrypts `plaintext` (a note including front matter, an attachment, or empty data) for `key`.
    public static func encrypt(
        _ plaintext: Data, to key: LockPublicKey, random: any LockRandom = SystemLockRandom()
    ) throws -> Data {
        try lockGuard { try encryptUnguarded(plaintext, to: key, random: random) }
    }

    private static func encryptUnguarded(
        _ plaintext: Data, to key: LockPublicKey, random: any LockRandom
    ) throws -> Data {
        // Before any work, and never replaced by a weaker suite: a hybrid key on a device without X-Wing is an error.
        try key.suite.requireSupport()
        var keyBytes = try LockBytes.randomData(random, 32)
        defer { LockBytes.wipe(&keyBytes) }
        let nonceBytes = try LockBytes.randomData(random, 12)
        let nonceText = nonceBytes.base64EncodedString()
        let aad = contentAAD(nonceText: nonceText)

        let dataKey = SymmetricKey(data: keyBytes)
        let sealed = try AES.GCM.seal(
            plaintext, using: dataKey, nonce: AES.GCM.Nonce(data: nonceBytes), authenticating: aad)
        let encKey = try wrap(keyBytes, to: key, aad: aad)
        return assemble(
            kid: key.kid, suite: key.suite, encKey: encKey, nonceText: nonceText, body: sealed.ciphertext + sealed.tag)
    }

    /// Decrypts a locked file with the unlocked private key of the pair it was encrypted for.
    /// Throws a ``LockError``; never returns partial plaintext.
    public static func decrypt(_ data: Data, with key: UnlockedKey) throws -> Data {
        try lockGuard { try decryptUnguarded(data, with: key) }
    }

    private static func decryptUnguarded(_ data: Data, with key: UnlockedKey) throws -> Data {
        let parsed = try parse(data)
        try parsed.suite.requireSupport()
        guard parsed.kid == key.kid else { throw LockError.keyMismatch(expected: parsed.kid, supplied: key.kid) }
        let aad = contentAAD(nonceText: parsed.nonceText)
        var keyBytes = try key.unwrap(parsed, aad: aad)
        defer { LockBytes.wipe(&keyBytes) }
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: parsed.nonce),
            ciphertext: parsed.ciphertextAndTag.dropLast(tagLength),
            tag: parsed.ciphertextAndTag.suffix(tagLength))
        do {
            return try AES.GCM.open(box, using: SymmetricKey(data: keyBytes), authenticating: aad)
        } catch {
            throw LockError.authenticationFailed
        }
    }

    /// Re-wraps the data key of a locked file to another key pair (`newKey`) without touching the ciphertext.
    /// Used when migrating files from a retired pair to the primary pair, and to move a classical file to a hybrid pair.
    /// `key` must be the pair the file is encrypted for. Moving a hybrid file to a classical pair is refused
    /// (``LockError/downgradeRefused``).
    public static func rewrap(
        _ data: Data, with key: UnlockedKey, to newKey: LockPublicKey
    ) throws -> Data {
        try lockGuard { try rewrapUnguarded(data, with: key, to: newKey) }
    }

    private static func rewrapUnguarded(_ data: Data, with key: UnlockedKey, to newKey: LockPublicKey) throws -> Data {
        let parsed = try parse(data)
        if parsed.suite == .hybrid && newKey.suite == .classical { throw LockError.downgradeRefused }
        try parsed.suite.requireSupport()
        try newKey.suite.requireSupport()
        guard parsed.kid == key.kid else { throw LockError.keyMismatch(expected: parsed.kid, supplied: key.kid) }
        let aad = contentAAD(nonceText: parsed.nonceText)
        var keyBytes = try key.unwrap(parsed, aad: aad)
        defer { LockBytes.wipe(&keyBytes) }
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: parsed.nonce),
            ciphertext: parsed.ciphertextAndTag.dropLast(tagLength),
            tag: parsed.ciphertextAndTag.suffix(tagLength))
        // Verify the content before re-wrapping, so a corrupted file is never silently "migrated".
        do {
            _ = try AES.GCM.open(box, using: SymmetricKey(data: keyBytes), authenticating: aad)
        } catch {
            throw LockError.authenticationFailed
        }
        let encKey = try wrap(keyBytes, to: newKey, aad: aad)
        return assemble(
            kid: newKey.kid, suite: newKey.suite, encKey: encKey, nonceText: parsed.nonceText,
            body: parsed.ciphertextAndTag)
    }

    // MARK: Internals

    static func contentAAD(nonceText: String) -> Data {
        Data("\(headerLine)\n\(contentAlgorithm)\n\(nonceText)".utf8)
    }

    /// HPKE `info`: binds the version, the suite (`wrap` value) and the key ID, so none of them can be swapped in a file.
    static func hpkeInfo(kid: String, suite: LockKeySuite = .classical) -> Data {
        Data("\(headerLine)\n\(suite.wrapAlgorithm)\n\(kid)".utf8)
    }

    private static func wrap(_ keyBytes: Data, to key: LockPublicKey, aad: Data) throws -> Data {
        try LockKeyWrap.seal(keyBytes, to: key, info: hpkeInfo(kid: key.kid, suite: key.suite), aad: aad)
    }

    private static func assemble(
        kid: String, suite: LockKeySuite, encKey: Data, nonceText: String, body: Data
    ) -> Data {
        let metadata = canonicalMetadata(
            kid: kid, wrap: suite.wrapAlgorithm, encKey: encKey.base64EncodedString(), nonce: nonceText)
        return Data("\(headerLine)\n\(metadata)\n\(body.base64EncodedString())\n".utf8)
    }

    static func canonicalMetadata(
        kid: String, wrap: String = LockKeySuite.classical.wrapAlgorithm, encKey: String, nonce: String
    ) -> String {
        // Values are Base64, a validated key ID or a known algorithm name, so no JSON escaping is ever needed.
        "{\"alg\":\"\(contentAlgorithm)\",\"kid\":\"\(kid)\",\"wrap\":\"\(wrap)\",\"encKey\":\"\(encKey)\",\"nonce\":\"\(nonce)\"}"
    }

    static func parse(_ data: Data) throws -> Parsed {
        let lines = try splitLines(data)
        let meta = try parseMetadata(Data(lines[1]))
        guard let bodyText = String(data: Data(lines[2]), encoding: .utf8) else {
            throw LockError.malformedFile("content")
        }
        let body = try LockBytes.decodeBase64(bodyText)
        guard body.count >= tagLength else { throw LockError.truncated }
        return Parsed(
            kid: meta.kid, suite: meta.suite, encKey: meta.encKey, nonce: meta.nonce, nonceText: meta.nonceText,
            ciphertextAndTag: body)
    }

    /// Checks the magic and the version line and returns exactly three lines.
    private static func splitLines(_ data: Data) throws -> [Data.SubSequence] {
        let magicBytes = Data(magic.utf8)
        let headerBytes = Data(headerLine.utf8)
        if data.count < magicBytes.count {
            throw !data.isEmpty && magicBytes.starts(with: data) ? LockError.truncated : LockError.notALockedFile
        }
        guard data.starts(with: magicBytes) else { throw LockError.notALockedFile }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        let first = lines[0]
        guard first == headerBytes else {
            if lines.count == 1, headerBytes.starts(with: first) { throw LockError.truncated }
            let text = String(bytes: first.prefix(32), encoding: .utf8) ?? ""
            if text.hasPrefix("\(magic) ") {
                throw LockError.unsupportedVersion(String(text.dropFirst(magic.count + 1)))
            }
            throw LockError.notALockedFile
        }
        guard lines.count >= 3 else { throw LockError.truncated }
        // Exactly three lines, optionally followed by a final newline.
        guard lines.count == 3 || (lines.count == 4 && lines[3].isEmpty) else {
            throw LockError.malformedFile("unexpected data after the content")
        }
        return lines
    }

    /// Parses the metadata line; `ciphertextAndTag` of the result is empty (filled in by ``parse(_:)``).
    private static func parseMetadata(_ line: Data) throws -> Parsed {
        guard line.count <= maximumMetadataBytes else { throw LockError.malformedFile("metadata too large") }
        // swift-foundation's JSONDecoder traps on invalid UTF-8 (seen on Linux); the canonical form is ASCII anyway.
        guard line.allSatisfy({ $0 < 0x80 }) else { throw LockError.malformedFile("metadata is not ASCII") }
        guard let fields = try? JSONDecoder().decode([String: String].self, from: line),
            Set(fields.keys) == ["alg", "kid", "wrap", "encKey", "nonce"],
            let alg = fields["alg"], let kid = fields["kid"], let wrap = fields["wrap"],
            let encKeyText = fields["encKey"], let nonceText = fields["nonce"]
        else { throw LockError.malformedFile("metadata") }
        guard alg == contentAlgorithm else { throw LockError.unsupportedAlgorithm(String(alg.prefix(32))) }
        guard let suite = LockKeySuite(wrapAlgorithm: wrap) else {
            throw LockError.unsupportedAlgorithm(String(wrap.prefix(32)))
        }
        guard LockBytes.isValidKeyID(kid) else { throw LockError.invalidKeyID }
        // Canonical form only: the line must be byte-identical to what we would write.
        guard line == Data(canonicalMetadata(kid: kid, wrap: wrap, encKey: encKeyText, nonce: nonceText).utf8) else {
            throw LockError.malformedFile("metadata is not canonical")
        }
        let encKey = try LockBytes.decodeBase64(encKeyText)
        let nonce = try LockBytes.decodeBase64(nonceText)
        guard encKey.count == suite.wrappedKeyLength, nonce.count == 12 else {
            throw LockError.malformedFile("field length")
        }
        return Parsed(
            kid: kid, suite: suite, encKey: encKey, nonce: nonce, nonceText: nonceText, ciphertextAndTag: Data())
    }
}
