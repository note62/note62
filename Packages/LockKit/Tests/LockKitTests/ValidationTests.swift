import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// Inputs that come from outside (synced files, Keychain cache) must never reach a trap or an invalid in-memory object.
@Suite struct ValidationTests {
    private func decodeKeyFile(editing edit: (inout [String: Any]) -> Void) throws -> Data {
        let created = try Fixtures.newKey()
        let data = try LockKeyStorage.encode(created.file)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    @Test func decodedKeyFileWithInvalidKidIsRejected() throws {
        for kid in ["../x", "", "a/b", "ä", String(repeating: "a", count: 65)] {
            let data = try decodeKeyFile { $0["kid"] = kid }
            #expect(throws: LockError.self) { _ = try decoder().decode(LockKeyFile.self, from: data) }
        }
    }

    @Test func decodedKeyFileWithBadPublicKeyVersionOrSuccessorIsRejected() throws {
        let shortKey = try decodeKeyFile { $0["publicKey"] = Data([1, 2, 3]).base64EncodedString() }
        #expect(throws: LockError.self) { _ = try decoder().decode(LockKeyFile.self, from: shortKey) }
        let version = try decodeKeyFile { $0["version"] = 99 }
        #expect(throws: LockError.self) { _ = try decoder().decode(LockKeyFile.self, from: version) }
        let successor = try decodeKeyFile {
            $0["retired"] = ["at": "2026-01-01T00:00:00Z", "successor": "../x", "sealedPrivateKey": "AAAA"]
        }
        #expect(throws: LockError.self) { _ = try decoder().decode(LockKeyFile.self, from: successor) }
    }

    @Test func validDecodedKeyFileStillWorks() throws {
        let created = try Fixtures.newKey()
        let data = try LockKeyStorage.encode(created.file)
        #expect(try decoder().decode(LockKeyFile.self, from: data) == created.file)
    }

    @Test func decodedIndexIsValidated() throws {
        let bad = Data(#"{"version":1,"primaryKid":"../x"}"#.utf8)
        #expect(throws: LockError.self) { _ = try JSONDecoder().decode(LockedIndex.self, from: bad) }
        let version = Data(#"{"version":7,"primaryKid":"abc"}"#.utf8)
        #expect(throws: LockError.self) { _ = try JSONDecoder().decode(LockedIndex.self, from: version) }
        let good = Data(#"{"version":1,"primaryKid":"abc"}"#.utf8)
        #expect(try JSONDecoder().decode(LockedIndex.self, from: good).primaryKid == "abc")
    }

    @Test func cachedKeyIsRestoredOnlyAgainstAValidKeyFile() throws {
        let created = try Fixtures.newKey()
        let invalid = LockKeyFile(
            version: 1, kid: "../x", createdAt: created.file.createdAt, publicKey: created.file.publicKey,
            passwordWrap: nil, recoveryWrap: nil, retired: nil)
        #expect(throws: LockError.invalidKeyID) {
            _ = try UnlockedKey(kid: "../x", rawPrivateKey: created.unlocked.rawPrivateKey, matching: invalid)
        }
        #expect(throws: LockError.invalidKeyID) {
            _ = try UnlockedKey(kid: "../x", rawPrivateKey: created.unlocked.rawPrivateKey)
        }
    }

    @Test func sessionKeepsDerivedListsConsistent() throws {
        let primary = try Fixtures.newKey(password: "A")
        let other = try Fixtures.newKey(password: "B")
        let waiting = try Fixtures.newKey(password: "C")
        // `waiting` was retired into `other`, so it opens only after `other` is added.
        let retired = try waiting.file.retiring(using: waiting.unlocked, successor: other.unlocked.publicKey)
        let session = LockSession(primary: primary.unlocked, keyFiles: [primary.file, other.file, retired])
        #expect(session.unavailableKids == [other.file.kid, waiting.file.kid].sorted())
        #expect(session.knownKids == [primary.file.kid])

        let after = session.adding(other.unlocked)
        #expect(after.unavailableKids.isEmpty)
        #expect(after.knownKids == [primary.file.kid, other.file.kid, waiting.file.kid])
        #expect(after.primary.kid == primary.file.kid && after.encryptionKey.kid == primary.file.kid)
        // The original value is unchanged, and re-adding or adding the primary changes nothing.
        #expect(session.knownKids == [primary.file.kid])
        #expect(after.adding(other.unlocked).knownKids == after.knownKids)
        #expect(after.adding(primary.unlocked).unavailableKids.isEmpty)
        // Every known and unavailable kid is disjoint and together they cover all files.
        let all = Set(after.knownKids).union(after.unavailableKids)
        #expect(all == [primary.file.kid, other.file.kid, waiting.file.kid])
    }

    @Test func sessionCannotReplacePrimaryWithAnotherKeyOfTheSameKid() throws {
        let one = try Fixtures.newKey()
        let session = LockSession(primary: one.unlocked, keyFiles: [one.file])
        let impostor = try UnlockedKey(kid: one.file.kid, rawPrivateKey: Data(repeating: 9, count: 32))
        let locked = try LockedFile.encrypt(Data("x".utf8), to: one.unlocked.publicKey)
        #expect(try session.adding(impostor).decrypt(locked) == Data("x".utf8))
    }
}
