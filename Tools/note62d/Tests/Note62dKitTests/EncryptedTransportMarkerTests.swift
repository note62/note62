import Foundation
import HTTPTypes
import HummingbirdTesting
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

/// A pause that ends when the test says so (no real time passes in the tests of the gate).
actor ManualPatience {
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var registered = 0

    func sleep(_ seconds: TimeInterval) async {
        registered += 1
        await withCheckedContinuation { sleepers.append($0) }
    }

    func fire() {
        let all = sleepers
        sleepers = []
        for sleeper in all { sleeper.resume() }
    }

    func waitUntilSleeping(_ count: Int) async {
        var turns = 0
        while registered < count && turns < 1_000_000 {
            await Task.yield()
            turns += 1
        }
    }
}

/// The mark in the vault, the header that is never taken twice, the commands and the probe folders (ADR 0008).
struct EncryptedTransportMarkerTests {
    private func call(
        _ client: any TestClientProtocol, _ tool: String, _ arguments: [String: JSONValue]
    ) async throws -> String {
        var headers: HTTPFields = [.contentType: "application/json", .accept: "application/json, text/event-stream"]
        headers[.authorization] = "Bearer \(writeSecret)"
        let message = rpc("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
        return try await client.execute(uri: "/mcp", method: .post, headers: headers, body: message) {
            String(buffer: $0.body)
        }
    }

    // MARK: 1: the mark

    @Test func initMarksTheVaultAndALostStateFolderLocksTheServerWithoutAnyConfiguration() async throws {
        let setup = try await EncryptedEnv(tamper: { try FileManager.default.removeItem(at: $0.state) })
        let mark = EncryptionMarker.url(in: setup.env.root)
        #expect(FileManager.default.fileExists(atPath: mark.path))
        #expect(!setup.env.server.configuration.vaults[0].requiresEncryption)
        try await setup.env.run { client in
            for path in ["", "Plán.md", VaultHeader.fileName] {
                let response = try await rawRequest(client, .get, path)
                #expect(response.status == .serviceUnavailable, "\(path)")
                #expect(!String(buffer: response.body).contains("Žlutoučký"))
            }
            let listing = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(listing.status == .serviceUnavailable)
        }
        let status = try EncryptionCommands.status(
            configuration: setup.env.server.configuration, encryption: cheapEncryption)
        #expect(status.contains { $0.hasPrefix("Required: yes") && $0.contains("marked") })
    }

    @Test func theMarkHoldsTheVaultIDAndNothingSecret() async throws {
        let setup = try await EncryptedEnv()
        let text = try String(contentsOf: EncryptionMarker.url(in: setup.env.root), encoding: .utf8)
        let vault = try Vault.open(at: setup.env.root)
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == vault.id.uuidString)
        let key = try String(contentsOf: setup.files.keyFile, encoding: .utf8)
        #expect(!text.contains(key.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func noWayOfTheServerShowsOrChangesTheMark() async throws {
        let setup = try await EncryptedEnv()
        let root = setup.env.root
        let mark = EncryptionMarker.url(in: root)
        let before = try Data(contentsOf: mark)
        let vault = try Vault.open(at: root)

        // The vault itself: no path in the metadata folder, no file of it in the tree.
        #expect(throws: VaultError.self) { _ = try vault.url(for: ".note62/\(EncryptionMarker.fileName)") }
        let tree = try vault.scan()
        #expect(!tree.files.contains { $0.path.contains(EncryptionMarker.fileName) })

        // WebDAV and the log of changes: the store does not know the path and never lists it.
        let store = DAVStore(root: root)
        #expect(!store.isVisible(".note62/\(EncryptionMarker.fileName)"))
        let top = try await store.children(of: ".note62")
        #expect(!top.contains { $0.path.contains(EncryptionMarker.fileName) })
        #expect(DAVStore.components(of: ".note62d/\(EncryptionMarker.fileName)") == nil)

        try await setup.env.run { client in
            // The agents and MCP: they cannot read, write, append to, move or delete it, and no search finds it.
            let path = ".note62/\(EncryptionMarker.fileName)"
            let attempts: [(String, [String: JSONValue])] = [
                ("read_note", ["path": .string(path)]),
                ("create_note", ["path": .string(path), "content": "x"]),
                ("append_to_note", ["path": .string(path), "text": "x"]),
                ("edit_note", ["path": .string(path), "old_text": "a", "new_text": "b"]),
                ("move_note", ["from": .string(path), "to": "Zpráva.md"]),
                ("move_note", ["from": "Plán.md", "to": .string(path)]),
            ]
            for (tool, arguments) in attempts {
                let answer = try await call(client, tool, arguments)
                #expect(!answer.contains(vault.id.uuidString), "\(tool)")
            }
            for query in [vault.id.uuidString, "encryption-required"] {
                let found = try await call(client, "search_notes", ["query": .string(query)])
                #expect(!found.contains(EncryptionMarker.fileName), "\(query)")
            }
            let listed = try await call(client, "list_notes", [:])
            #expect(!listed.contains(EncryptionMarker.fileName))
        }
        let after = try Data(contentsOf: mark)
        #expect(after == before)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Zpráva.md").path))
    }

