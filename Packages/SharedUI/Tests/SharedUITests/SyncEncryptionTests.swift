import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The encryption of the vault on the server, driven through the settings (`docs/06-sync.md`, issue 198, part 2):
/// two Macs, one server in memory, which must never see a readable text or name.
@MainActor
@Suite struct SyncEncryptionTests {
    private let plan = "# Plan\nthe codeword is pelican\n"

    @Test func twoMacsSynchronizeThroughAnEncryptedServerThatSeesNothingReadable() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["Projects/Secret plan.md": plan])
        first.service.start()
        _ = try await first.setUpEncryption()
        #expect(first.model.setupError == nil)
        #expect(first.service.isEnabled && first.service.isEncrypted)
        await first.service.syncNow()
        #expect(first.service.failure == nil)
        #expect(first.service.lastReport?.uploaded == ["Projects/Secret plan.md"])

        let second = try EncryptionClient(server: server)
        second.service.start()
        await second.join()
        #expect(second.model.setupError == nil)
        #expect(second.service.isEnabled && second.service.isEncrypted)
        await second.service.syncNow()
        #expect(second.service.failure == nil)
        #expect(
            try String(contentsOf: second.folder.url.appendingPathComponent("Projects/Secret plan.md"), encoding: .utf8)
                == plan)

        // The other way, and a rename: the server learns neither the text nor the names.
        try second.folder.write("Ideas.md", "# Ideas\nsecond mac says marmalade\n")
        await second.service.syncNow()
        await first.service.syncNow()
        #expect(first.folder.exists("Ideas.md"))
        try second.folder.move("Ideas.md", "Better ideas.md")
        await second.service.syncNow()
        await first.service.syncNow()
        #expect(first.folder.exists("Better ideas.md") && !first.folder.exists("Ideas.md"))

        let paths = await server.paths()
        #expect(paths.contains("n62-vault.json"))
        #expect(paths.count == 3)
        for path in paths {
            for word in ["Secret", "plan", "Projects", "Ideas", "Better", "ideas", ".md"] {
                #expect(!path.contains(word), "\(path) shows \(word)")
            }
            let data = try #require(await server.data(path))
            for word in ["pelican", "marmalade", "codeword", "# Plan"] { #expect(!contains(data, word)) }
        }
    }

    @Test func aWrongPasswordIsRefusedWithoutChangingAnything() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        _ = try await first.setUpEncryption()
        await first.service.syncNow()
        let before = await server.snapshot

        let second = try EncryptionClient(server: server, files: ["Mine.md": "# Mine\n"])
        second.service.start()
        await second.begin()
        await second.model.setEnabled(true)
        // The server is encrypted and this Mac has no key: the form asks for the password, nothing else happens.
        #expect(second.model.encryptionStep == .needsPassword)
        #expect(!second.service.isEnabled)
        second.model.encryptionPassword = otherVaultPassword
        await second.model.setEnabled(true)
        #expect(second.model.setupError == .encryption(.wrongPassword))
        #expect(!second.service.isEnabled && !second.service.isEncrypted)
        #expect(try await second.storedKey() == nil)
        #expect(await server.snapshot == before)
        #expect(!second.folder.exists("A.md"))
        #expect(
            try String(contentsOf: second.folder.url.appendingPathComponent("Mine.md"), encoding: .utf8) == "# Mine\n")

        // The first Mac is not harmed, and the right password still works.
        await first.service.syncNow()
        #expect(first.service.failure == nil)
        second.model.encryptionPassword = testVaultPassword
        await second.model.setEnabled(true)
        #expect(second.model.setupError == nil)
        #expect(second.service.isEnabled)
        await second.service.syncNow()
        #expect(second.folder.exists("A.md"))
    }

    @Test func aPlainClientNeverWritesToAnEncryptedServer() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        _ = try await first.setUpEncryption()
        await first.service.syncNow()
        let before = await server.snapshot

        // An account that does not know the server is encrypted (set up by an older version, or by hand).
        let plain = try EncryptionClient(server: server, files: ["Leak.md": "# readable\n"])
        var account = SyncAccount(kind: .webDAV, isEnabled: true, webDAVURL: "https://example.test/dav/")
        account = try await plain.backend.probe(account, secret: testSecret)
        account.isEnabled = true
        try plain.service.accounts.save(account, vault: plain.vault.id)
        try await plain.stores.setSecret(testSecret, for: plain.vault.id)
        let service = SyncService(
            vault: plain.vault,
            services: SyncServices(
                accounts: plain.service.accounts, credentials: plain.stores, backend: plain.backend,
                keys: plain.keys, encryption: fastEncryption, schedule: fastSchedule))
        service.start()
        await service.syncNow()
        #expect(service.failure?.kind == .passwordRequired)
        #expect(await server.snapshot == before)
        service.stop()
    }

    @Test func anEncryptedAccountWithoutAKeyAsksForThePasswordAndWritesNothing() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        _ = try await first.setUpEncryption()
        await first.service.syncNow()
        let before = await server.snapshot

        try await first.keys.removeKey(account: first.vault.id.uuidString.lowercased())
        first.service.stop()
        first.service.start()
        await first.service.syncNow()
        #expect(first.service.failure?.kind == .passwordRequired)
        #expect(await server.snapshot == before)

        // The password brings the key back and the synchronization goes on.
        first.model.encryptionPassword = testVaultPassword
        await first.model.unlock()
        #expect(first.model.setupError == nil)
        #expect(first.service.isEnabled)
        await first.service.syncNow()
        #expect(first.service.failure == nil)
        #expect(try await first.storedKey() != nil)
    }

    @Test func encryptionCanOnlyBeSetUpOnAnEmptyServer() async throws {
        let server = InMemoryRemoteServer()
        _ = await server.put("old.md", "# readable already\n")
        let before = await server.snapshot
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        #expect(client.model.setupError == .encryption(.serverNotEmpty))
        #expect(!client.service.isEnabled && !client.service.isEncrypted)
        #expect(client.model.encryptionStep == .idle)
        #expect(try await client.storedKey() == nil)
        #expect(await server.snapshot == before)
    }

    @Test func theNewPasswordIsChecked() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        await client.begin()

        client.typeNewPassword("short")
        await client.model.setEnabled(true)
        #expect(client.model.setupError == .encryption(.weakPassword))

        client.typeNewPassword("aaaaaaaaaaaaaaaa")
        await client.model.setEnabled(true)
        #expect(client.model.setupError == .encryption(.weakPassword))

        client.typeNewPassword()
        client.model.encryptionPasswordRepeat = otherVaultPassword
        await client.model.setEnabled(true)
        #expect(client.model.setupError == .encryption(.passwordsDiffer))

        client.typeNewPassword(understands: false)
        await client.model.setEnabled(true)
        #expect(client.model.setupError == .encryption(.lossNotAcknowledged))

        // Nothing reached the server and the vault key does not exist.
        #expect(await server.paths().isEmpty)
        #expect(!client.service.isEncrypted && !client.service.isEnabled)
        #expect(try await client.storedKey() == nil)
    }

    @Test func theSynchronizationWaitsUntilTheRecoveryKeyIsConfirmed() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        guard case .recoveryKey(let recovery) = client.model.encryptionStep else { throw EncryptionSetupFailure() }
        #expect(recovery.words.count == 24)
        // The vault exists, but nothing is uploaded and the synchronization is off until the user says they saved it.
        #expect(client.service.isEncrypted && !client.service.isEnabled)
        #expect(await server.paths() == ["n62-vault.json"])
        #expect(client.model.encryptionPassword.isEmpty && client.model.encryptionPasswordRepeat.isEmpty)
        await client.model.confirmRecoveryKeySaved()
        #expect(client.service.isEnabled)
        await client.service.syncNow()
        #expect(await server.paths().count == 2)
    }

    @Test func thePasswordCanBeChangedAndRecoveredWithTheRecoveryKey() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        let recovery = try await first.setUpEncryption()
        await first.service.syncNow()

        // The wrong current password changes nothing; the right one changes only the header.
        #expect(
            !(await first.model.changePassword(
                current: otherVaultPassword, new: "new-password-for-the-vault", repeated: "new-password-for-the-vault"))
        )
        #expect(first.model.setupError == .encryption(.wrongPassword))
        #expect(
            await first.model.changePassword(
                current: testVaultPassword, new: "new-password-for-the-vault", repeated: "new-password-for-the-vault"))
        await first.service.syncNow()
        #expect(first.service.failure == nil)

        // Another Mac: the old password is gone, the new one opens the vault.
        let second = try EncryptionClient(server: server)
        second.service.start()
        await second.join(password: testVaultPassword)
        #expect(second.model.setupError == .encryption(.wrongPassword))
        await second.join(password: "new-password-for-the-vault")
        #expect(second.model.setupError == nil)
        await second.service.syncNow()
        #expect(second.folder.exists("A.md"))

        // A third one forgot the password: the recovery key opens the vault and sets another.
        let third = try EncryptionClient(server: server)
        third.service.start()
        await third.begin()
        await third.model.apply(enable: false)
        #expect(
            !(await third.model.recover(
                phrase: "abandon abandon abandon", newPassword: "recovered-password-vault",
                repeated: "recovered-password-vault")))
        #expect(third.model.setupError == .encryption(.invalidRecoveryKey))
        #expect(
            await third.model.recover(
                phrase: recovery.phrase, newPassword: "recovered-password-vault", repeated: "recovered-password-vault"))
        #expect(third.service.isEncrypted)
        third.model.encryptServer = true
        await third.model.setEnabled(true)
        await third.service.syncNow()
        #expect(third.folder.exists("A.md"))
    }

    @Test func aRenewedRecoveryKeyReplacesTheOldOne() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        let old = try await client.setUpEncryption()
        await client.model.renewRecoveryKey()
        guard case .recoveryKey(let renewed) = client.model.encryptionStep else { throw EncryptionSetupFailure() }
        #expect(renewed != old)
        await client.model.confirmRecoveryKeySaved()
        #expect(client.service.isEnabled)

        let other = try EncryptionClient(server: server)
        await other.begin()
        await other.model.apply(enable: false)
        #expect(
            !(await other.model.recover(
                phrase: old.phrase, newPassword: "recovered-password-vault", repeated: "recovered-password-vault")))
        #expect(other.model.setupError == .encryption(.wrongRecoveryKey))
        #expect(
            await other.model.recover(
                phrase: renewed.phrase, newPassword: "recovered-password-vault", repeated: "recovered-password-vault"))
    }

    @Test func forgettingTheCredentialsForgetsTheKeyAndTheEncryptionOfTheAccount() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        _ = try await client.setUpEncryption()
        #expect(try await client.storedKey() != nil)
        try await client.service.removeCredentials()
        #expect(!client.service.isEnabled && !client.service.isEncrypted)
        #expect(try await client.storedKey() == nil)
        // The server is untouched: its data stay encrypted.
        #expect(await server.paths() == ["n62-vault.json"])
    }

    @Test func anotherServerIsAnotherVaultAndTheKeyOfTheOldOneGoes() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        _ = try await client.setUpEncryption()
        client.model.webDAVURL = "https://example.test/other/"
        await client.model.apply()
        #expect(client.service.account.webDAVURL == "https://example.test/other/")
        // The account stays encrypted (nothing silently turns into a plain one), the old key is gone.
        #expect(client.service.isEncrypted)
        #expect(try await client.storedKey() == nil)
    }

    @Test func anAccountFileWithoutTheFlagIsNotEncrypted() throws {
        let json = Data(
            """
            {"kind":"webDAV","isEnabled":true,"webDAVURL":"https://example.test/dav/","s3Endpoint":"","s3Region":"",\
            "s3Bucket":"","s3Prefix":"","s3PathStyle":true}
            """.utf8)
        let account = try JSONDecoder().decode(SyncAccount.self, from: json)
        #expect(!account.isEncrypted)
    }

    @Test func nothingSecretIsLeftInFilesDefaultsOrDescriptions() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        let recovery = try await first.setUpEncryption()
        await first.service.syncNow()
        let second = try EncryptionClient(server: server)
        second.service.start()
        await second.join()
        await second.service.syncNow()
        _ = await second.model.changePassword(current: otherVaultPassword, new: "x", repeated: "y")

        let key = try #require(try await first.storedKey())
        var secrets = [testVaultPassword, otherVaultPassword, recovery.phrase, "correct-horse-battery"]
        secrets.append(recovery.words.prefix(3).joined(separator: " "))
        let keyBytes = key.exportedBytes()
        let encodings = [keyBytes.base64EncodedString(), keyBytes.map { String(format: "%02x", $0) }.joined()]

        // Every file the app wrote outside the vault.
        var scanned = 0
        for client in [first, second] {
            let found = FileManager.default.enumerator(at: client.support.url, includingPropertiesForKeys: nil)
            let files = (found?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
            for file in files {
                let data = try Data(contentsOf: file)
                scanned += 1
                for secret in secrets { #expect(!contains(data, secret), "\(file.lastPathComponent) holds a secret") }
                for encoding in encodings { #expect(!contains(data, encoding)) }
                #expect(data.range(of: keyBytes) == nil)
            }
        }
        #expect(scanned >= 2)

        // The preferences of the app, and everything the app would print about the state.
        let defaults = UserDefaults.standard.dictionaryRepresentation().map { "\($0)" }.joined(separator: "\n")
        var descriptions = [
            defaults, String(describing: key), String(reflecting: key), String(describing: first.service.account),
        ]
        descriptions.append(String(describing: first.service.failure))
        descriptions.append(String(describing: first.model.setupError))
        descriptions.append(String(describing: second.model.setupError))
        descriptions.append(String(describing: first.model.encryptionStep))
        descriptions.append(String(describing: SyncFailure(SyncSetupError.encryption(.wrongPassword))))
        descriptions.append(String(describing: SyncFailure(VaultEncryptionError.corrupted(path: "A.md"))))
        for text in descriptions {
            for secret in secrets { #expect(!text.contains(secret)) }
            for encoding in encodings { #expect(!text.contains(encoding)) }
        }
    }
}
