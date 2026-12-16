import Foundation
import Testing

@testable import SyncKit

/// The cipher of a server that holds the vault key (`docs/adr/0008-sifrovany-prenos-note62d.md`): it speaks the
/// format of `EncryptedSyncAdapter`, in both directions, and checks the headers a client wants to store.
@Suite struct VaultTransportTests {
    @Test func whatTheAdapterWritesOpensAndWhatTheCipherSealsReads() async throws {
        let server = InMemoryRemoteServer()
        let made = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        let raw = InMemorySyncAdapter(server: server)
        _ = try await raw.write(VaultHeader.fileName, data: try made.header.encoded(), condition: .createOnly)
        let adapter = try await VaultEncryption.unlock(raw, key: made.key, configuration: fastEncryption)
        let cipher = try VaultTransportCipher(key: made.key, header: made.header, policy: fastEncryption.policy)

        // Client to server: the server finds the file under the name it computes and opens it.
        _ = try await adapter.write("Složka/Tajná poznámka.md", data: Data("text".utf8), condition: .createOnly)
        let token = try cipher.encryptPath("Složka/Tajná poznámka.md")
        let stored = try await raw.read(token)
        let opened = try cipher.open(stored.data, path: "Složka/Tajná poznámka.md")
        #expect(opened == Data("text".utf8))
        let path = try cipher.decryptPath(token)
        #expect(path == "Složka/Tajná poznámka.md")
        // Bound to the path.
        #expect(throws: VaultEncryptionError.self) { _ = try cipher.open(stored.data, path: "Složka/Jiná.md") }

        // Server to client: what the cipher seals under a name opens in the adapter.
        let sealed = try cipher.seal(Data("od serveru".utf8), path: "Nová.md")
        #expect(Int64(sealed.count) == Int64("od serveru".utf8.count) + VaultTransportCipher.fileOverhead)
        _ = try await raw.write(try cipher.encryptPath("Nová.md"), data: sealed, condition: .createOnly)
        let read = try await adapter.read("Nová.md")
        #expect(read.data == Data("od serveru".utf8))
        // A new salt every time, the same name every time.
        let again = try cipher.seal(Data("od serveru".utf8), path: "Nová.md")
        #expect(again != sealed)
        let first = try cipher.encryptPath("Nová.md")
        let second = try cipher.encryptPath("Nová.md")
        #expect(first == second)
    }