    @Test func disableRemovesTheMarkAndAServerThatLostItsStateIsPlainAgainOnlyThen() async throws {
        let env = try await Env()
        let created = try EncryptionCommands.initialize(
            configuration: env.server.configuration, password: transportPassword, encryption: cheapEncryption)
        #expect(FileManager.default.fileExists(atPath: created.markFile))
        _ = try EncryptionCommands.disable(configuration: env.server.configuration)
        #expect(!FileManager.default.fileExists(atPath: created.markFile))
        #expect(!EncryptionMarker.isSet(in: env.root))

        // The state folder is gone but the mark is still there: `disable` clears it as well.
        _ = try EncryptionCommands.initialize(
            configuration: env.server.configuration, password: transportPassword, encryption: cheapEncryption)
        let opened = try NoteServer.openedVault(env.server.configuration, named: nil)
        try FileManager.default.removeItem(
            at: TransportFiles(state: opened.state, keyFile: nil).directory)
        let lines = try EncryptionCommands.disable(configuration: env.server.configuration)
        #expect(lines.contains { $0.contains("mark of the vault was removed") })
        #expect(!EncryptionMarker.isSet(in: env.root))
    }

    // MARK: 2: the header cannot be taken twice

    private func reformatted(_ data: Data) throws -> Data {
        // The same header in other bytes: no pretty printing, another order of the keys.
        let object = try JSONSerialization.jsonObject(with: data)
        return try JSONSerialization.data(withJSONObject: object, options: [])
    }

