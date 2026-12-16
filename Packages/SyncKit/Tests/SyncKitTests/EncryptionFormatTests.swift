import Foundation
import LockKit
import Testing

@testable import SyncKit

/// The format of `docs/adr/0007-sifrovani-vaultu.md` in fixed inputs and outputs. The expected values come from an
/// independent implementation (Python `cryptography`), so a change of the format, by accident or by a library,
/// fails here. Do not update them without a new format version.
@Suite struct EncryptionFormatTests {
    private let key = fixedVaultKey

    @Test func fileVector() throws {
        let salt = Data(0x20..<0x40)
        let sealed = try VaultCrypto.encryptFile(
            Data("Hello, vault\n".utf8), path: "Notes/a.md", key: key, salt: salt)
        let expected = hexData(
            "4e36324501202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f"
                + "75cd45593adc36da5a81e0296340dfb12e379c29ca256af038c18ac0b3")
        #expect(sealed == expected)
        #expect(sealed.count == 13 + VaultCrypto.fileOverhead)
        let opened = try VaultCrypto.decryptFile(expected, path: "Notes/a.md", key: key)
        #expect(opened == Data("Hello, vault\n".utf8))
    }

    @Test func nameVectors() throws {
        let notes = try VaultCrypto.encryptComponent("Notes", parent: "", key: key)
        #expect(notes == "b2Oe4FJ0gF8xPofp_b2DuqzJieTC")
        let file = try VaultCrypto.encryptComponent("a.md", parent: "Notes", key: key)
        #expect(file == "cLC9WgTbmLLOeXp_mIxKVNfdO28")
        let accented = try VaultCrypto.encryptComponent("Příliš žluťoučký.md", parent: "Složka", key: key)
        #expect(accented == "U26hLZPVCC6JMz8375V6NJ-5GBCm3adv5Y19ZjzdVXV95K4wNXKxys5b")
        let path = try VaultCrypto.encryptPath("Notes/a.md", key: key)
        #expect(path == "\(notes)/\(file)")
        let plain = try VaultCrypto.decryptPath(path, key: key)
        #expect(plain == "Notes/a.md")
    }