    @Test func aPathThatIsNotInNFCOrNotOurNameIsRefused() throws {
        let made = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        let other = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        let cipher = try VaultTransportCipher(key: made.key, header: made.header, policy: fastEncryption.policy)
        let foreign = try VaultTransportCipher(key: other.key, header: other.header, policy: fastEncryption.policy)
        #expect(throws: VaultEncryptionError.self) { _ = try cipher.encryptPath("Pla\u{0301}n.md") }
        let token = try foreign.encryptPath("Plán.md")
        #expect(throws: VaultEncryptionError.self) { _ = try cipher.decryptPath(token) }
        #expect(throws: VaultEncryptionError.self) { _ = try cipher.decryptPath("") }
        // The key must belong to the header.
        #expect(throws: VaultEncryptionError.keyDoesNotMatch) {
            _ = try VaultTransportCipher(key: other.key, header: made.header)
        }
    }

    @Test func aReplacementHeaderMustBeTheSameVaultWithinTheLimits() throws {
        let made = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        let other = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        let cipher = try VaultTransportCipher(key: made.key, header: made.header, policy: fastEncryption.policy)

        // A password change of the same vault is accepted.
        var changed = made.header
        try changed.setPassword(
            "another password", for: made.key, nonce: Data(repeating: 7, count: 12),
            kdf: fastEncryption.passwordKDF(salt: Data(repeating: 9, count: 16)),
            policy: fastEncryption.policy)
        let accepted = try cipher.acceptedReplacement(try changed.encoded())
        #expect(accepted.vaultID == made.header.vaultID)

        #expect(throws: VaultEncryptionError.vaultChanged) {
            _ = try cipher.acceptedReplacement(try other.header.encoded())
        }
        var wrongCheck = made.header
        wrongCheck.keyCheck = other.header.keyCheck
        #expect(throws: VaultEncryptionError.vaultChanged) {
            _ = try cipher.acceptedReplacement(try wrongCheck.encoded())
        }
        var cheap = made.header
        cheap.kdf.iterations = 0
        #expect(throws: VaultEncryptionError.kdfParametersOutOfRange) {
            _ = try cipher.acceptedReplacement(try cheap.encoded())
        }
        var unknown = made.header
        unknown.kdf.alg = "scrypt"
        #expect(throws: VaultEncryptionError.unsupportedKDF("scrypt")) {
            _ = try cipher.acceptedReplacement(try unknown.encoded())
        }
        var pbkdf2 = made.header
        pbkdf2.kdf = .init(alg: "PBKDF2-HMAC-SHA256", iterations: 600_000, salt: Data(repeating: 9, count: 16))
        #expect(throws: VaultEncryptionError.unsupportedKDF("PBKDF2-HMAC-SHA256")) {
            _ = try cipher.acceptedReplacement(try pbkdf2.encoded())
        }
        // The server must neither weaken nor inflate the Argon2id costs, nor drop the fields.
        let standard = try VaultTransportCipher(key: made.key, header: made.header, policy: .standard)
        let hostileEdits: [(String, (inout VaultHeader) -> Void)] = [
            ("too little memory", { $0.kdf.memoryKiB = 8 }),
            ("too much memory", { $0.kdf.memoryKiB = 1 << 30 }),
            ("one pass", { $0.kdf.iterations = 1 }),
            ("a thousand passes", { $0.kdf.iterations = 1000 }),
            ("too many lanes", { $0.kdf.parallelism = 64 }),
            ("no lanes", { $0.kdf.parallelism = 0 }),
            ("no memory field", { $0.kdf.memoryKiB = nil }),
            ("no lanes field", { $0.kdf.parallelism = nil }),
            ("a short salt", { $0.kdf.salt = Data(repeating: 1, count: 8) }),
        ]
        for (label, edit) in hostileEdits {
            var hostile = made.header
            edit(&hostile)
            // The standard policy refuses every one of them (the test header itself is below its minimum memory).
            #expect(throws: VaultEncryptionError.kdfParametersOutOfRange, "\(label), standard policy") {
                _ = try standard.acceptedReplacement(try hostile.encoded())
            }
        }
        var inflated = made.header
        inflated.kdf.memoryKiB = 1 << 30
        #expect(throws: VaultEncryptionError.kdfParametersOutOfRange) {
            _ = try cipher.acceptedReplacement(try inflated.encoded())
        }
        #expect(throws: VaultEncryptionError.self) { _ = try cipher.acceptedReplacement(Data("{}".utf8)) }
    }

    @Test func theOwnerCanWrapTheSameKeyAgainWithANewPasswordAndRecoveryKey() throws {
        let made = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        let again = try VaultEncryption.rewrapped(
            made.header, key: made.key, newPassword: "another password", configuration: fastEncryption)
        #expect(again.header.vaultID == made.header.vaultID)
        #expect(again.header != made.header)
        let opened = try again.header.unlock(password: "another password", policy: fastEncryption.policy)
        #expect(opened.exportedBytes() == made.key.exportedBytes())
        #expect(throws: VaultEncryptionError.wrongPassword) {
            _ = try again.header.unlock(password: testPassword, policy: fastEncryption.policy)
        }
        let phrase = try #require(again.recoveryPhrase)
        #expect(phrase != made.recoveryPhrase)
        let recovery = try #require(again.recoveryKey)
        let byRecovery = try again.header.unlock(recoveryKey: recovery)
        #expect(byRecovery.exportedBytes() == made.key.exportedBytes())
        let stranger = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        #expect(throws: VaultEncryptionError.keyDoesNotMatch) {
            _ = try VaultEncryption.rewrapped(
                made.header, key: stranger.key, newPassword: "x", configuration: fastEncryption)
        }
    }
}
