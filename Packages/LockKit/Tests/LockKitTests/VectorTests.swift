import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// Known-answer tests. Every value below was also computed (or, for the HPKE wrap, opened) by an independent implementation
/// (Python `hashlib` / `cryptography`, HPKE written from RFC 9180); see `Packages/LockKit/README.md`.
@Suite struct VectorTests {
    static let kid = "n62-test-vector"
    /// X25519 private key 0x01 ... 0x20 (test only).
    static let privateKey = Data((1...32).map { UInt8($0) })
    static let publicKeyBase64 = "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw="
    static let plaintext = Data("Note62 test vector\n".utf8)

    // A complete locked file produced by LockKit (the HPKE ephemeral key is random, so the file is stored, not regenerated).
    // swiftlint:disable line_length
    static let lockedFile = """
        N62LOCK 1
        {"alg":"AES-256-GCM","kid":"n62-test-vector","wrap":"HPKE-X25519","encKey":"q+2dHa3MHzHi5vA2fECkaUtk95k/ZTIFBolAnDOCKSDUFZ/WB+F4QjsiPGcfRfbXYzJUuodc3NIuhfDF/S0/eB5EP1ygdOLeV4B5NyqZuNk=","nonce":"oKGio6Slpqeoqaqr"}
        qHcISHP5IssHFvPzcR+jqh/eU5s/xC+X07McawI9oVtZlVM=
        """
    // swiftlint:enable line_length

    static var identity: LockKeyFile.Identity {
        LockKeyFile.Identity(kid: kid, publicKey: Data(base64Encoded: publicKeyBase64) ?? Data())
    }

    @Test func publicKeyOfTheFixedPrivateKey() throws {
        let key = try UnlockedKey(kid: Self.kid, rawPrivateKey: Self.privateKey)
        #expect(key.publicKey.rawRepresentation.base64EncodedString() == Self.publicKeyBase64)
    }

    @Test func storedVectorFileDecryptsToTheKnownPlaintext() throws {
        let key = try UnlockedKey(kid: Self.kid, rawPrivateKey: Self.privateKey)
        let data = Data((Self.lockedFile + "\n").utf8)
        #expect(try LockedFile.keyID(of: data) == Self.kid)
        #expect(try key.decrypt(data) == Self.plaintext)
    }

    @Test func contentLayerWithFixedKeyAndNonce() throws {
        // data key 00 01 ... 1f, nonce a0 ... ab
        let random = ScriptedRandom([(0..<32).map { UInt8($0) }, (0..<12).map { UInt8(0xA0 + $0) }])
        let key = try UnlockedKey(kid: Self.kid, rawPrivateKey: Self.privateKey)
        let locked = try LockedFile.encrypt(Self.plaintext, to: key.publicKey, random: random)
        let parts = lines(of: locked)
        #expect(text(parts[0]) == "N62LOCK 1")
        let meta = try #require(try JSONSerialization.jsonObject(with: parts[1]) as? [String: String])
        #expect(meta["nonce"] == "oKGio6Slpqeoqaqr")
        #expect(meta["kid"] == Self.kid)
        #expect(text(parts[2]) == "qHcISHP5IssHFvPzcR+jqh/eU5s/xC+X07McawI9oVtZlVM=")
        #expect(try key.decrypt(locked) == Self.plaintext)
    }

    @Test func passwordWrapWithFixedInputs() throws {
        let kdf = KDFParameters(iterations: 5, salt: Data((0x10..<0x20).map { UInt8($0) }))
        let nonce = (0..<12).map { UInt8(0xB0 + $0) }
        let wrap = try LockKeyFile.makePasswordWrap(
            secret: Self.privateKey, identity: Self.identity,
            key: kdf.deriveKey(password: "pw", policy: Fixtures.policy),
            kdf: kdf, random: ScriptedRandom([nonce]))
        #expect(wrap.wrap.nonce == Data(nonce))
        #expect(
            wrap.wrap.ciphertext.base64EncodedString()
                == "3DkQm16nuG3H8F9qypvcEB6fpc7uZJDbRENYu3gqYPvFMZAC8yNBIDfBNL/NXNAu")
        let derived = try kdf.deriveKey(password: "pw", policy: Fixtures.policy)
        #expect(
            derived.withUnsafeBytes { Data($0) }.hexString
                == "90b33197c17cc0a6f5b6555ecb65c88de2498fc3dadedf0c291ab0c6e8c9df82")
    }

    @Test func recoveryWrapWithFixedInputs() throws {
        let zeros = try RecoveryKey(entropy: Data(repeating: 0, count: 32))
        let nonce = (0..<12).map { UInt8(0xB0 + $0) }
        let wrap = try LockKeyFile.makeRecoveryWrap(
            secret: Self.privateKey, identity: Self.identity, key: zeros, random: ScriptedRandom([nonce]))
        #expect(
            wrap.ciphertext.base64EncodedString()
                == "Z+0xnWBhGcB6r48JA+LinknDQFCc7EG+wxJyEHeXphqWwkASf1XH29eUXVwAuR7M")
    }

    @Test func pbkdf2KnownAnswers() throws {
        // hashlib.pbkdf2_hmac("sha256", b"password", b"saltsaltsaltsalt", 1, 32)
        let short = KDFParameters(iterations: 1, salt: Data("saltsaltsaltsalt".utf8))
        let first = try short.deriveKey(password: "password", policy: Fixtures.policy).withUnsafeBytes { Data($0) }
        #expect(first.hexString == "b13d6697e99cd6d1745da097ee03e4be501341e76fe9161a788de3d4cd0be219")
        // hashlib.pbkdf2_hmac("sha256", b"correct horse battery staple", b"NaCl" * 4, 210000, 32), with the production policy
        let standard = KDFParameters(iterations: 210_000, salt: Data("NaClNaClNaClNaCl".utf8))
        let derived = try standard.deriveKey(password: "correct horse battery staple", policy: .standard)
        #expect(
            derived.withUnsafeBytes { Data($0) }.hexString
                == "4c8b361c0bb36f0f297dea21a741ec574d0f655415ae8c870d422645da91dcea")
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
