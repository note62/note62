import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// The hybrid (X-Wing) suite itself. Runs only where the crypto library has X-Wing (macOS / iOS 26 and newer).
@Suite(.enabled(if: LockKeySuite.hybrid.isSupportedHere)) struct HybridSuiteTests {
    static let password = "pw"

    private func hybridKey(_ random: any LockRandom = SystemLockRandom()) throws -> LockKeyFile.Created {
        try Fixtures.newKey(suite: .hybrid, random: random)
    }

    private func fixtureFile() throws -> LockKeyFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LockKeyFile.self, from: Data(HybridFixtures.keyFileJSON.utf8))
    }

    // MARK: Vectors

    @Test func publicKeyOfTheDraftSeedMatchesTheXWingTestVector() throws {
        let key = try UnlockedKey(kid: HybridFixtures.kid, suite: .hybrid, secret: HybridFixtures.seed)
        #expect(key.publicKey.rawRepresentation.count == 1216)
        #expect(key.publicKey.rawRepresentation.prefix(24).hexString == HybridFixtures.publicKeyPrefixHex)
    }

    @Test func storedHybridFileDecryptsToTheKnownPlaintext() throws {
        let key = try UnlockedKey(kid: HybridFixtures.kid, suite: .hybrid, secret: HybridFixtures.seed)
        let plain = try key.decrypt(HybridCompatibilityTests.storedFile)
        #expect(plain == HybridFixtures.plaintext)
    }

    @Test func fileWrittenBySwiftCryptoDecryptsToTheKnownPlaintext() throws {
        let key = try UnlockedKey(kid: HybridFixtures.kid, suite: .hybrid, secret: HybridFixtures.seed)
        let stored = Data((HybridFixtures.swiftCryptoLockedFile + "\n").utf8)
        #expect(try LockedFile.suite(of: stored) == .hybrid)
        #expect(try key.decrypt(stored) == HybridFixtures.swiftCryptoPlaintext)
    }

    @Test func keyFileIsReproducedByteForByteFromTheFixedInputs() throws {
        let ids = (0..<16).map { UInt8($0 + 0x40) }
        let nonce = (0..<12).map { UInt8(0xB0 + $0) }
        let random = ScriptedRandom([Array(HybridFixtures.seed), ids, nonce])
        let kdf = KDFParameters.argon2id(
            timeCost: 5, memoryKiB: 8, parallelism: 1, salt: Data((0x10..<0x20).map { UInt8($0) }))
        let created = try LockKeyFile.create(
            password: "pw", suite: .hybrid, kdf: kdf, policy: Fixtures.policy,
            now: Date(timeIntervalSince1970: 1_800_000_000), random: random)
        let encoded = try LockKeyStorage.encode(created.file)
        #expect(HybridCompatibilityTests.text(encoded) == HybridFixtures.keyFileJSON)
    }

    @Test func storedKeyFileUnlocksWithThePasswordAndOpensTheStoredFile() throws {
        let file = try fixtureFile()
        let key = try file.unlock(password: "pw", policy: Fixtures.policy)
        let plain = try key.decrypt(HybridCompatibilityTests.storedFile)
        #expect(plain == HybridFixtures.plaintext)
        #expect(throws: LockError.wrongPassword) { _ = try file.unlock(password: "nope", policy: Fixtures.policy) }
    }

    // MARK: Round trip

    @Test func roundTripOfNotesAndBinaryData() throws {
        let created = try hybridKey()
        #expect(created.unlocked.suite == .hybrid)
        for plain in [Data(), Data("# Poznámka\n".utf8), Data((0..<200_000).map { UInt8($0 % 251) })] {
            let locked = try LockedFile.encrypt(plain, to: created.unlocked.publicKey)
            let decrypted = try created.unlocked.decrypt(locked)
            #expect(decrypted == plain)
            let suite = try LockedFile.suite(of: locked)
            #expect(suite == .hybrid)
        }
        let locked = try LockedFile.encrypt(Data("x".utf8), to: created.unlocked.publicKey)
        let meta = try metadata(of: locked)
        #expect(meta["wrap"] == "HPKE-XWING")
        let encKey = try wrappedKey(of: locked)
        #expect(encKey.count == 1168)
    }

    @Test func newFilesAreNeverWrittenWithTheClassicalSuiteForAHybridKey() throws {
        let created = try hybridKey()
        for _ in 0..<5 {
            let locked = try LockedFile.encrypt(Data("a".utf8), to: created.unlocked.publicKey)
            let suite = try LockedFile.suite(of: locked)
            #expect(suite == .hybrid)
        }
    }

    @Test func anotherHybridPairCannotOpenTheFile() throws {
        let created = try hybridKey()
        let other = try hybridKey()
        let locked = try LockedFile.encrypt(Data("secret".utf8), to: created.unlocked.publicKey)
        #expect(throws: LockError.keyMismatch(expected: created.file.kid, supplied: other.file.kid)) {
            _ = try other.unlocked.decrypt(locked)
        }
        // Same kid, different key material: the HPKE open fails instead.
        let impostor = try UnlockedKey(
            kid: created.file.kid, suite: .hybrid, secret: Data(repeating: 9, count: 32))
        #expect(throws: LockError.authenticationFailed) { _ = try impostor.decrypt(locked) }
    }

    @Test func aClassicalKeyCannotOpenAHybridFileAndTheOtherWayRound() throws {
        let hybrid = try hybridKey()
        let classical = try Fixtures.newKey()
        let hybridFile = try LockedFile.encrypt(Data("h".utf8), to: hybrid.unlocked.publicKey)
        let classicalFile = try LockedFile.encrypt(Data("c".utf8), to: classical.unlocked.publicKey)
        // The same kid with the other suite: the file says one suite, the key is the other.
        let confusedKey = try UnlockedKey(
            kid: hybrid.file.kid, suite: .classical, secret: Data(repeating: 3, count: 32))
        #expect(throws: LockError.authenticationFailed) { _ = try confusedKey.decrypt(hybridFile) }
        let confusedHybrid = try UnlockedKey(
            kid: classical.file.kid, suite: .hybrid, secret: Data(repeating: 3, count: 32))
        #expect(throws: LockError.authenticationFailed) { _ = try confusedHybrid.decrypt(classicalFile) }
    }

    // MARK: Damage

    @Test func everyTruncationAndEveryBitFlipIsRejected() throws {
        let key = try UnlockedKey(kid: HybridFixtures.kid, suite: .hybrid, secret: HybridFixtures.seed)
        let data = HybridCompatibilityTests.storedFile
        // The last byte is the final newline, which is optional.
        for length in 0..<(data.count - 1) {
            expectLockError(try key.decrypt(Data(data.prefix(length))))
        }
        for index in 0..<(data.count - 1) {
            var damaged = data
            damaged[index] ^= 0x01
            expectLockError(try key.decrypt(damaged))
        }
    }

    @Test func swappingEncKeyBetweenFilesFails() throws {
        let created = try hybridKey()
        let a = try LockedFile.encrypt(Data("aaa".utf8), to: created.unlocked.publicKey)
        let b = try LockedFile.encrypt(Data("bbb".utf8), to: created.unlocked.publicKey)
        let metaA = try metadata(of: a)
        let metaB = try metadata(of: b)
        let swapped = LockedFile.canonicalMetadata(
            kid: created.file.kid, wrap: "HPKE-XWING", encKey: metaB["encKey"] ?? "", nonce: metaA["nonce"] ?? "")
        let parts = lines(of: a)
        let data = parts[0] + Data("\n".utf8) + Data(swapped.utf8) + Data("\n".utf8) + parts[2] + Data("\n".utf8)
        #expect(throws: LockError.authenticationFailed) { _ = try created.unlocked.decrypt(data) }
    }

    // MARK: Migration

    @Test func rewrappingAClassicalFileToAHybridPairKeepsTheCiphertext() throws {
        let classical = try Fixtures.newKey()
        let hybrid = try hybridKey()
        let old = try LockedFile.encrypt(Data("stará poznámka".utf8), to: classical.unlocked.publicKey)
        let moved = try LockedFile.rewrap(old, with: classical.unlocked, to: hybrid.unlocked.publicKey)
        #expect(lines(of: moved)[2] == lines(of: old)[2])
        let suite = try LockedFile.suite(of: moved)
        #expect(suite == .hybrid)
        let plain = try hybrid.unlocked.decrypt(moved)
        #expect(plain == Data("stará poznámka".utf8))
        expectLockError(try classical.unlocked.decrypt(moved))
    }

    @Test func movingAHybridFileToAClassicalPairIsRefused() throws {
        let classical = try Fixtures.newKey()
        let hybrid = try hybridKey()
        let locked = try LockedFile.encrypt(Data("x".utf8), to: hybrid.unlocked.publicKey)
        #expect(throws: LockError.downgradeRefused) {
            _ = try LockedFile.rewrap(locked, with: hybrid.unlocked, to: classical.unlocked.publicKey)
        }
        let session = LockSession(primary: classical.unlocked, keyFiles: [classical.file, hybrid.file])
        #expect(throws: LockError.downgradeRefused) { _ = try session.migrate(locked) }
        let retiring = Result {
            try hybrid.file.retiring(using: hybrid.unlocked, successor: classical.unlocked.publicKey)
        }
        #expect(throws: LockError.downgradeRefused) { _ = try retiring.get() }
    }

    @Test func upgradingAVaultKeepsEveryOldFileReadable() throws {
        let old = try Fixtures.newKey(password: Self.password, recovery: true)
        let notes = (0..<3).map { Data("poznámka \($0)".utf8) }
        let lockedNotes = try notes.map { try LockedFile.encrypt($0, to: old.unlocked.publicKey) }

        let upgrade = try old.file.upgradingToHybrid(
            using: old.unlocked, password: Self.password, withRecovery: true, kdf: Fixtures.kdf,
            policy: Fixtures.policy)
        #expect(upgrade.hybrid.file.suite == .hybrid)
        #expect(upgrade.hybrid.recoveryKey != nil)
        #expect(upgrade.retired.suite == .classical)
        #expect(upgrade.retired.version == 1)
        #expect(upgrade.retired.isRetired)
        #expect(upgrade.retired.retired?.successor == upgrade.hybrid.file.kid)

        // One password of the new pair opens the old files too, directly and after re-wrapping.
        let files = [upgrade.hybrid.file, upgrade.retired]
        let key = try upgrade.hybrid.file.unlock(password: Self.password, policy: Fixtures.policy)
        let session = LockSession(primary: key, keyFiles: files)
        #expect(session.unavailableKids.isEmpty)
        for (note, locked) in zip(notes, lockedNotes) {
            let direct = try session.decrypt(locked)
            #expect(direct == note)
            let moved = try session.migrate(locked)
            let movedSuite = try LockedFile.suite(of: moved)
            #expect(movedSuite == .hybrid)
            #expect(lines(of: moved)[2] == lines(of: locked)[2])
            let after = try session.decrypt(moved)
            #expect(after == note)
        }
        // New files follow the primary pair.
        let fresh = try LockedFile.encrypt(Data("nová".utf8), to: session.encryptionKey)
        let freshSuite = try LockedFile.suite(of: fresh)
        #expect(freshSuite == .hybrid)
    }

    @Test func upgradeIsRefusedForAHybridOrRetiredPair() throws {
        let hybrid = try hybridKey()
        #expect(throws: LockError.invalidKeyFile("the pair is already hybrid")) {
            _ = try hybrid.file.upgradingToHybrid(
                using: hybrid.unlocked, password: "pw", kdf: Fixtures.kdf, policy: Fixtures.policy)
        }
    }

    @Test func retiredClassicalPairSurvivesTheStorageAndStaysReadable() throws {
        let old = try Fixtures.newKey(password: Self.password)
        let locked = try LockedFile.encrypt(Data("x".utf8), to: old.unlocked.publicKey)
        let upgrade = try old.file.upgradingToHybrid(
            using: old.unlocked, password: Self.password, kdf: Fixtures.kdf, policy: Fixtures.policy)
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = LockKeyStorage(vaultRoot: directory)
        try storage.save(upgrade.hybrid.file)
        try storage.save(upgrade.retired)
        try storage.save(LockedIndex(primaryKid: upgrade.hybrid.file.kid))
        let files = try storage.loadKeyFiles()
        #expect(files.count == 2)
        let primary = try #require(files.first { $0.kid == upgrade.hybrid.file.kid })
        let key = try primary.unlock(password: Self.password, policy: Fixtures.policy)
        let plain = try LockSession(primary: key, keyFiles: files).decrypt(locked)
        #expect(plain == Data("x".utf8))
    }

    // MARK: Key pair operations

    @Test func recoveryKeyPasswordChangeAndDeviceCacheWorkForAHybridPair() throws {
        let created = try Fixtures.newKey(recovery: true, suite: .hybrid)
        let recovery = try #require(created.recoveryKey)
        let viaRecovery = try created.file.unlock(recoveryKey: recovery)
        #expect(viaRecovery.publicKey == created.unlocked.publicKey)
        let changed = try created.file.changingPassword(
            from: "correct horse", to: "novy", kdf: Fixtures.kdf, policy: Fixtures.policy)
        #expect(changed.suite == .hybrid)
        let viaNew = try changed.unlock(password: "novy", policy: Fixtures.policy)
        #expect(viaNew.publicKey == created.unlocked.publicKey)
        #expect(throws: LockError.wrongPassword) {
            _ = try changed.unlock(password: "correct horse", policy: Fixtures.policy)
        }
        // Device cache: the 32 raw bytes come back as the same key, and only for the matching file.
        var raw = created.unlocked.rawPrivateKey
        defer { LockBytes.wipe(&raw) }
        #expect(raw.count == 32)
        let restored = try UnlockedKey(kid: created.file.kid, rawPrivateKey: raw, matching: created.file)
        #expect(restored.publicKey == created.unlocked.publicKey)
        let other = try hybridKey()
        #expect(throws: LockError.self) {
            _ = try UnlockedKey(kid: other.file.kid, rawPrivateKey: raw, matching: other.file)
        }
    }

    @Test func wrapsOfAHybridPairCannotBeMovedToAClassicalFile() throws {
        let hybrid = try hybridKey()
        let classical = try Fixtures.newKey()
        let moved = LockKeyFile(
            version: 1, kid: classical.file.kid, suite: .classical, createdAt: classical.file.createdAt,
            publicKey: classical.file.publicKey, passwordWrap: hybrid.file.passwordWrap, recoveryWrap: nil,
            retired: nil)
        #expect(throws: LockError.wrongPassword) {
            _ = try moved.unlock(password: "correct horse", policy: Fixtures.policy)
        }
    }

    @Test func fingerprintOfAHybridKeyIsStable() throws {
        let created = try hybridKey()
        let again = try created.file.lockPublicKey
        #expect(created.unlocked.publicKey.fingerprint == again.fingerprint)
        #expect(created.unlocked.publicKey.fingerprint.split(separator: " ").count == 8)
    }
}
