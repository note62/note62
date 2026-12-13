import Foundation
import HTTPTypes
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// What keeps the encrypted transport from failing open or being turned against its owner (ADR 0008): the required
/// mode, the history of the header, the isolated probe, the names that cannot be listed, the concurrency limit.
struct EncryptedTransportHardeningTests {
    private let longName = String(repeating: "x", count: 200) + ".md"

    private func plainAdapter(_ client: any TestClientProtocol) async throws -> WebDAVAdapter {
        let transport = InProcessTransport(client: client)
        let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
        let profile = try await WebDAVAdapter.probe(
            baseURL: transportURL, credentials: credentials, transport: transport, sleep: { _ in })
        return WebDAVAdapter(baseURL: transportURL, credentials: credentials, profile: profile, transport: transport)
    }

    // MARK: A: the mode is never decided by a missing file alone

    @Test func aRequiredServerWithoutItsHeaderIsLockedAndNeverPlain() async throws {
        let log = OpsLog()
        let setup = try await EncryptedEnv(
            adjust: { $0.vaults[0].encryptionRequired = true }, log: { log.add($0) },
            tamper: { try FileManager.default.removeItem(at: $0.header) })
        try await setup.env.run { client in
            for path in ["Plán.md", "", VaultHeader.fileName] {
                let response = try await rawRequest(client, .get, path)
                #expect(response.status == .serviceUnavailable, "\(path)")
                #expect(!String(buffer: response.body).contains("Žlutoučký"))
            }
            let listing = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(listing.status == .serviceUnavailable)
        }
        #expect(lines(log).contains("ENCRYPTED TRANSPORT LOCKED"))
        let status = try EncryptionCommands.status(
            configuration: setup.env.server.configuration, encryption: cheapEncryption)
        #expect(status.contains { $0.contains("LOCKED") })
        #expect(status.contains { $0.hasPrefix("Required: yes") })
    }

    @Test func aStateFolderThatIsGoneLocksARequiredServer() async throws {
        let setup = try await EncryptedEnv(
            adjust: { $0.vaults[0].encryptionRequired = true }, unmarked: true,
            tamper: { try FileManager.default.removeItem(at: $0.directory) })
        try await setup.env.run { client in
            let response = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(response.status == .serviceUnavailable)
        }
    }

    @Test func aConfiguredKeyFileMeansRequired() {
        var entry = VaultConfiguration(name: "v", path: "/data/v")
        #expect(!entry.requiresEncryption)
        entry.encryptionKeyFile = "/run/secrets/key"
        #expect(entry.requiresEncryption)
        entry.encryptionKeyFile = nil
        entry.encryptionRequired = true
        #expect(entry.requiresEncryption)
    }

