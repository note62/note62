import Foundation
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// `note62d encryption init|status|disable` and the configuration of the key file (ADR 0008).
struct EncryptedTransportCommandsTests {
    private let password = "correct horse Příliš"

    private func rights(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func files(_ env: Env) throws -> TransportFiles {
        let opened = try NoteServer.openedVault(env.server.configuration, named: nil)
        return TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
    }

    private func restarted(_ env: Env) throws -> NoteServer {
        var hooks = NoteServer.Hooks()
        hooks.encryptionPolicy = cheapEncryption.policy
        return try NoteServer(configuration: env.server.configuration, extraTools: [], log: { _ in }, hooks: hooks)
    }

    @Test func initOnAServerWithDataKeepsTheDataReadableAndEncryptsWhatTheClientsSee() async throws {
        let env = try await Env()
        let before = try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8)
        let created = try EncryptionCommands.initialize(
            configuration: env.server.configuration, password: password, encryption: cheapEncryption)

        // Twenty-four words, once; the notes are as they were.
        #expect(created.recoveryPhrase.split(separator: " ").count == 24)
        let after = try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8)
        #expect(after == before)

        // The files are those of the owner only, and not in the vault.
        let place = try files(env)
        let keyRights = try rights(place.keyFile)
        let headerRights = try rights(place.header)
        #expect(keyRights == 0o600)
        #expect(headerRights == 0o600)
        let vaultPath = env.root.standardizedFileURL.path
        #expect(!place.keyFile.standardizedFileURL.path.hasPrefix(vaultPath + "/"))
        #expect(!place.header.standardizedFileURL.path.hasPrefix(vaultPath + "/"))
        // The key file holds the key, not the password; the password is nowhere.
        let keyText = try String(contentsOf: place.keyFile, encoding: .utf8)
        #expect(!keyText.contains(password))
        let headerText = try String(contentsOf: place.header, encoding: .utf8)
        #expect(
            !headerText.contains(password)
                && !headerText.contains(keyText.trimmingCharacters(in: .whitespacesAndNewlines)))

        // After a restart the server presents the encrypted store, and the existing notes are in it.
        let server = try restarted(env)
        try await server.synchronize()
        try await server.makeApplication().test(.router) { client in
            let device = try await TransportDevice(client, name: "Mac")
            let report = try await device.sync()
            #expect(
                Set(report.downloaded.map { $0.precomposedStringWithCanonicalMapping }) == ["Plán.md", "Ostatní.md"])
            let text = await device.local.text("Plán.md")
            #expect(text == before)
        }

        let status = try EncryptionCommands.status(
            configuration: env.server.configuration, encryption: cheapEncryption)
        #expect(status.first == "Encrypted transport: on")
        #expect(status.contains { $0.hasPrefix("Recovery key: set") })
        #expect(!status.joined().contains(keyText.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func initRefusesWhatWouldOverwriteOrWeaken() async throws {
        let env = try await Env()
        let place = try files(env)
        // A short password is refused and nothing is made.
        #expect(throws: ConfigurationError.self) {
            _ = try EncryptionCommands.initialize(
                configuration: env.server.configuration, password: "short", encryption: cheapEncryption)
        }
        #expect(!FileManager.default.fileExists(atPath: place.header.path))
        #expect(!FileManager.default.fileExists(atPath: place.keyFile.path))

        // A file in the place of the key is not overwritten, and no header is made.
        try FileManager.default.createDirectory(at: place.directory, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: place.keyFile)
        #expect(throws: ConfigurationError.self) {
            _ = try EncryptionCommands.initialize(
                configuration: env.server.configuration, password: password, encryption: cheapEncryption)
        }
        #expect(!FileManager.default.fileExists(atPath: place.header.path))
        let kept = try String(contentsOf: place.keyFile, encoding: .utf8)
        #expect(kept == "mine")
        try FileManager.default.removeItem(at: place.keyFile)

        // Twice is refused as well.
        _ = try EncryptionCommands.initialize(
            configuration: env.server.configuration, password: password, encryption: cheapEncryption)
        #expect(throws: ConfigurationError.self) {
            _ = try EncryptionCommands.initialize(
                configuration: env.server.configuration, password: password, encryption: cheapEncryption)
        }
    }

    @Test func theKeyFileMayLiveElsewhereAndOutsideOfTheVaultOnly() async throws {
        let env = try await Env()
        var configuration = env.server.configuration
        let elsewhere = env.base.appendingPathComponent("secrets/vault.key")
        configuration.vaults[0].encryptionKeyFile = elsewhere.path
        _ = try EncryptionCommands.initialize(
            configuration: configuration, password: password, encryption: cheapEncryption)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
        let defaultKeyFile = try files(env).keyFile
        #expect(!FileManager.default.fileExists(atPath: defaultKeyFile.path))
        // A server started with that configuration is encrypted, and locked when the file is gone.
        let server = try NoteServer(
            configuration: configuration, extraTools: [], log: { _ in }, hooks: hooksWithPolicy())
        try await server.makeApplication().test(.router) { client in
            let ready = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(ready.status.code == 207)
        }
        try FileManager.default.removeItem(at: elsewhere)
        let locked = try NoteServer(
            configuration: configuration, extraTools: [], log: { _ in }, hooks: hooksWithPolicy())
        try await locked.makeApplication().test(.router) { client in
            let refused = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(refused.status == .serviceUnavailable)
        }
    }

    private func hooksWithPolicy() -> NoteServer.Hooks {
        var hooks = NoteServer.Hooks()
        hooks.encryptionPolicy = cheapEncryption.policy
        return hooks
    }

    @Test func disableGivesBackThePlainServer() async throws {
        let env = try await Env()
        let created = try EncryptionCommands.initialize(
            configuration: env.server.configuration, password: password, encryption: cheapEncryption)
        let lines = try EncryptionCommands.disable(configuration: env.server.configuration)
        #expect(lines.first?.contains("switched off") == true)
        #expect(!FileManager.default.fileExists(atPath: created.keyFile))
        #expect(!FileManager.default.fileExists(atPath: created.headerFile))
        let status = try EncryptionCommands.status(configuration: env.server.configuration)
        #expect(status.first?.hasPrefix("Encrypted transport: off") == true)
        // Run again, it has nothing to do and says so.
        let again = try EncryptionCommands.disable(configuration: env.server.configuration)
        #expect(again.contains { $0.contains("nothing to remove") })

        let server = try restarted(env)
        try await server.makeApplication().test(.router) { client in
            let listing = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(String(buffer: listing.body).contains("Pl%C3%A1n.md"))
        }
    }

    @Test func thePasswordIsTheLineWithoutItsLineFeed() {
        #expect(EncryptionCommands.password(from: Data("secret phrase here\n".utf8)) == "secret phrase here")
        #expect(EncryptionCommands.password(from: Data("secret phrase here\r\n".utf8)) == "secret phrase here")
        #expect(EncryptionCommands.password(from: Data("secret phrase here".utf8)) == "secret phrase here")
        #expect(EncryptionCommands.password(from: Data(" spaces stay \n\n".utf8)) == " spaces stay \n")
    }

    // MARK: Configuration

    @Test func theConfigurationNamesTheKeyFileAndKeepsItOutOfTheVault() throws {
        let single = try ServerConfiguration.parse(
            fileText: """
                [vault]
                path = "/data/vault"
                [encryption]
                key_file = "/run/secrets/vault-key"
                """)
        #expect(single.vaults[0].encryptionKeyFile == "/run/secrets/vault-key")
        let fromEnvironment = try ServerConfiguration.parse(
            fileText: nil, environment: ["NOTE62D_VAULT": "/data/vault", "NOTE62D_ENCRYPTION_KEY_FILE": "/run/k"])
        #expect(fromEnvironment.vaults[0].encryptionKeyFile == "/run/k")
        let several = try ServerConfiguration.parse(
            fileText: """
                [[vaults]]
                name = "work"
                path = "/data/work"
                encryption_key_file = "/run/secrets/work-key"
                """)
        #expect(several.vaults[0].encryptionKeyFile == "/run/secrets/work-key")

        for inside in ["/data/vault/key", "/data/vault/sub/../key"] {
            #expect(throws: ConfigurationError.self) {
                _ = try ServerConfiguration.parse(
                    fileText: "[vault]\npath = \"/data/vault\"\n[encryption]\nkey_file = \"\(inside)\"\n")
            }
        }
        // A key file of one vault inside another vault is refused too.
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: """
                    [[vaults]]
                    name = "a"
                    path = "/data/a"
                    encryption_key_file = "/data/b/key"
                    [[vaults]]
                    name = "b"
                    path = "/data/b"
                    """)
        }
        // `[encryption]` belongs to the vault of `[vault]`; with only `[[vaults]]` it has no vault to belong to.
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: "[[vaults]]\nname = \"a\"\npath = \"/data/a\"\n[encryption]\nkey_file = \"/k\"\n")
        }
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: "[vault]\npath = \"/data/vault\"\n[encryption]\nunknown = true\n")
        }
    }
}
