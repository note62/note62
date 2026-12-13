import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// Behavior that must hold on every device, with or without X-Wing: old files keep working, hybrid files are recognized, and
/// nothing about a version or suite swap, truncation or damage is ever accepted.
@Suite struct HybridCompatibilityTests {
    static var storedFile: Data { Data((HybridFixtures.lockedFile + "\n").utf8) }

    private func decodeKeyFile(_ json: Data) throws -> LockKeyFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LockKeyFile.self, from: json)
    }

    private func editedKeyFile(_ edit: (inout [String: Any]) -> Void) throws -> Data {
        let json = try JSONSerialization.jsonObject(with: Data(HybridFixtures.keyFileJSON.utf8))
        var object = try #require(json as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    // MARK: Suites

    @Test func suiteConstants() {
        #expect(LockKeySuite.classical.wrapAlgorithm == "HPKE-X25519")
        #expect(LockKeySuite.hybrid.wrapAlgorithm == "HPKE-XWING")
        #expect(LockKeySuite.classical.publicKeyLength == 32)
        #expect(LockKeySuite.hybrid.publicKeyLength == 1216)
        #expect(LockKeySuite.classical.wrappedKeyLength == 80)
        #expect(LockKeySuite.hybrid.wrappedKeyLength == 1168)
        #expect(LockKeySuite.classical.isSupportedHere)
        #expect(LockKeySuite(wrapAlgorithm: "HPKE-XWING") == .hybrid)
        #expect(LockKeySuite(wrapAlgorithm: "HPKE-X25519") == .classical)
        #expect(LockKeySuite(wrapAlgorithm: "HPKE-P256") == nil)
    }

    // MARK: Stored hybrid file

    @Test func storedHybridFileIsRecognizedOnEveryDevice() throws {
        let data = Self.storedFile
        #expect(LockedFile.looksLocked(data))
        let kid = try LockedFile.keyID(of: data)
        #expect(kid == HybridFixtures.kid)
        let suite = try LockedFile.suite(of: data)
        #expect(suite == .hybrid)
        let meta = try metadata(of: data)
        #expect(meta["wrap"] == "HPKE-XWING")
        #expect(meta["alg"] == "AES-256-GCM")
        let encKey = try wrappedKey(of: data)
        #expect(encKey.count == 1120 + 32 + 16)
    }

    @Test func classicalFilesStillReportTheClassicalSuite() throws {
        let created = try Fixtures.newKey()
        let locked = try LockedFile.encrypt(Data("old".utf8), to: created.unlocked.publicKey)
        let suite = try LockedFile.suite(of: locked)
        #expect(suite == .classical)
        let meta = try metadata(of: locked)
        #expect(meta["wrap"] == "HPKE-X25519")
        let plain = try created.unlocked.decrypt(locked)
        #expect(plain == Data("old".utf8))
    }

    @Test func classicalKeyFilesKeepTheOriginalFormat() throws {
        let created = try Fixtures.newKey()
        let data = try LockKeyStorage.encode(created.file)
        let json = try JSONSerialization.jsonObject(with: data)
        let object = try #require(json as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(object["suite"] == nil)
        #expect(created.file.suite == .classical)
    }

    // MARK: Structural damage and swaps (no decryption needed)

    @Test func everyTruncationInsideTheHeaderOrMetadataIsRejected() throws {
        let data = Self.storedFile
        let secondNewline = try #require(data.indices.filter { data[$0] == 0x0A }.dropFirst().first)
        // Up to and including the end of the metadata line: the content line is missing.
        for length in 0...(secondNewline + 1) {
            let cut = Data(data.prefix(length))
            expectLockError(try LockedFile.suite(of: cut))
        }
    }

    @Test func swappingTheWrapFieldBetweenSuitesIsRejected() throws {
        let hybridAsClassical = Self.text(Self.storedFile).replacingOccurrences(
            of: "\"wrap\":\"HPKE-XWING\"", with: "\"wrap\":\"HPKE-X25519\"")
        #expect(throws: LockError.malformedFile("field length")) {
            _ = try LockedFile.suite(of: Data(hybridAsClassical.utf8))
        }
        let created = try Fixtures.newKey()
        let classical = try LockedFile.encrypt(Data("x".utf8), to: created.unlocked.publicKey)
        let classicalAsHybrid = Self.text(classical).replacingOccurrences(
            of: "\"wrap\":\"HPKE-X25519\"", with: "\"wrap\":\"HPKE-XWING\"")
        #expect(throws: LockError.malformedFile("field length")) {
            _ = try LockedFile.suite(of: Data(classicalAsHybrid.utf8))
        }
    }

    @Test func unknownWrapAndUnknownContainerVersionAreTypedErrors() {
        let unknownWrap = Self.text(Self.storedFile).replacingOccurrences(of: "HPKE-XWING", with: "HPKE-XWING-2")
        #expect(throws: LockError.unsupportedAlgorithm("HPKE-XWING-2")) {
            _ = try LockedFile.suite(of: Data(unknownWrap.utf8))
        }
        let future = Self.text(Self.storedFile).replacingOccurrences(of: "N62LOCK 1", with: "N62LOCK 2")
        #expect(throws: LockError.unsupportedVersion("2")) { _ = try LockedFile.suite(of: Data(future.utf8)) }
    }

    @Test func hybridMetadataLargerThanTheLimitIsRejected() {
        let huge = String(repeating: "A", count: 5000)
        let data = Data("N62LOCK 1\n{\"alg\":\"AES-256-GCM\",\"encKey\":\"\(huge)\"}\nAAAA\n".utf8)
        #expect(throws: LockError.malformedFile("metadata too large")) { _ = try LockedFile.suite(of: data) }
    }

    // MARK: Hybrid key file

    @Test func storedHybridKeyFileDecodesOnEveryDevice() throws {
        let file = try decodeKeyFile(Data(HybridFixtures.keyFileJSON.utf8))
        #expect(file.suite == .hybrid)
        #expect(file.version == 2)
        #expect(file.publicKey.count == 1216)
        #expect(file.publicKey.prefix(24).hexString == HybridFixtures.publicKeyPrefixHex)
        let key = try file.lockPublicKey
        #expect(key.suite == .hybrid)
        #expect(key.fingerprint == HybridFixtures.keyFileFingerprint)
    }

    @Test func keyFileVersionAndSuiteMustAgree() throws {
        let cases: [(String, (inout [String: Any]) -> Void)] = [
            ("version 2 without a suite", { $0["suite"] = nil }),
            ("version 1 with a suite", { $0["version"] = 1 }),
            ("version 3", { $0["version"] = 3 }),
            ("unknown suite", { $0["suite"] = "XWING-MLKEM1024-X25519" }),
            ("classical suite name in version 2", { $0["suite"] = "X25519" }),
            ("short public key", { $0["publicKey"] = Data(repeating: 1, count: 32).base64EncodedString() }),
        ]
        for (name, edit) in cases {
            let data = try editedKeyFile(edit)
            #expect(throws: LockError.self, "\(name)") { _ = try decodeKeyFile(data) }
        }
    }

    @Test func hybridKeyFileSurvivesTheKeyStorage() throws {
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = LockKeyStorage(vaultRoot: directory)
        let file = try decodeKeyFile(Data(HybridFixtures.keyFileJSON.utf8))
        try storage.save(file)
        let classical = try Fixtures.newKey()
        try storage.save(classical.file)
        let loaded = try storage.loadKeyFiles()
        #expect(Set(loaded.map(\.kid)) == [file.kid, classical.file.kid])
        #expect(loaded.first { $0.kid == file.kid } == file)
    }

    // MARK: Devices without X-Wing (simulated with the test hook, so it runs on every system)

    @Test func withoutXWingTheHybridSuiteIsAClearErrorAndNeverWeaker() throws {
        let classical = try Fixtures.newKey()
        let file = try decodeKeyFile(Data(HybridFixtures.keyFileJSON.utf8))
        let publicKey = try file.lockPublicKey
        let stored = Self.storedFile
        try LockTesting.$hybridUnavailable.withValue(true) {
            #expect(!LockKeySuite.hybrid.isSupportedHere)
            #expect(LockKeySuite.preferredForNewPairs == .classical)
            #expect(throws: LockError.hybridUnsupported) {
                _ = try LockKeyFile.create(password: "pw", kdf: Fixtures.kdf, policy: Fixtures.policy)
            }
            let fresh = try LockKeyFile.create(
                password: "pw", suite: .classical, kdf: Fixtures.kdf, policy: Fixtures.policy)
            #expect(fresh.file.suite == .classical)
            #expect(throws: LockError.hybridUnsupported) {
                _ = try file.unlock(password: "pw", policy: Fixtures.policy)
            }
            #expect(throws: LockError.hybridUnsupported) { _ = try LockedFile.encrypt(Data("x".utf8), to: publicKey) }
            let session = LockSession(primary: classical.unlocked, keyFiles: [classical.file, file])
            #expect(throws: LockError.hybridUnsupported) { _ = try session.decrypt(stored) }
            // A classical primary pair never takes over a hybrid file.
            #expect(throws: LockError.downgradeRefused) { _ = try session.migrate(stored) }
            // Classical files keep working and the structure of the hybrid file is still readable.
            let old = try LockedFile.encrypt(Data("old".utf8), to: classical.unlocked.publicKey)
            let plain = try classical.unlocked.decrypt(old)
            #expect(plain == Data("old".utf8))
            let suite = try LockedFile.suite(of: stored)
            #expect(suite == .hybrid)
        }
    }

    @Test func preferredSuiteFollowsTheDevice() {
        #expect(LockKeySuite.preferredForNewPairs == (LockKeySuite.hybrid.isSupportedHere ? .hybrid : .classical))
    }

    static func text(_ data: Data) -> String {
        String(bytes: data, encoding: .utf8) ?? ""
    }
}
