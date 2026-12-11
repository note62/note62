import Foundation
import Testing

@_spi(Testing) @testable import LockKit

@Suite struct ContainerTests {
    let created: LockKeyFile.Created

    init() throws {
        created = try Fixtures.newKey()
    }

    var publicKey: LockPublicKey { created.unlocked.publicKey }

    private func metadata(of locked: Data) throws -> [String: String] {
        try #require(try JSONSerialization.jsonObject(with: lines(of: locked)[1]) as? [String: String])
    }

    // MARK: Round trip

    @Test func noteRoundTrip() throws {
        let note = Data("---\ntitle: Tajné\n---\nHeslo k Wi-Fi: žluťoučký kůň\n".utf8)
        let locked = try LockedFile.encrypt(note, to: publicKey)
        #expect(try created.unlocked.decrypt(locked) == note)
        #expect(locked.range(of: Data("Wi-Fi".utf8)) == nil)
    }

    @Test func binaryAttachmentRoundTrip() throws {
        let bytes = Data((0..<4096).map { UInt8($0 % 256) })
        let locked = try LockedFile.encrypt(bytes, to: publicKey)
        #expect(try created.unlocked.decrypt(locked) == bytes)
    }

    @Test func emptyFileRoundTrip() throws {
        let locked = try LockedFile.encrypt(Data(), to: publicKey)
        #expect(try created.unlocked.decrypt(locked) == Data())
    }

