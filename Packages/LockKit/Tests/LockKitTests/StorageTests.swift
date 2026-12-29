import Foundation
import Testing

@_spi(Testing) @testable import LockKit

@Suite struct StorageTests {
    @Test func keyFilesAndIndexRoundTrip() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockKeyStorage(vaultRoot: root)
        #expect(try storage.loadIndex() == nil)
        #expect(try storage.loadKeyFiles().isEmpty)

        let created = try Fixtures.newKey(recovery: true)
        try storage.save(created.file)
        try storage.save(try LockedIndex(primaryKid: created.file.kid))

        #expect(try storage.loadIndex()?.primaryKid == created.file.kid)
        let loaded = try storage.loadKeyFiles()
        #expect(loaded == [created.file])
        _ = try loaded[0].unlock(password: "correct horse", policy: Fixtures.policy)

        let path = root.appendingPathComponent(".note62/lock-keys/\(created.file.kid).json").path
        #expect(FileManager.default.fileExists(atPath: path))
        // No leftover temporary files.
        let names = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent(".note62/lock-keys").path)
        #expect(names == ["\(created.file.kid).json"])
    }

    @Test func keyFileJSONDoesNotContainSecrets() throws {
        let created = try Fixtures.newKey(password: "supersecret-password")
        let text = text(try LockKeyStorage.encode(created.file))
        #expect(!text.contains("supersecret-password"))
        #expect(!text.contains(created.unlocked.rawPrivateKey.base64EncodedString()))
        #expect(text.contains("Argon2id"))
    }

    @Test func overwritingAKeyFileKeepsOtherPairs() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockKeyStorage(vaultRoot: root)
        let one = try Fixtures.newKey(password: "1")
        let two = try Fixtures.newKey(password: "2")
        try storage.save(one.file)
        try storage.save(two.file)
        try storage.save(try one.file.retiring(using: one.unlocked, successor: two.unlocked.publicKey))
        let loaded = try storage.loadKeyFiles()
        #expect(loaded.count == 2 && loaded.contains { $0.isRetired })
    }

    @Test func aChangedPasswordOpensTheRetiredPairsAndTheRecoveryKeyStays() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockKeyStorage(vaultRoot: root)
        let old = try Fixtures.newKey(password: "older")
        let main = try Fixtures.newKey(password: "one", recovery: true)
        let note = try LockedFile.encrypt(Data("old note".utf8), to: old.unlocked.publicKey)
        try storage.save(try old.file.retiring(using: old.unlocked, successor: main.unlocked.publicKey))
        try storage.save(main.file)

        try storage.replace(
            main.file,
            with: main.file.changingPassword(from: "one", to: "two", kdf: Fixtures.kdf, policy: Fixtures.policy))
        let files = try storage.loadKeyFiles()
        let changed = try #require(files.first { $0.kid == main.file.kid })
        #expect(changed.recoveryWrap == main.file.recoveryWrap && changed.publicKey == main.file.publicKey)
        #expect(throws: LockError.wrongPassword) { try changed.unlock(password: "one", policy: Fixtures.policy) }
        let key = try changed.unlock(password: "two", policy: Fixtures.policy)
        let session = LockSession(primary: key, keyFiles: files)
        #expect(try session.decrypt(note) == Data("old note".utf8))
        #expect(try changed.unlock(recoveryKey: try #require(main.recoveryKey)).kid == main.file.kid)
    }

    @Test func aKeyFileChangedMeanwhileIsNotReplaced() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockKeyStorage(vaultRoot: root)
        let pair = try Fixtures.newKey(password: "one")
        try storage.save(pair.file)
        func changed(to password: String) throws -> LockKeyFile {
            try pair.file.changingPassword(from: "one", to: password, kdf: Fixtures.kdf, policy: Fixtures.policy)
        }
        let first = try changed(to: "first")
        try storage.replace(pair.file, with: first)
        #expect(throws: LockError.keyFileChanged) { try storage.replace(pair.file, with: try changed(to: "second")) }
        #expect(try storage.loadKeyFiles() == [first])
    }

    @Test func mismatchingFileNameAndBrokenJSONAreErrors() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockKeyStorage(vaultRoot: root)
        let created = try Fixtures.newKey()
        try storage.save(created.file)
        let directory = root.appendingPathComponent(".note62/lock-keys")
        try FileManager.default.copyItem(
            at: directory.appendingPathComponent("\(created.file.kid).json"),
            to: directory.appendingPathComponent("other.json"))
        #expect(throws: LockError.invalidKeyFile("file name does not match kid")) { _ = try storage.loadKeyFiles() }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("other.json"))
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("broken.json"))
        #expect(throws: LockError.invalidKeyFile("broken.json")) { _ = try storage.loadKeyFiles() }
        // Invalid UTF-8 must be a typed error, not a trap inside the JSON decoder.
        try Data([0x7B, 0x22, 0xFF, 0xFE, 0x22, 0x7D]).write(to: directory.appendingPathComponent("broken.json"))
        #expect(throws: LockError.invalidKeyFile("broken.json")) { _ = try storage.loadKeyFiles() }
    }

    @Test func traversalKeyIDsNeverTouchTheFileSystem() throws {
        let storage = LockKeyStorage(vaultRoot: URL(fileURLWithPath: "/nonexistent-vault"))
        #expect(throws: LockError.invalidKeyID) { _ = try storage.keyFileURL(kid: "../../etc/passwd") }
        #expect(throws: LockError.invalidKeyID) { _ = try storage.keyFileURL(kid: "") }
        #expect(throws: LockError.invalidKeyID) { _ = try LockedIndex(primaryKid: "a/b") }
    }

    @Test func fileHelpersEncryptAndDecryptAtomically() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let created = try Fixtures.newKey()
        let note = root.appendingPathComponent("Hesla k Wi-Fi.md")
        try Data("tajné".utf8).write(to: note)

        let lockedURL = try LockedFileIO.encryptFile(at: note, to: created.unlocked.publicKey)
        #expect(lockedURL.lastPathComponent == "Hesla k Wi-Fi.md.n62lock")
        #expect(try LockedFileIO.originalURL(for: lockedURL) == note)
        try FileManager.default.removeItem(at: note)

        let session = LockSession(primary: created.unlocked, keyFiles: [created.file])
        let restored = try LockedFileIO.decryptFile(at: lockedURL, with: session)
        #expect(restored == note)
        #expect(try Data(contentsOf: note) == Data("tajné".utf8))
        #expect(throws: LockError.notALockedFileName) { _ = try LockedFileIO.originalURL(for: note) }
        #expect(throws: LockError.self) {
            _ = try LockedFileIO.encryptFile(
                at: root.appendingPathComponent("missing.md"), to: created.unlocked.publicKey)
        }
    }
}