    @Test func anOldHeaderInOtherBytesIsStillTheOldHeader() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let original = try Data(contentsOf: setup.files.header)
            try await VaultEncryption.changePassword(
                on: mac.remote, from: transportPassword, to: "a second long password", configuration: cheapEncryption)
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let other = try reformatted(original)
            #expect(other != original)
            let replay = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: other)
            #expect(replay.status == .conflict)
            let spaced = original + Data(" \n".utf8)
            let replaySpaced = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: spaced)
            #expect(replaySpaced.status == .conflict)
        }
    }

    @Test func aHeaderPushedOutOfTheHistoryIsStillRefused() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            var password = transportPassword
            var first: Data?
            for index in 0..<(TransportHeader.historyLimit + 3) {
                let next = "a long password number \(index)"
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: password, to: next, configuration: cheapEncryption)
                password = next
                if first == nil { first = try Data(contentsOf: setup.files.header) }
            }
            let oldest = try #require(first)
            let history = try FileManager.default.contentsOfDirectory(atPath: setup.files.history.path)
            #expect(history.count == TransportHeader.historyLimit)
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let replay = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: try reformatted(oldest))
            #expect(replay.status == .conflict)
        }
    }

    @Test func theStoredHeaderIsTheEncodingOfTheParsedOneNotTheBodyThatCameIn() async throws {
        let setup = try await EncryptedEnv()
        let key = try TransportKeyFile.read(from: setup.files.keyFile)
        let stored = try VaultHeader.parse(try Data(contentsOf: setup.files.header))
        let fresh = try VaultEncryption.rewrapped(
            stored, key: key, newPassword: "another long password", configuration: cheapEncryption)
        try await setup.env.run { client in
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let body = try reformatted(try fresh.header.encoded())
            let answer = try await rawRequest(client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: body)
            #expect(answer.status == .noContent)
            let onDisk = try Data(contentsOf: setup.files.header)
            let canonical = try fresh.header.encoded()
            #expect(onDisk == canonical)
            #expect(onDisk != body)
        }
    }

    // MARK: 3: the commands run as the owner

    @Test func aCommandOfAnotherUserThanTheOwnerOfTheStateFolderIsRefused() async throws {
        let setup = try await EncryptedEnv()
        try setup.files.requireOwner(vault: setup.env.root)
        let someoneElse = geteuid() &+ 1
        #expect(throws: ConfigurationError.self) {
            try setup.files.requireOwner(vault: setup.env.root, effectiveUser: someoneElse)
        }
    }

    @Test func withoutAStateFolderTheOwnerOfTheVaultFolderDecides() async throws {
        let setup = try await EncryptedEnv()
        try FileManager.default.removeItem(at: setup.files.state)
        try setup.files.requireOwner(vault: setup.env.root)
        let someoneElse = geteuid() &+ 1
        #expect(throws: ConfigurationError.self) {
            try setup.files.requireOwner(vault: setup.env.root, effectiveUser: someoneElse)
        }
    }

    @Test func statusMakesNothing() async throws {
        let setup = try await EncryptedEnv()
        try FileManager.default.removeItem(at: setup.files.probe)
        let before = try FileManager.default.contentsOfDirectory(atPath: setup.files.directory.path).sorted()
        _ = try EncryptionCommands.status(configuration: setup.env.server.configuration, encryption: cheapEncryption)
        let after = try FileManager.default.contentsOfDirectory(atPath: setup.files.directory.path).sorted()
        #expect(after == before)
        #expect(!FileManager.default.fileExists(atPath: setup.files.probe.path))
    }

    @Test func statusShowsTheArgon2idHeader() async throws {
        let setup = try await EncryptedEnv()
        let status = try EncryptionCommands.status(
            configuration: setup.env.server.configuration, encryption: cheapEncryption)
        #expect(status.contains("Key derivation: Argon2id, 2 pass(es), 64 KiB, 1 lane(s)"))
        let old = VaultHeader.PasswordKDF(alg: "PBKDF2-HMAC-SHA256", iterations: 600_000, salt: Data(count: 16))
        #expect(EncryptionCommands.describe(old).contains("unsupported"))
    }

    @Test func theStatusDoesNotWalkTheFoldersTheConfigurationExcludes() async throws {
        let setup = try await EncryptedEnv(adjust: { $0.vaults[0].excludedFolders = ["Skryté"] })
        let longName = String(repeating: "y", count: 200) + ".md"
        try Env.write(setup.env.root, "Skryté/" + longName, "x")
        try Env.write(setup.env.root, "Viditelné/" + longName, "x")
        let status = try EncryptionCommands.status(
            configuration: setup.env.server.configuration, encryption: cheapEncryption)
        #expect(status.contains("Names the clients cannot see: 1"))
        #expect(!status.contains { $0.contains("Skryté") })
        #expect(status.contains { $0.contains("Viditelné") })
    }

    // MARK: 4: the folders of the probe

    @Test func theFoldersOfTheProbeAreFewAndOldOnesGo() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("probes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let janitor = ProbeJanitor(directory: base, now: { moment })
        var names: [String] = []
        for index in 0..<ProbeJanitor.limit {
            let name = ".note62-probe-\(index)"
            names.append(name)
            try FileManager.default.createDirectory(
                at: base.appendingPathComponent(name), withIntermediateDirectories: false)
            try FileManager.default.setAttributes(
                [.modificationDate: moment.addingTimeInterval(-10)],
                ofItemAtPath: base.appendingPathComponent(name).path)
        }
        #expect(!janitor.admit(".note62-probe-new"))
        #expect(janitor.admit(names[0]))
        // Two of them are old now: they are removed and there is room.
        for name in names.prefix(2) {
            try FileManager.default.setAttributes(
                [.modificationDate: moment.addingTimeInterval(-ProbeJanitor.maximumAge - 1)],
                ofItemAtPath: base.appendingPathComponent(name).path)
        }
        #expect(janitor.admit(".note62-probe-new"))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(names[0]).path))
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent(names[2]).path))
    }

    @Test func aClientThatMakesProbeFoldersWithoutEndIsRefused() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            var refused = 0
            for _ in 0..<(ProbeJanitor.limit + 4) {
                let folder = ".note62-probe-\(UUID().uuidString.lowercased())/"
                let answer = try await rawRequest(client, .mkcol, folder)
                if answer.status == .serviceUnavailable { refused += 1 }
            }
            #expect(refused == 4)
            let count = try FileManager.default.contentsOfDirectory(atPath: setup.files.probe.path).count
            #expect(count == ProbeJanitor.limit)
        }
    }

    // MARK: Review 3

    @Test func aPlaceThatIsLetGoOrLostComesBackOnce() async {
        let clock = ManualPatience()
        let gate = CryptoGate(places: 2, sleep: { await clock.sleep($0) })
        // A ticket that is dropped without being released (the response that would have held it never started).
        do {
            let lost = await gate.acquire()
            #expect(lost != nil)
        }
        // A place given back twice is given back once.
        let released = await gate.acquire()
        released?.release()
        released?.release()
        let first = await gate.acquire()
        let second = await gate.acquire()
        #expect(first != nil)
        #expect(second != nil)
        let third = Task { await gate.acquire() }
        await clock.waitUntilSleeping(1)
        await clock.fire()
        let thirdResult = await third.value
        #expect(thirdResult == nil)
    }

    @Test func aRecoveryNonceChangedOrRemovedOnAnOldHeaderDoesNotBringBackTheOldPassword() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let original = try VaultHeader.parse(try Data(contentsOf: setup.files.header))
            try await VaultEncryption.changePassword(
                on: mac.remote, from: transportPassword, to: "a second long password", configuration: cheapEncryption)
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let currentHeader = try VaultHeader.parse(Data(current.body.readableBytesView))

            var otherRecovery = original
            otherRecovery.recoveryWrap?.nonce = Data(repeating: 7, count: 12)
            var withoutRecovery = original
            withoutRecovery.recoveryWrap = nil
            var currentWithout = currentHeader
            currentWithout.recoveryWrap = nil
            for forged in [otherRecovery, withoutRecovery, currentWithout] {
                let answer = try await rawRequest(
                    client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: try forged.encoded())
                #expect(answer.status == .conflict)
            }
            let after = try Data(contentsOf: setup.files.header)
            #expect(try VaultHeader.parse(after) == currentHeader)
            await #expect(throws: VaultEncryptionError.wrongPassword) {
                _ = try await TransportDevice(client, name: "Old", password: transportPassword)
            }

            // What a client really does still works: a new recovery key, then another password.
            _ = try await VaultEncryption.setRecoveryKey(on: mac.remote, key: mac.key, configuration: cheapEncryption)
            try await VaultEncryption.changePassword(
                on: mac.remote, from: "a second long password", to: "a third long password",
                configuration: cheapEncryption)
            let phone = try await TransportDevice(client, name: "Phone", password: "a third long password")
            _ = try await phone.sync()
        }
    }

    @Test func theRememberedHeadersAreAppendedNeverRewritten() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            var password = transportPassword
            var previous = Data()
            for index in 0..<3 {
                let next = "a long password number \(index)"
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: password, to: next, configuration: cheapEncryption)
                password = next
                let seen = try Data(contentsOf: setup.files.seen)
                #expect(seen.count > previous.count)
                #expect(seen.starts(with: previous))
                previous = seen
            }
        }
    }

    @Test func theHeaderIsReplacedOnlyAFewTimesAMinute() async throws {
        let setup = try await EncryptedEnv(adjust: { $0.limits.writesPerMinute = 2 })
        try await setup.env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            var password = transportPassword
            for index in 0..<2 {
                let next = "a long password number \(index)"
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: password, to: next, configuration: cheapEncryption)
                password = next
            }
            await #expect(throws: (any Error).self) {
                try await VaultEncryption.changePassword(
                    on: mac.remote, from: password, to: "one more long password", configuration: cheapEncryption)
            }
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            let etag = try #require(current.headers[.eTag])
            let stored = try Data(contentsOf: setup.files.header)
            let answer = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: stored)
            #expect(answer.status == .tooManyRequests)
        }
    }

    @Test func theLimitOfHeaderWritesCountsAMinuteAndZeroMeansNone() {
        let clock = ManualClock(Date(timeIntervalSince1970: 1_800_000_000))
        let limit = HeaderRateLimit(perMinute: 2, now: { clock.now })
        #expect(limit.allow())
        #expect(limit.allow())
        #expect(!limit.allow())
        clock.advance(61)
        #expect(limit.allow())
        let off = HeaderRateLimit(perMinute: 0, now: { clock.now })
        for _ in 0..<100 { #expect(off.allow()) }
    }
}

final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var moment: Date
    init(_ start: Date) { moment = start }
    var now: Date { lock.withLock { moment } }
    func advance(_ seconds: TimeInterval) { lock.withLock { moment = moment.addingTimeInterval(seconds) } }
}