    @Test func largeFileRoundTrip() throws {
        let big = Data((0..<(8 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 8)) })
        let locked = try LockedFile.encrypt(big, to: publicKey)
        #expect(try created.unlocked.decrypt(locked) == big)
    }

    @Test func layoutFollowsTheDesign() throws {
        let locked = try LockedFile.encrypt(Data("x".utf8), to: publicKey)
        let parts = lines(of: locked)
        #expect(parts.count == 4 && parts[3].isEmpty)
        #expect(text(parts[0]) == "N62LOCK 1")
        let meta = try metadata(of: locked)
        #expect(Set(meta.keys) == ["alg", "kid", "wrap", "encKey", "nonce"])
        #expect(meta["alg"] == "AES-256-GCM" && meta["wrap"] == "HPKE-X25519" && meta["kid"] == created.file.kid)
        #expect(try LockedFile.keyID(of: locked) == created.file.kid)
        #expect(LockedFile.looksLocked(locked))
    }

    @Test func nonceAndWrappedKeyNeverRepeat() throws {
        var nonces = Set<String>()
        var wrapped = Set<String>()
        for _ in 0..<300 {
            let meta = try metadata(of: try LockedFile.encrypt(Data(), to: publicKey))
            nonces.insert(try #require(meta["nonce"]))
            wrapped.insert(try #require(meta["encKey"]))
        }
        #expect(nonces.count == 300 && wrapped.count == 300)
    }

    @Test func brokenRandomSourceIsAnError() {
        #expect(throws: LockError.randomSourceFailure) {
            _ = try LockedFile.encrypt(Data("x".utf8), to: publicKey, random: BrokenRandom())
        }
    }

    // MARK: Wrong key / tampering

    @Test func otherKeyPairCannotDecrypt() throws {
        let other = try Fixtures.newKey()
        let locked = try LockedFile.encrypt(Data("x".utf8), to: publicKey)
        #expect(throws: LockError.keyMismatch(expected: created.file.kid, supplied: other.file.kid)) {
            _ = try other.unlocked.decrypt(locked)
        }
    }

    @Test func everyByteOfHeaderAndMetadataIsAuthenticated() throws {
        let locked = try LockedFile.encrypt(Data("tajne".utf8), to: publicKey)
        let parts = lines(of: locked)
        let headerAndMetadataLength = parts[0].count + 1 + parts[1].count + 1
        for index in 0..<headerAndMetadataLength {
            for mask: UInt8 in [0x01, 0x20, 0xFF] {
                var copy = locked
                copy[index] ^= mask
                expectLockError(try created.unlocked.decrypt(copy))
            }
        }
    }

    @Test func everyByteOfContentIsAuthenticated() throws {
        let locked = try LockedFile.encrypt(Data("tajne".utf8), to: publicKey)
        let parts = lines(of: locked)
        let start = parts[0].count + 1 + parts[1].count + 1
        for index in start..<(start + parts[2].count) {
            var copy = locked
            copy[index] ^= 0x01
            expectLockError(try created.unlocked.decrypt(copy))
        }
    }

    @Test func everyTruncationIsATypedError() throws {
        let locked = try LockedFile.encrypt(Data("tajne".utf8), to: publicKey)
        // Dropping only the final newline leaves a valid file; every shorter prefix must fail.
        for length in 0..<(locked.count - 1) {
            expectLockError(try created.unlocked.decrypt(Data(locked.prefix(length))))
        }
        #expect(try created.unlocked.decrypt(Data(locked.dropLast())) == Data("tajne".utf8))
    }

    @Test func trailingDataAndGarbageAreRejected() throws {
        let locked = try LockedFile.encrypt(Data("tajne".utf8), to: publicKey)
        expectLockError(try created.unlocked.decrypt(locked + Data("extra\n".utf8)))
        expectLockError(try created.unlocked.decrypt(locked + Data("\n".utf8)))
        expectLockError(try created.unlocked.decrypt(Data("hello".utf8)))
        expectLockError(try created.unlocked.decrypt(Data()))
        expectLockError(try created.unlocked.decrypt(Data(repeating: 0xFF, count: 5000)))
    }

    @Test func crlfAndWhitespaceVariantsAreRejected() throws {
        let locked = try LockedFile.encrypt(Data("tajne".utf8), to: publicKey)
        let text = text(locked)
        expectLockError(try created.unlocked.decrypt(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8)))
        expectLockError(try created.unlocked.decrypt(Data(text.replacingOccurrences(of: ",\"", with: ", \"").utf8)))
    }

    @Test func versionAndMagicAreChecked() throws {
        let locked = try LockedFile.encrypt(Data("x".utf8), to: publicKey)
        let text = text(locked).replacingOccurrences(of: "N62LOCK 1", with: "N62LOCK 2")
        #expect(throws: LockError.unsupportedVersion("2")) { _ = try created.unlocked.decrypt(Data(text.utf8)) }
        #expect(throws: LockError.notALockedFile) { _ = try created.unlocked.decrypt(Data("# poznámka\n".utf8)) }
        #expect(throws: LockError.notALockedFile) { _ = try created.unlocked.decrypt(Data()) }
    }

    @Test func swappingWrappedKeyOrNonceBetweenFilesFails() throws {
        let a = try LockedFile.encrypt(Data("aaa".utf8), to: publicKey)
        let b = try LockedFile.encrypt(Data("bbb".utf8), to: publicKey)
        let (metaA, metaB) = (try metadata(of: a), try metadata(of: b))
        for field in ["encKey", "nonce"] {
            let swapped = LockedFile.canonicalMetadata(
                kid: created.file.kid,
                encKey: (field == "encKey" ? metaB : metaA)["encKey"] ?? "",
                nonce: (field == "nonce" ? metaB : metaA)["nonce"] ?? "")
            let parts = lines(of: a)
            let data = parts[0] + Data("\n".utf8) + Data(swapped.utf8) + Data("\n".utf8) + parts[2] + Data("\n".utf8)
            #expect(throws: LockError.authenticationFailed) { _ = try created.unlocked.decrypt(data) }
        }
    }

    @Test func oversizedMetadataIsRejectedWithoutWork() {
        let huge = String(repeating: "A", count: 100_000)
        let data = Data("N62LOCK 1\n{\"alg\":\"\(huge)\"}\nAAAA\n".utf8)
        #expect(throws: LockError.malformedFile("metadata too large")) { _ = try LockedFile.keyID(of: data) }
    }

    @Test func unknownMetadataFieldsAndAlgorithmsAreRejected() throws {
        let locked = try LockedFile.encrypt(Data("x".utf8), to: publicKey)
        let text = text(locked)
        let injected = text.replacingOccurrences(of: "{\"alg\"", with: "{\"extra\":\"1\",\"alg\"")
        expectLockError(try created.unlocked.decrypt(Data(injected.utf8)))
        let other = text.replacingOccurrences(of: "AES-256-GCM", with: "AES-128-GCM")
        #expect(throws: LockError.unsupportedAlgorithm("AES-128-GCM")) {
            _ = try created.unlocked.decrypt(Data(other.utf8))
        }
    }

    @Test func pathTraversalKeyIDIsRejected() throws {
        #expect(throws: LockError.invalidKeyID) {
            _ = try LockPublicKey(kid: "../evil", rawRepresentation: created.file.publicKey)
        }
        let locked = try LockedFile.encrypt(Data("x".utf8), to: publicKey)
        let text = text(locked).replacingOccurrences(of: created.file.kid, with: "../../x")
        #expect(throws: LockError.invalidKeyID) { _ = try LockedFile.keyID(of: Data(text.utf8)) }
    }
}