    @Test func headerVector() throws {
        let recovery = try RecoveryKey(entropy: Data(0xA0..<0xC0))
        let header = try VaultHeader.make(
            key: key, vaultID: Base64URL.encode(Data(0x60..<0x70)), password: testPassword,
            kdf: fastEncryption.passwordKDF(salt: Data(0x40..<0x50)), passwordNonce: Data(0x50..<0x5C),
            recovery: (recovery, Data(0x70..<0x7C)), policy: fastEncryption.policy)
        #expect(header.vaultID == "YGFiY2RlZmdoaWprbG1ubw")
        #expect(header.keyCheck.base64EncodedString() == "wAQNhawKiknTF5gMhGeKnrnwCNQhg4ICeEPB/tFXTPI=")
        #expect(
            header.passwordWrap.sealed.base64EncodedString()
                == "D9VKeOIrVrnxaqCaRv1hbzrQHYlgPb6VJapuepZsQhZeSP8Suf+EbLjop9tFmRvo")
        #expect(
            header.recoveryWrap?.sealed.base64EncodedString()
                == "8kdxdeHxyeSxCDhUy4sqZjlhFOiePJEicFH4h9/3Vh05vHsfbN23iZBwua3Si87i")
        #expect(header.kdf.salt.base64EncodedString() == "QEFCQ0RFRkdISUpLTE1OTw==")
        #expect(header.kdf.alg == "Argon2id" && header.kdf.memoryKiB == 64 && header.kdf.parallelism == 1)

        // The file on the server parses back and opens with the password and with the recovery key.
        let encoded = try header.encoded()
        #expect(String(bytes: encoded, encoding: .utf8) == Self.goldenHeader)
        let parsed = try VaultHeader.parse(encoded)
        #expect(parsed == header)
        let byPassword = try parsed.unlock(password: testPassword, policy: fastEncryption.policy)
        #expect(byPassword.exportedBytes() == key.exportedBytes())
        let byRecovery = try parsed.unlock(recoveryKey: recovery)
        #expect(byRecovery.exportedBytes() == key.exportedBytes())
    }

    @Test func passwordIsNormalizedToNFC() throws {
        let nfd = testPassword.decomposedStringWithCanonicalMapping
        #expect(Array(nfd.unicodeScalars) != Array(testPassword.unicodeScalars))  // `==` on String is canonical
        let header = try VaultHeader.make(
            key: key, vaultID: Base64URL.encode(Data(0x60..<0x70)), password: testPassword,
            kdf: fastEncryption.passwordKDF(salt: Data(0x40..<0x50)), passwordNonce: Data(0x50..<0x5C), recovery: nil,
            policy: fastEncryption.policy)
        let opened = try header.unlock(password: nfd, policy: fastEncryption.policy)
        #expect(opened.exportedBytes() == key.exportedBytes())
    }

    @Test func headerOpensOnlyWithTheArgon2idCostsItWasWrittenWith() throws {
        // The golden header comes from `vectors.py` (the Argon2id tag from OpenSSL); here the binding of the costs.
        let header = try VaultHeader.parse(Data(Self.goldenHeader.utf8))
        _ = try header.unlock(password: testPassword, policy: fastEncryption.policy)
        let edits: [(inout VaultHeader) -> Void] = [
            { $0.kdf.iterations = 3 }, { $0.kdf.memoryKiB = 72 }, { $0.kdf.parallelism = 2 },
        ]
        for edit in edits {
            var edited = header
            edit(&edited)
            #expect(throws: VaultEncryptionError.wrongPassword) {
                _ = try edited.unlock(password: testPassword, policy: fastEncryption.policy)
            }
        }
    }

    // MARK: Properties of the format

    @Test func contentIsRandomizedAndNamesAreDeterministic() throws {
        let data = Data("same".utf8)
        let first = try VaultCrypto.encryptFile(data, path: "a.md", key: key, salt: Data(repeating: 1, count: 32))
        let second = try VaultCrypto.encryptFile(data, path: "a.md", key: key, salt: Data(repeating: 2, count: 32))
        #expect(first != second)
        let again = try VaultCrypto.encryptPath("a/b.md", key: key)
        let once = try VaultCrypto.encryptPath("a/b.md", key: key)
        #expect(again == once)
        // The same name in two folders is two different tokens: the server cannot tell they are equal.
        let inA = try VaultCrypto.encryptComponent("note.md", parent: "A", key: key)
        let inB = try VaultCrypto.encryptComponent("note.md", parent: "B", key: key)
        #expect(inA != inB)
    }

    @Test func fileDoesNotOpenAtAnotherPathOrWhenChanged() throws {
        let sealed = try VaultCrypto.encryptFile(
            Data("secret".utf8), path: "a.md", key: key, salt: Data(repeating: 7, count: 32))
        #expect(throws: VaultEncryptionError.corrupted(path: "b.md")) {
            try VaultCrypto.decryptFile(sealed, path: "b.md", key: key)
        }
        for index in [0, 4, 5, 20, 36, sealed.count - 1] {  // magic, version, salt, content, tag
            var changed = sealed
            changed[index] ^= 0x01
            #expect(throws: VaultEncryptionError.self) { try VaultCrypto.decryptFile(changed, path: "a.md", key: key) }
        }
        for length in [0, 4, 5, 36, 52, sealed.count - 1] {  // truncated at every kind of boundary
            let cut = sealed.prefix(length)
            #expect(throws: VaultEncryptionError.corrupted(path: "a.md")) {
                try VaultCrypto.decryptFile(Data(cut), path: "a.md", key: key)
            }
        }
        let other = try VaultKey(rawBytes: Data(repeating: 9, count: 32))
        #expect(throws: VaultEncryptionError.corrupted(path: "a.md")) {
            try VaultCrypto.decryptFile(sealed, path: "a.md", key: other)
        }
        var newer = sealed
        newer[4] = 2
        #expect(throws: VaultEncryptionError.unsupportedVersion(2)) {
            try VaultCrypto.decryptFile(newer, path: "a.md", key: key)
        }
    }

    @Test func emptyFileRoundTrips() throws {
        let sealed = try VaultCrypto.encryptFile(
            Data(), path: "empty.md", key: key, salt: Data(repeating: 3, count: 32))
        #expect(sealed.count == VaultCrypto.fileOverhead)
        let opened = try VaultCrypto.decryptFile(sealed, path: "empty.md", key: key)
        #expect(opened.isEmpty)
        #expect(VaultCrypto.plainSize(ofEncrypted: Int64(sealed.count)) == 0)
        #expect(VaultCrypto.plainSize(ofEncrypted: 10) == nil)
    }

    @Test func nameBoundToItsFolderAndLimited() throws {
        let token = try VaultCrypto.encryptComponent("x.md", parent: "A", key: key)
        #expect(throws: VaultEncryptionError.invalidPath) {
            try VaultCrypto.decryptComponent(token, parent: "B", key: key)
        }
        #expect(throws: VaultEncryptionError.invalidPath) {
            try VaultCrypto.decryptComponent(token + "A", parent: "A", key: key)
        }
        #expect(throws: VaultEncryptionError.invalidPath) {
            try VaultCrypto.decryptComponent("n62-vault.json", parent: "", key: key)
        }
        let longest = String(repeating: "a", count: SyncEncryptionLimits.maximumNameBytes)
        let encrypted = try VaultCrypto.encryptComponent(longest, parent: "", key: key)
        #expect(encrypted.utf8.count <= 255)
        #expect(throws: VaultEncryptionError.self) {
            try VaultCrypto.encryptComponent(longest + "a", parent: "", key: key)
        }
        #expect(throws: VaultEncryptionError.invalidPath) { try VaultCrypto.encryptPath("a//b", key: key) }
        // A character of two bytes: the limit is in bytes.
        let wide = String(repeating: "ž", count: 88)  // 176 bytes
        #expect(throws: VaultEncryptionError.self) { try VaultCrypto.encryptComponent(wide, parent: "", key: key) }
    }

    @Test func descriptionsNeverShowKeys() throws {
        #expect("\(key)" == "VaultKey(redacted)")
        #expect(String(reflecting: key) == "VaultKey(redacted)")
        let hex = key.exportedBytes().map { String(format: "%02x", $0) }.joined()
        let messages = [
            VaultEncryptionError.wrongPassword, .corrupted(path: "a.md"), .keyDoesNotMatch, .invalidHeader("x"),
        ].map(\.description)
        for message in messages { #expect(!message.contains(hex)) }
    }

    @Test func tokenChangedAnywhereDoesNotOpen() throws {
        let token = try VaultCrypto.encryptComponent("Notes", parent: "", key: key)
        let bytes = try #require(Base64URL.decode(token))
        for index in bytes.indices {
            var changed = bytes
            changed[index] ^= 0x01
            #expect(throws: VaultEncryptionError.invalidPath) {
                try VaultCrypto.decryptComponent(Base64URL.encode(changed), parent: "", key: key)
            }
        }
        let upper = token.uppercased()
        #expect(throws: VaultEncryptionError.invalidPath) {
            try VaultCrypto.decryptComponent(upper, parent: "", key: key)
        }
    }

    @Test func pathNotInNFCIsRefused() throws {
        let decomposed = "Cafe\u{0301}.md"
        #expect(throws: VaultEncryptionError.invalidPath) { try VaultCrypto.encryptPath(decomposed, key: key) }
    }

    static let goldenHeader = """
        {
          "cipher" : "AES-256-GCM",
          "format" : "note62-vault",
          "kdf" : {
            "alg" : "Argon2id",
            "iterations" : 2,
            "memoryKiB" : 64,
            "parallelism" : 1,
            "salt" : "QEFCQ0RFRkdISUpLTE1OTw=="
          },
          "keyCheck" : "wAQNhawKiknTF5gMhGeKnrnwCNQhg4ICeEPB/tFXTPI=",
          "passwordWrap" : {
            "nonce" : "UFFSU1RVVldYWVpb",
            "sealed" : "D9VKeOIrVrnxaqCaRv1hbzrQHYlgPb6VJapuepZsQhZeSP8Suf+EbLjop9tFmRvo"
          },
          "recoveryWrap" : {
            "nonce" : "cHFyc3R1dnd4eXp7",
            "sealed" : "8kdxdeHxyeSxCDhUy4sqZjlhFOiePJEicFH4h9/3Vh05vHsfbN23iZBwua3Si87i"
          },
          "vaultID" : "YGFiY2RlZmdoaWprbG1ubw",
          "version" : 1
        }
        """

    @Test func longestNameFitsIntoTheTokenLimitAndOneMoreDoesNot() throws {
        let limit = SyncEncryptionLimits.maximumNameBytes
        let token = try VaultCrypto.encryptComponent(String(repeating: "a", count: limit), parent: "", key: key)
        #expect(token.utf8.count == 255)
        #expect(throws: VaultEncryptionError.self) {
            try VaultCrypto.encryptComponent(String(repeating: "a", count: limit + 1), parent: "", key: key)
        }
    }

    @Test func decryptedNameThatIsNotAUsableComponentIsRefused() throws {
        for name in [".", "..", "a/b", "a\u{0}b"] {
            let sealed = try NameSIV.seal(Data(name.utf8), key: key.nameKeyBytes, aad: Data("N62N 1\n".utf8))
            let token = Base64URL.encode(sealed)
            #expect(throws: VaultEncryptionError.invalidPath) {
                try VaultCrypto.decryptComponent(token, parent: "", key: key)
            }
            #expect(throws: VaultEncryptionError.invalidPath) {
                try VaultCrypto.encryptComponent(name, parent: "", key: key)
            }
        }
    }
}