    @Test func aServerThatIsNotRequiredToEncryptServesPlainAndAnEncryptedClientRefusesIt() async throws {
        var key: VaultKey?
        let setup = try await EncryptedEnv(
            unmarked: true,
            tamper: { files in
                key = try TransportKeyFile.read(from: files.keyFile)
                try FileManager.default.removeItem(at: files.header)
            })
        let remembered = try #require(key)
        try await setup.env.run { client in
            let listing = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(listing.status.code == 207)
            // The account of a device that was encrypted holds the key: it does not talk to a plain server.
            let remote = try await plainAdapter(client)
            await #expect(throws: VaultEncryptionError.remoteNotEncrypted) {
                _ = try await VaultEncryption.unlock(remote, key: remembered, configuration: cheapEncryption)
            }
            await #expect(throws: VaultEncryptionError.remoteNotEncrypted) {
                _ = try await VaultEncryption.unlock(
                    remote, password: transportPassword, configuration: cheapEncryption)
            }
        }
    }

    @Test func aHeaderThatCannotBeUsedLocksTheServerEvenWhenNothingIsRequired() async throws {
        // A directory where the header should be: it is there, but it is not a header, and not "no header".
        let setup = try await EncryptedEnv(tamper: { files in
            try FileManager.default.removeItem(at: files.header)
            try FileManager.default.createDirectory(at: files.header, withIntermediateDirectories: false)
        })
        try await setup.env.run { client in
            let response = try await rawRequest(client, .get, "Plán.md")
            #expect(response.status == .serviceUnavailable)
        }
    }

    @Test func aMissingFileIsToldFromOneThatCannotBeExamined() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("presence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("file")
        try Data("x".utf8).write(to: file)
        guard case .missing = Presence.of(base.appendingPathComponent("nothing")) else {
            Issue.record("a name that does not exist is missing")
            return
        }
        guard case .present = Presence.of(file) else {
            Issue.record("a file is present")
            return
        }
        // Whatever is not "not there" (rights, a stale mount) is reported as unreadable, never as missing.
        let loaded = TransportMode.load(
            TransportFiles(state: base, keyFile: nil), settings: TransportSettings(required: true))
        guard case .locked = loaded else {
            Issue.record("a required mode without a header is locked")
            return
        }
    }

    // MARK: B: the header cannot be rolled back or lost

    @Test func theOriginalHeaderAndTheHistoryAreKeptAndAStoredHeaderIsNotTakenAgain() async throws {
        let setup = try await EncryptedEnv()
        let first = "a second long password"
        let second = "a third long password!"
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let original = try Data(contentsOf: setup.files.header)
            try await VaultEncryption.changePassword(
                on: mac.remote, from: transportPassword, to: first, configuration: cheapEncryption)
            try await VaultEncryption.changePassword(
                on: mac.remote, from: first, to: second, configuration: cheapEncryption)
            // An intermediary puts the first header back (it has seen it): refused, the owner's one stays.
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let replay = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: original)
            #expect(replay.status == .conflict)
            let kept = try Data(contentsOf: setup.files.original)
            #expect(kept == original)
            let history = try FileManager.default.contentsOfDirectory(atPath: setup.files.history.path)
            #expect(history.count == 2)
            // The device keeps working with what the server holds now.
            let phone = try await TransportDevice(client, name: "Phone", password: second)
            _ = try await phone.sync()
        }
    }

    @Test func theHistoryIsLimited() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            var current = transportPassword
            for index in 0..<(TransportHeader.historyLimit + 3) {
                let next = "a long password number \(index)"
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: current, to: next, configuration: cheapEncryption)
                current = next
            }
            let history = try FileManager.default.contentsOfDirectory(atPath: setup.files.history.path)
            #expect(history.count == TransportHeader.historyLimit)
        }
    }

    @Test func theOwnerChangesThePasswordAtTheServerWhileItRuns() async throws {
        let setup = try await EncryptedEnv()
        let fresh = "the owner's new password"
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            try await mac.sync()
            let phrase = try EncryptionCommands.changePassword(
                configuration: setup.env.server.configuration, newPassword: fresh, encryption: cheapEncryption)
            #expect(phrase.split(separator: " ").count == 24)
            // No restart: the server reads the header it hands out from the file.
            await #expect(throws: VaultEncryptionError.wrongPassword) {
                _ = try await TransportDevice(client, name: "Old", password: transportPassword)
            }
            let phone = try await TransportDevice(client, name: "Phone", password: fresh)
            _ = try await phone.sync()
            // The data is untouched: the device that holds the key goes on.
            await mac.edit("Po změně.md", "Text\n")
            try await mac.sync()
            let written = try? String(
                contentsOf: setup.env.root.appendingPathComponent("Po změně.md"), encoding: .utf8)
            #expect(written == "Text\n")
        }
        let history = try FileManager.default.contentsOfDirectory(atPath: setup.files.history.path)
        #expect(history.count == 1)
        #expect(throws: ConfigurationError.self) {
            _ = try EncryptionCommands.changePassword(
                configuration: setup.env.server.configuration, newPassword: "short", encryption: cheapEncryption)
        }
    }

    @Test func aServerThatTakesNoHeaderOverTheNetworkRefusesIt() async throws {
        let setup = try await EncryptedEnv(adjust: { $0.vaults[0].encryptionHeaderWrites = false })
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let before = try Data(contentsOf: setup.files.header)
            await #expect(throws: (any Error).self) {
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: transportPassword, to: "another long password",
                    configuration: cheapEncryption)
            }
            let after = try Data(contentsOf: setup.files.header)
            #expect(after == before)
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let direct = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: before)
            #expect(direct.status == .forbidden)
            // Reading the header and syncing go on.
            try await mac.sync()
        }
    }

    // MARK: C, D, G: answers

    @Test func theAnswerOfALockedServerNamesNoPathAndTheLogDoes() async throws {
        let log = OpsLog()
        let setup = try await EncryptedEnv(
            log: { log.add($0) }, tamper: { try FileManager.default.removeItem(at: $0.keyFile) })
        try await setup.env.run { client in
            for (method, path) in [(HTTPRequest.Method.get, "Plán.md"), (.options, ""), (.get, VaultHeader.fileName)] {
                let response = try await rawRequest(client, method, path)
                #expect(response.status == .serviceUnavailable)
                let body = String(buffer: response.body).trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(body == "The encrypted transport is locked.")
                #expect(!body.contains(setup.env.base.path) && !body.contains("/"))
            }
        }
        #expect(lines(log).contains(setup.files.keyFile.path))
    }

    @Test func aWildcardIsNoVersionOfTheHeader() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let stored = try Data(contentsOf: setup.files.header)
            let wildcard = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: "*"], body: stored)
            #expect(wildcard.status == .preconditionRequired)
            let mixed = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: "\"x\", *"], body: stored)
            #expect(mixed.status == .preconditionRequired)
            let after = try Data(contentsOf: setup.files.header)
            #expect(after == stored)
        }
    }

    @Test func theEncryptedModeDoesNotOfferMove() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            for path in ["", "Plán.md", VaultHeader.fileName] {
                let response = try await rawRequest(client, .options, path)
                let allow = response.headers[.allow] ?? ""
                #expect(!allow.contains("MOVE"), "\(path): \(allow)")
            }
        }
    }

    // MARK: E: the probe

    @Test func theProbeOfTheClientWorksAndLeavesNothingInTheVault() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            _ = try await TransportDevice(client, name: "Mac")
            let names = try FileManager.default.contentsOfDirectory(atPath: setup.env.root.path)
            #expect(!names.contains { $0.hasPrefix(".note62-probe-") })
        }
    }

    @Test func onlyTheExactShapeOfTheProbePassesAndNeverIntoTheVault() async throws {
        let setup = try await EncryptedEnv()
        // Something that happens to sit in the vault under such a name is not served readable.
        try Env.write(setup.env.root, ".note62-probe-\(UUID().uuidString.lowercased())/probe.txt", "Žlutoučký")
        try Env.write(setup.env.root, ".note62-probe-notes/Tajné.md", "Žlutoučký")
        let folder = ".note62-probe-\(UUID().uuidString.lowercased())"
        try await setup.env.run { client in
            let unusual = [
                ".note62-probe-notes/Tajné.md", "\(folder)/deep/er/file.txt", "\(folder)/other.md",
                ".note62-probe-\(UUID().uuidString)/probe.txt",  // upper case: not what the client makes
                ".note62-probe-/probe.txt",
            ]
            for path in unusual {
                for method in [HTTPRequest.Method.get, .put, .propfind, .mkcol, .delete] {
                    let response = try await rawRequest(
                        client, method, path, headers: [.depth: "0"], body: Data("Žlutoučký".utf8))
                    #expect(!(200..<300).contains(Int(response.status.code)), "\(method) \(path)")
                    #expect(!String(buffer: response.body).contains("Žlutoučký"), "\(method) \(path)")
                }
            }
            // An oversized body at the right address is refused as well, and nothing lands in the vault.
            let big = try await rawRequest(
                client, .put, "\(folder)/probe.txt", headers: [.ifNoneMatch: "*"],
                body: Data(repeating: 0x61, count: 100_000))
            #expect(!(200..<300).contains(Int(big.status.code)))
            let names = try FileManager.default.contentsOfDirectory(atPath: setup.env.root.path)
            #expect(!names.contains(folder))
            let deep = setup.env.root.appendingPathComponent("\(folder)/deep")
            #expect(!FileManager.default.fileExists(atPath: deep.path))
        }
    }

    // MARK: F: names that cannot be listed

    @Test func aNameTheClientCannotSeeIsLoggedOnceCountedAndShownInTheStatus() async throws {
        let log = OpsLog()
        let secret = "metrics-secret-0123456789abcdef-x"
        let setup = try await EncryptedEnv(
            adjust: {
                $0.monitoring.metrics = true
                $0.monitoring.token = SecretDigest.digest(of: secret)
            }, log: { log.add($0) })
        try Env.write(setup.env.root, longName, "too long")
        try await setup.env.run { client in
            for _ in 0..<3 {
                let listing = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
                #expect(listing.status.code == 207)
            }
            let mentions = log.all.filter { $0.contains(longName) }
            #expect(mentions.count == 1)
            let metrics = try await httpGet(client, "/metrics", [(.authorization, "Bearer \(secret)")])
            #expect(String(buffer: metrics.body).contains("note62d_encryption_unlistable_names{vault=\""))
            #expect(String(buffer: metrics.body).contains("} 1\n"))
        }
        let status = try EncryptionCommands.status(
            configuration: setup.env.server.configuration, encryption: cheapEncryption)
        #expect(status.contains("Names the clients cannot see: 1"))
        #expect(status.contains { $0.contains(longName) })
    }

    // MARK: H: the key file

    @Test func aRelativeKeyFileIsRefused() {
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: "[vault]\npath = \"/data/vault\"\n[encryption]\nkey_file = \"vault.key\"\n")
        }
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: "[[vaults]]\nname = \"a\"\npath = \"/data/a\"\nencryption_key_file = \"keys/a\"\n")
        }
    }

    @Test func theConfigurationTakesRequiredAndHeaderWrites() throws {
        let configuration = try ServerConfiguration.parse(
            fileText: """
                [vault]
                path = "/data/vault"
                [encryption]
                required = true
                header_writes = false
                """)
        #expect(configuration.vaults[0].requiresEncryption)
        #expect(!configuration.vaults[0].encryptionHeaderWrites)
        let environment = try ServerConfiguration.parse(
            fileText: nil,
            environment: [
                "NOTE62D_VAULT": "/data/vault", "NOTE62D_ENCRYPTION_REQUIRED": "1",
                "NOTE62D_ENCRYPTION_HEADER_WRITES": "0",
            ])
        #expect(environment.vaults[0].requiresEncryption)
        #expect(!environment.vaults[0].encryptionHeaderWrites)
        let defaults = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/data/vault\"\n")
        #expect(!defaults.vaults[0].requiresEncryption)
        #expect(defaults.vaults[0].encryptionHeaderWrites)
    }

    // MARK: I: disable while the server runs

    @Test func disableWhileTheServerRunsDoesNotLetAClientMakeAHeader() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let stored = try Data(contentsOf: setup.files.header)
            _ = try EncryptionCommands.disable(configuration: setup.env.server.configuration)
            #expect(!FileManager.default.fileExists(atPath: setup.files.header.path))

            let read = try await rawRequest(client, .get, VaultHeader.fileName)
            #expect(read.status == .serviceUnavailable)
            let put = try await rawRequest(client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: stored)
            #expect(put.status == .serviceUnavailable)
            await #expect(throws: (any Error).self) {
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: transportPassword, to: "another long password",
                    configuration: cheapEncryption)
            }
            // Neither the header nor the history were made again.
            #expect(!FileManager.default.fileExists(atPath: setup.files.header.path))
            #expect(!FileManager.default.fileExists(atPath: setup.files.original.path))
        }
    }

    // MARK: K: the concurrency limit

    @Test func onlyAFewFilesAreSealedOrOpenedAtOnce() async {
        let clock = ManualPatience()
        let gate = CryptoGate(sleep: { await clock.sleep($0) })
        for _ in 0..<CryptoGate.limit {
            let entered = await gate.enter()
            #expect(entered)
        }
        // No place: the fifth waits, and is refused when its patience is over (no real time passes here).
        let refused = Task { await gate.enter() }
        await clock.waitUntilSleeping(1)
        await clock.fire()
        let refusedResult = await refused.value
        #expect(!refusedResult)
        // A place that comes free goes to the one that waits.
        let waiting = Task { await gate.enter() }
        await clock.waitUntilSleeping(2)
        gate.leave()
        let waitingResult = await waiting.value
        #expect(waitingResult)
    }

    // MARK: status, init

    @Test func initKeepsTheFirstHeaderAndPointsOutTheRequiredMode() async throws {
        let env = try await Env()
        let created = try EncryptionCommands.initialize(
            configuration: env.server.configuration, password: transportPassword, encryption: cheapEncryption)
        let header = try Data(contentsOf: URL(fileURLWithPath: created.headerFile))
        let original = try Data(contentsOf: URL(fileURLWithPath: created.originalFile))
        #expect(header == original)
        #expect(EncryptionCommands.requiredHint.contains("required = true"))
        let status = try EncryptionCommands.status(configuration: env.server.configuration, encryption: cheapEncryption)
        #expect(status.contains { $0.hasPrefix("Original header: kept") })
        // `init` marks the vault, so the encryption is required without anything in the configuration.
        #expect(status.contains { $0.hasPrefix("Required: yes") })
        #expect(FileManager.default.fileExists(atPath: created.markFile))
    }
}
