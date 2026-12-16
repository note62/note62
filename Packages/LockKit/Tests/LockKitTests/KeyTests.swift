import Foundation
import Testing

@_spi(Testing) @testable import LockKit

@Suite struct KeyTests {
    // MARK: Password

    @Test func unlocksWithPasswordOnly() throws {
        let created = try Fixtures.newKey(password: "správné heslo")
        let unlocked = try created.file.unlock(password: "správné heslo", policy: Fixtures.policy)
        #expect(unlocked.publicKey == created.unlocked.publicKey)
        #expect(throws: LockError.wrongPassword) {
            _ = try created.file.unlock(password: "špatné", policy: Fixtures.policy)
        }
        #expect(throws: LockError.wrongPassword) {
            _ = try created.file.unlock(password: "SPRÁVNÉ HESLO", policy: Fixtures.policy)
        }
        #expect(throws: LockError.emptyPassword) { _ = try created.file.unlock(password: "", policy: Fixtures.policy) }
        #expect(throws: LockError.emptyPassword) { _ = try Fixtures.newKey(password: "") }
    }

    @Test func passwordIsUnicodeNormalised() throws {
        let composed = "\u{00E9}"  // é
        let decomposed = "e\u{0301}"
        let created = try Fixtures.newKey(password: composed)
        _ = try created.file.unlock(password: decomposed, policy: Fixtures.policy)
    }

    @Test func standardPolicyRejectsWeakAndAbsurdParameters() throws {
        let weak = try Fixtures.newKey()
        #expect(throws: LockError.kdfParametersOutOfRange) { _ = try weak.file.unlock(password: "correct horse") }
        let absurd = KDFParameters.argon2id(
            timeCost: 4_000_000_000, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 1, count: 16))
        #expect(throws: LockError.kdfParametersOutOfRange) {
            _ = try LockKeyFile.create(password: "x", suite: .classical, kdf: absurd, policy: Fixtures.policy)
        }
        let shortSalt = KDFParameters.argon2id(timeCost: 3, memoryKiB: 8, parallelism: 1, salt: Data([1]))
        #expect(throws: LockError.kdfParametersOutOfRange) {
            _ = try LockKeyFile.create(password: "x", suite: .classical, kdf: shortSalt, policy: Fixtures.policy)
        }
        let scrypt = KDFParameters(alg: "scrypt", iterations: 3, salt: Data(repeating: 1, count: 16))
        #expect(throws: LockError.unsupportedKDF("scrypt")) {
            _ = try LockKeyFile.create(password: "x", suite: .classical, kdf: scrypt, policy: Fixtures.policy)
        }
    }

    @Test func standardKDFParametersAreStrong() throws {
        let parameters = try KDFParameters.standard()
        #expect(parameters.alg == KDFParameters.argon2id)
        #expect(parameters.iterations == 3 && parameters.memoryKiB == 65_536 && parameters.parallelism == 1)
        #expect(parameters.salt.count == 16)
        try parameters.validate(policy: .standard)
    }

    @Test func changingPasswordRewrapsOnlyThePrivateKey() throws {
        let created = try Fixtures.newKey(password: "old", recovery: true)
        let locked = try LockedFile.encrypt(Data("obsah".utf8), to: created.unlocked.publicKey)

        let changed = try created.file.changingPassword(
            from: "old", to: "new", kdf: Fixtures.kdf, policy: Fixtures.policy)
        #expect(changed.kid == created.file.kid && changed.publicKey == created.file.publicKey)
        #expect(changed.recoveryWrap == created.file.recoveryWrap)
        #expect(changed.passwordWrap != created.file.passwordWrap)
        #expect(throws: LockError.wrongPassword) { _ = try changed.unlock(password: "old", policy: Fixtures.policy) }
        let unlocked = try changed.unlock(password: "new", policy: Fixtures.policy)
        // The locked file was not touched and still opens.
        #expect(try unlocked.decrypt(locked) == Data("obsah".utf8))
        #expect(throws: LockError.wrongPassword) {
            _ = try created.file.changingPassword(from: "wrong", to: "new", kdf: Fixtures.kdf, policy: Fixtures.policy)
        }
    }

    @Test func tamperedKeyFileDoesNotUnlock() throws {
        let created = try Fixtures.newKey()
        let file = created.file
        var flipped = try #require(file.passwordWrap)
        var cipher = flipped.wrap.ciphertext
        cipher[0] ^= 1
        flipped = .init(kdf: flipped.kdf, wrap: .init(nonce: flipped.wrap.nonce, ciphertext: cipher))
        let bad = LockKeyFile(
            version: 1, kid: file.kid, createdAt: file.createdAt, publicKey: file.publicKey, passwordWrap: flipped,
            recoveryWrap: nil, retired: nil)
        #expect(throws: LockError.wrongPassword) {
            _ = try bad.unlock(password: "correct horse", policy: Fixtures.policy)
        }

        // Different KDF parameters or a swapped public key are bound into the AAD / checked.
        let otherKDF = KDFParameters.argon2id(
            timeCost: 4, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 7, count: 16))
        let rekeyed = LockKeyFile(
            version: 1, kid: file.kid, createdAt: file.createdAt, publicKey: file.publicKey,
            passwordWrap: .init(kdf: otherKDF, wrap: try #require(file.passwordWrap).wrap), recoveryWrap: nil,
            retired: nil)
        #expect(throws: LockError.wrongPassword) {
            _ = try rekeyed.unlock(password: "correct horse", policy: Fixtures.policy)
        }
        let foreign = try Fixtures.newKey()
        let swapped = LockKeyFile(
            version: 1, kid: file.kid, createdAt: file.createdAt, publicKey: foreign.file.publicKey,
            passwordWrap: file.passwordWrap, recoveryWrap: nil, retired: nil)
        #expect(throws: LockError.wrongPassword) {
            _ = try swapped.unlock(password: "correct horse", policy: Fixtures.policy)
        }
        let badKid = LockKeyFile(
            version: 1, kid: "../x", createdAt: file.createdAt, publicKey: file.publicKey,
            passwordWrap: file.passwordWrap, recoveryWrap: nil, retired: nil)
        #expect(throws: LockError.invalidKeyID) {
            _ = try badKid.unlock(password: "correct horse", policy: Fixtures.policy)
        }
    }

    @Test func deviceCachedKeyIsCheckedAgainstTheKeyFile() throws {
        let created = try Fixtures.newKey()
        let restored = try UnlockedKey(
            kid: created.file.kid, rawPrivateKey: created.unlocked.rawPrivateKey, matching: created.file)
        #expect(restored.publicKey == created.unlocked.publicKey)
        let other = try Fixtures.newKey()
        #expect(throws: LockError.self) {
            _ = try UnlockedKey(
                kid: created.file.kid, rawPrivateKey: other.unlocked.rawPrivateKey, matching: created.file)
        }
        #expect(throws: LockError.self) {
            _ = try UnlockedKey(kid: created.file.kid, rawPrivateKey: Data([1, 2, 3]), matching: created.file)
        }
    }

    @Test func wipingExportedKeyBytesDoesNotDamageTheKey() throws {
        // Regression: CryptoKit's rawRepresentation can alias key storage; exporting must hand out an independent copy.
        let created = try Fixtures.newKey(recovery: true)
        var raw = created.unlocked.rawPrivateKey
        LockBytes.wipe(&raw)
        #expect(created.unlocked.rawPrivateKey != Data(repeating: 0, count: 32))
        _ = try created.file.settingRecoveryKey(using: created.unlocked)
        let locked = try LockedFile.encrypt(Data("x".utf8), to: created.unlocked.publicKey)
        #expect(try created.unlocked.decrypt(locked) == Data("x".utf8))
    }

    @Test func publicKeyFingerprintIsStableAndKeySpecific() throws {
        let one = try Fixtures.newKey()
        let two = try Fixtures.newKey()
        let fromFile = try one.file.lockPublicKey
        #expect(one.unlocked.publicKey.fingerprint == fromFile.fingerprint)
        #expect(one.unlocked.publicKey.fingerprint != two.unlocked.publicKey.fingerprint)
        #expect(one.unlocked.publicKey.fingerprint.split(separator: " ").count == 8)
    }

    // MARK: Recovery key

    @Test func recoveryKeyUnlocksAndResetsPassword() throws {
        let created = try Fixtures.newKey(password: "forgotten", recovery: true)
        let recovery = try #require(created.recoveryKey)
        #expect(recovery.words.count == 24)
        let reparsed = try RecoveryKey(phrase: recovery.phrase.uppercased() + "  ")
        let unlocked = try created.file.unlock(recoveryKey: reparsed)
        #expect(unlocked.publicKey == created.unlocked.publicKey)

        let reset = try created.file.resettingPassword(
            recoveryKey: recovery, to: "fresh", kdf: Fixtures.kdf, policy: Fixtures.policy)
        _ = try reset.unlock(password: "fresh", policy: Fixtures.policy)
        #expect(throws: LockError.wrongPassword) {
            _ = try reset.unlock(password: "forgotten", policy: Fixtures.policy)
        }
    }

    @Test func wrongOrMissingRecoveryKeyFails() throws {
        let created = try Fixtures.newKey(recovery: true)
        let other = try RecoveryKey.generate()
        #expect(throws: LockError.wrongRecoveryKey) { _ = try created.file.unlock(recoveryKey: other) }
        let without = try Fixtures.newKey(recovery: false)
        #expect(throws: LockError.noRecoveryKey) { _ = try without.file.unlock(recoveryKey: other) }
    }

    @Test func recoveryKeyCanBeAddedAndReplaced() throws {
        let created = try Fixtures.newKey()
        let first = try created.file.settingRecoveryKey(using: created.unlocked)
        _ = try first.file.unlock(recoveryKey: first.recoveryKey)
        let second = try first.file.settingRecoveryKey(using: created.unlocked)
        _ = try second.file.unlock(recoveryKey: second.recoveryKey)
        #expect(throws: LockError.wrongRecoveryKey) { _ = try second.file.unlock(recoveryKey: first.recoveryKey) }
    }

    @Test func bip39OfficialVectors() throws {
        let zeros = try RecoveryKey(entropy: Data(repeating: 0, count: 32))
        #expect(zeros.phrase == (Array(repeating: "abandon", count: 23) + ["art"]).joined(separator: " "))
        let ones = try RecoveryKey(entropy: Data(repeating: 0xFF, count: 32))
        #expect(ones.phrase == (Array(repeating: "zoo", count: 23) + ["vote"]).joined(separator: " "))
        let sevens = try RecoveryKey(entropy: Data(repeating: 0x7F, count: 32))
        let group = "legal winner thank year wave sausage worth useful"
        #expect(sevens.phrase == "\(group) \(group) legal winner thank year wave sausage worth title")
        #expect(try RecoveryKey(phrase: ones.phrase) == ones)
        #expect(BIP39WordList.words.count == 2048 && Set(BIP39WordList.words).count == 2048)
        #expect(BIP39WordList.words.first == "abandon" && BIP39WordList.words.last == "zoo")
    }

    @Test func recoveryPhraseValidation() throws {
        let key = try RecoveryKey.generate()
        var words = key.words
        #expect(throws: LockError.invalidRecoveryKey(.wrongWordCount(23))) {
            _ = try RecoveryKey(words: Array(words.dropLast()))
        }
        words[5] = "notaword"
        #expect(throws: LockError.invalidRecoveryKey(.unknownWord(position: 6))) { _ = try RecoveryKey(words: words) }
        // Swapping the last word for another valid one breaks the checksum (in 255 of 256 cases; pick one that surely differs).
        var changed = key.words
        changed[23] = changed[23] == "abandon" ? "ability" : "abandon"
        let result = Result { try RecoveryKey(words: changed) }
        if case .success(let parsed) = result { #expect(parsed != key) }  // 1/256 chance of an equally valid checksum
        #expect(throws: LockError.invalidRecoveryKey(.wrongEntropyLength(3))) {
            _ = try RecoveryKey(entropy: Data([1, 2, 3]))
        }
    }

    // MARK: Rotation / retirement (concurrent first setup)

    @Test func retiredPairIsKeptAndOpenedThroughTheSuccessor() throws {
        let old = try Fixtures.newKey(password: "pw-A")
        let new = try Fixtures.newKey(password: "pw-B")
        let oldFile = try LockedFile.encrypt(Data("stará".utf8), to: old.unlocked.publicKey)
        let newFile = try LockedFile.encrypt(Data("nová".utf8), to: new.unlocked.publicKey)

        let retired = try old.file.retiring(using: old.unlocked, successor: new.unlocked.publicKey)
        #expect(retired.isRetired && retired.kid == old.file.kid && retired.publicKey == old.file.publicKey)
        #expect(retired.passwordWrap == nil && retired.recoveryWrap == nil)
        #expect(throws: LockError.keyRetired(old.file.kid)) {
            _ = try retired.unlock(password: "pw-A", policy: Fixtures.policy)
        }

        // One password (B) opens history of both pairs.
        let primary = try new.file.unlock(password: "pw-B", policy: Fixtures.policy)
        let session = LockSession(primary: primary, keyFiles: [retired, new.file])
        #expect(session.knownKids == [old.file.kid, new.file.kid] && session.unavailableKids.isEmpty)
        #expect(try session.decrypt(oldFile) == Data("stará".utf8))
        #expect(try session.decrypt(newFile) == Data("nová".utf8))
        #expect(session.encryptionKey.kid == new.file.kid)

        // Migration re-wraps the data key without touching the ciphertext.
        let migrated = try session.migrate(oldFile)
        #expect(try LockedFile.keyID(of: migrated) == new.file.kid)
        #expect(lines(of: migrated)[2] == lines(of: oldFile)[2])
        #expect(try primary.decrypt(migrated) == Data("stará".utf8))
        #expect(try session.migrate(newFile) == newFile)
    }

    @Test func retiringIsRefusedForWrongOwnerOrSelf() throws {
        let one = try Fixtures.newKey()
        let two = try Fixtures.newKey()
        #expect(throws: LockError.self) {
            _ = try one.file.retiring(using: two.unlocked, successor: two.unlocked.publicKey)
        }
        #expect(throws: LockError.self) {
            _ = try one.file.retiring(using: one.unlocked, successor: one.unlocked.publicKey)
        }
    }

    @Test func chainsOfRetiredPairsResolveAndUnknownKeysAreReported() throws {
        let first = try Fixtures.newKey()
        let second = try Fixtures.newKey()
        let third = try Fixtures.newKey()
        let stranger = try Fixtures.newKey()
        let r1 = try first.file.retiring(using: first.unlocked, successor: second.unlocked.publicKey)
        let r2 = try second.file.retiring(using: second.unlocked, successor: third.unlocked.publicKey)
        let outsider = try Fixtures.newKey()
        let strangerRetired = try stranger.file.retiring(
            using: stranger.unlocked, successor: outsider.unlocked.publicKey)

        // File order must not matter.
        let session = LockSession(primary: third.unlocked, keyFiles: [r1, third.file, r2])
        #expect(session.knownKids == [first.file.kid, second.file.kid, third.file.kid])
        let oldest = try LockedFile.encrypt(Data("a".utf8), to: first.unlocked.publicKey)
        #expect(try session.decrypt(oldest) == Data("a".utf8))

        // A pair retired into a pair that is not in this session stays unavailable.
        let partial = LockSession(primary: third.unlocked, keyFiles: [strangerRetired, r1, r2])
        #expect(partial.unavailableKids == [stranger.file.kid])
        let strangerFile = try LockedFile.encrypt(Data("s".utf8), to: stranger.unlocked.publicKey)
        #expect(throws: LockError.keyUnavailable(stranger.file.kid)) { _ = try partial.decrypt(strangerFile) }
    }

    @Test func corruptRetirementDoesNotBreakTheSession() throws {
        let old = try Fixtures.newKey()
        let new = try Fixtures.newKey()
        let retired = try old.file.retiring(using: old.unlocked, successor: new.unlocked.publicKey)
        var sealed = try #require(retired.retired).sealedPrivateKey
        sealed[40] ^= 1
        let corrupt = LockKeyFile(
            version: 1, kid: retired.kid, createdAt: retired.createdAt, publicKey: retired.publicKey, passwordWrap: nil,
            recoveryWrap: nil, retired: .init(at: Date(), successor: new.file.kid, sealedPrivateKey: sealed))
        let session = LockSession(primary: new.unlocked, keyFiles: [corrupt])
        #expect(session.unavailableKids == [old.file.kid])
    }

    @Test func concurrentlyCreatedPairWithOtherPasswordIsAddedToTheSession() throws {
        let deviceA = try Fixtures.newKey(password: "A")
        let deviceB = try Fixtures.newKey(password: "B")
        let fromB = try LockedFile.encrypt(Data("z B".utf8), to: deviceB.unlocked.publicKey)
        let session = LockSession(primary: deviceA.unlocked, keyFiles: [deviceA.file, deviceB.file])
        #expect(session.unavailableKids == [deviceB.file.kid])
        let unlockedB = try deviceB.file.unlock(password: "B", policy: Fixtures.policy)
        #expect(try session.adding(unlockedB).decrypt(fromB) == Data("z B".utf8))
    }

    // MARK: Constant time helper

    @Test func constantTimeComparison() {
        #expect(LockBytes.constantTimeEquals([1, 2, 3], [1, 2, 3]))
        #expect(!LockBytes.constantTimeEquals([1, 2, 3], [1, 2, 4]))
        #expect(!LockBytes.constantTimeEquals([1, 2, 3], [1, 2]))
        #expect(LockBytes.constantTimeEquals([], []))
    }
}
