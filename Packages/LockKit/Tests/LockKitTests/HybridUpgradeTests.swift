import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// The order of the writes that move a vault to the hybrid pair: a crash after any step must leave every note readable.
@Suite(.enabled(if: LockKeySuite.hybrid.isSupportedHere)) struct HybridUpgradeTests {
    static let password = "pw"

    /// Opens the vault the way an app does after a restart: the primary pair of the index, then, with the same password, the
    /// pairs that are not retired (an old pair that is not retired yet is not opened through its successor).
    private func reopen(_ storage: LockKeyStorage) throws -> LockSession {
        let files = try storage.loadKeyFiles()
        let index = try #require(try storage.loadIndex())
        let primaryFile = try #require(files.first { $0.kid == index.primaryKid })
        var session = LockSession(
            primary: try primaryFile.unlock(password: Self.password, policy: Fixtures.policy), keyFiles: files)
        for kid in session.unavailableKids {
            let file = try #require(files.first { $0.kid == kid })
            session = session.adding(try file.unlock(password: Self.password, policy: Fixtures.policy))
        }
        #expect(session.unavailableKids.isEmpty)
        return session
    }

    @Test func stepsComeInTheCrashSafeOrder() throws {
        let old = try Fixtures.newKey(password: Self.password)
        let upgrade = try old.file.upgradingToHybrid(
            using: old.unlocked, password: Self.password, kdf: Fixtures.kdf, policy: Fixtures.policy)
        let hybridKid = upgrade.hybrid.file.kid
        let index = try LockedIndex(primaryKid: hybridKid)
        #expect(
            upgrade.steps == [
                .saveHybridKeyFile(upgrade.hybrid.file), .switchPrimary(index), .retireOldKeyFile(upgrade.retired),
                .rewrapLockedFiles(from: old.file.kid, to: hybridKid),
            ])
    }

    @Test func aCrashAfterAnyStepLeavesEveryNoteReadable() throws {
        let old = try Fixtures.newKey(password: Self.password)
        let notes = (0..<3).map { Data("poznámka \($0)".utf8) }
        let locked = try notes.map { try LockedFile.encrypt($0, to: old.unlocked.publicKey) }
        let upgrade = try old.file.upgradingToHybrid(
            using: old.unlocked, password: Self.password, kdf: Fixtures.kdf, policy: Fixtures.policy)

        for done in 0...upgrade.steps.count {
            let directory = try Fixtures.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let storage = LockKeyStorage(vaultRoot: directory)
            try storage.save(old.file)
            try storage.save(LockedIndex(primaryKid: old.file.kid))
            var files = locked
            for step in upgrade.steps.prefix(done) {
                try upgrade.perform(step, in: storage)
                if case .rewrapLockedFiles = step {
                    // The walk over the files is interrupted after the first one; the rest keeps the old wrap.
                    let session = try reopen(storage)
                    files[0] = try session.migrate(files[0])
                }
            }
            let session = try reopen(storage)
            for (note, file) in zip(notes, files) {
                let plain = try session.decrypt(file)
                #expect(plain == note, "after \(done) steps")
            }
            // Finishing is always possible: once the index points at the hybrid pair, migrating (again) ends with hybrid files.
            for file in files {
                let moved = try session.migrate(file)
                let suite = try LockedFile.suite(of: moved)
                #expect(suite == (done >= 2 ? .hybrid : .classical), "after \(done) steps")
            }
        }
    }

    @Test func aRetiredOldPairIsNeverWrittenBeforeTheIndexPointsAtTheHybridPair() throws {
        let old = try Fixtures.newKey(password: Self.password)
        let upgrade = try old.file.upgradingToHybrid(
            using: old.unlocked, password: Self.password, kdf: Fixtures.kdf, policy: Fixtures.policy)
        let directory = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = LockKeyStorage(vaultRoot: directory)
        try storage.save(old.file)
        try storage.save(LockedIndex(primaryKid: old.file.kid))
        for step in upgrade.steps {
            if case .retireOldKeyFile = step {
                let index = try #require(try storage.loadIndex())
                #expect(index.primaryKid == upgrade.hybrid.file.kid)
                let stored = try storage.loadKeyFiles().first { $0.kid == upgrade.hybrid.file.kid }
                #expect(stored != nil)
            }
            try upgrade.perform(step, in: storage)
        }
        let files = try storage.loadKeyFiles()
        #expect(files.first { $0.kid == old.file.kid }?.isRetired == true)
    }
}

/// The 32 secret bytes of an unlocked key are zeroed when it is released.
@Suite struct SecretBytesTests {
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[UInt8]] = []
        func record(_ bytes: [UInt8]) {
            lock.lock()
            stored.append(bytes)
            lock.unlock()
        }
        var all: [[UInt8]] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    @Test func storageIsZeroedWhenReleased() {
        let seen = Seen()
        var secret: SecretBytes? = SecretBytes(Data(repeating: 0xAB, count: 32)) { seen.record($0) }
        #expect(secret?.withBytes { $0 } == Data(repeating: 0xAB, count: 32))
        #expect(seen.all.isEmpty)
        secret = nil
        #expect(seen.all == [[UInt8](repeating: 0, count: 32)])
    }

    @Test func anUnlockedKeyWipesItsSecretWhenReleased() throws {
        let seen = Seen()
        var key: UnlockedKey? = try UnlockedKey(
            kid: "00112233445566778899aabbccddeeff", suite: .classical, secret: Data(repeating: 0x42, count: 32)
        ) { seen.record($0) }
        var raw = try #require(key?.rawPrivateKey)
        #expect(raw == Data(repeating: 0x42, count: 32))
        LockBytes.wipe(&raw)
        // Wiping the copy handed out does not touch the stored secret.
        #expect(key?.rawPrivateKey == Data(repeating: 0x42, count: 32))
        #expect(seen.all.isEmpty)
        key = nil
        #expect(seen.all == [[UInt8](repeating: 0, count: 32)])
    }

    @Test func aKeyThatFailsToInitializeStillWipesWhatItCopied() {
        let seen = Seen()
        #expect(throws: LockError.self) {
            _ = try UnlockedKey(kid: "../evil", suite: .classical, secret: Data(repeating: 0x42, count: 32)) {
                seen.record($0)
            }
        }
        #expect(seen.all == [[UInt8](repeating: 0, count: 32)])
    }
}
