import Foundation
import HTTPTypes
import HummingbirdTesting
import MCPKit
import SyncKit
import Testing

@testable import Note62dKit

/// The server side of the encrypted transport (ADR 0008): no key, no service; a header that is not the vault's is
/// refused; what a client may not do; the commands; the configuration.
struct EncryptedTransportServerTests {
    private func makeCipher(_ files: TransportFiles) throws -> VaultTransportCipher {
        let key = try TransportKeyFile.read(from: files.keyFile)
        let header = try VaultHeader.parse(try Data(contentsOf: files.header))
        return try VaultTransportCipher(key: key, header: header, policy: cheapEncryption.policy)
    }

    private func mcp(
        _ client: any TestClientProtocol, _ name: String, _ arguments: JSONValue
    ) async throws -> TestResponse {
        var headers: HTTPFields = [.contentType: "application/json", .accept: "application/json, text/event-stream"]
        headers[.authorization] = "Bearer \(readSecret)"
        return try await client.execute(
            uri: "/mcp", method: .post, headers: headers,
            body: rpc("tools/call", ["name": .string(name), "arguments": arguments])
        ) { $0 }
    }

    // MARK: No key

    @Test func aServerWithoutTheKeyRefusesTheSynchronizationAndNeverServesPlain() async throws {
        let setup = try await EncryptedEnv(tamper: { try FileManager.default.removeItem(at: $0.keyFile) })
        try await setup.env.run { client in
            for (method, path) in [
                (HTTPRequest.Method.options, ""), (.propfind, ""), (.get, "Plán.md"), (.get, VaultHeader.fileName),
                (.put, "Nový.md"), (.delete, "Plán.md"), (.mkcol, "Složka"), (.get, ".note62d/changes"),
            ] {
                var headers: HTTPFields = [.depth: "1"]
                if method == .put { headers[.ifNoneMatch] = "*" }
                let response = try await rawRequest(client, method, path, headers: headers, body: Data("x".utf8))
                #expect(response.status == .serviceUnavailable, "\(method) \(path)")
                #expect(!String(buffer: response.body).contains("Žlutoučký"))
            }
            #expect(!FileManager.default.fileExists(atPath: setup.env.root.appendingPathComponent("Nový.md").path))
            // The notifications are refused as well: the WebSocket has no endpoint.
            #expect(setup.env.server.configuration.davEnabled)
            // MCP does not depend on the transport, the notes stay readable there.
            let read = try await mcp(client, "read_note", ["path": "Ostatní.md"])
            #expect(read.status == .ok)
            #expect(String(buffer: read.body).contains("Žlutoučký"))
        }
    }

    @Test func aKeyOfAnotherVaultLocksTheServerToo() async throws {
        let other = try VaultKey.generate()
        let setup = try await EncryptedEnv(tamper: { files in
            try FileManager.default.removeItem(at: files.keyFile)
            try TransportKeyFile.write(other, to: files.keyFile)
        })
        try await setup.env.run { client in
            let response = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            #expect(response.status == .serviceUnavailable)
            let lines = try EncryptionCommands.status(
                configuration: Env.configuration(
                    root: setup.env.root, index: setup.env.base.appendingPathComponent("index")),
                encryption: cheapEncryption)
            #expect(lines.contains { $0.contains("LOCKED") })
        }
    }

    @Test func aDamagedHeaderLocksTheServer() async throws {
        let setup = try await EncryptedEnv(tamper: { try Data("{}".utf8).write(to: $0.header) })
        try await setup.env.run { client in
            let response = try await rawRequest(client, .get, "Plán.md")
            #expect(response.status == .serviceUnavailable)
        }
    }

    // MARK: The header

    @Test func aHeaderOfAnotherVaultOrWithoutAVersionIsRefused() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let current = try await rawRequest(client, .get, VaultHeader.fileName)
            #expect(current.status == .ok)
            let etag = try #require(current.headers[.eTag])
            let stored = try Data(contentsOf: setup.files.header)
            #expect(Data(current.body.readableBytesView) == stored)

            // Another vault (another ID and key), forged to look right.
            let foreign = try VaultEncryption.makeVault(password: transportPassword, configuration: cheapEncryption)
            let foreignBody = try foreign.header.encoded()
            let refused = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: foreignBody)
            #expect(refused.status == .badRequest)

            // The ID of the vault with the key check of another key.
            var forged = try VaultHeader.parse(stored)
            forged.keyCheck = foreign.header.keyCheck
            let withOtherCheck = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: try forged.encoded())
            #expect(withOtherCheck.status == .badRequest)

            // A key derivation outside of the limits (a header that would make the apps work for ever or for nothing).
            var weak = try VaultHeader.parse(stored)
            weak.kdf.iterations = 0
            let weakAnswer = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: try weak.encoded())
            #expect(weakAnswer.status == .badRequest)

            // Argon2id costs the server must neither accept low nor high, and a PBKDF2 header of an older version.
            for edit in [
                { (header: inout VaultHeader) in header.kdf.memoryKiB = 1 << 30 },
                { $0.kdf.memoryKiB = 8 },
                { $0.kdf.memoryKiB = nil },
                { $0.kdf = .init(alg: "PBKDF2-HMAC-SHA256", iterations: 600_000, salt: $0.kdf.salt) },
            ] as [(inout VaultHeader) -> Void] {
                var hostile = try VaultHeader.parse(stored)
                edit(&hostile)
                let answer = try await rawRequest(
                    client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: try hostile.encoded())
                #expect(answer.status == .badRequest)
            }

            // Garbage, and a header over no version at all.
            let garbage = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: etag], body: Data("not json".utf8))
            #expect(garbage.status == .badRequest)
            let unconditional = try await rawRequest(client, .put, VaultHeader.fileName, body: stored)
            #expect(unconditional.status == .preconditionRequired)
            let stale = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifMatch: "\"stale\""], body: stored)
            #expect(stale.status == .preconditionFailed)
            let createOnly = try await rawRequest(
                client, .put, VaultHeader.fileName, headers: [.ifNoneMatch: "*"], body: stored)
            #expect(createOnly.status == .preconditionRequired)

            // The header is not deleted or moved.
            let removal = try await rawRequest(client, .delete, VaultHeader.fileName)
            #expect(removal.status == .forbidden)
            let folder = try await rawRequest(client, .mkcol, VaultHeader.fileName)
            #expect(folder.status == .forbidden)

            let after = try Data(contentsOf: setup.files.header)
            #expect(after == stored)
        }
    }

    // MARK: What a client may not do

    @Test func contentSealedForAnotherPathOrWithAnotherKeyIsNotStored() async throws {
        let setup = try await EncryptedEnv()
        let cipher = try makeCipher(setup.files)
        try await setup.env.run { client in
            let target = try cipher.encryptPath("Nová složka/Cíl.md")
            let folder = try cipher.encryptPath("Nová složka")
            let made = try await rawRequest(client, .mkcol, folder)
            #expect(made.status == .created)

            // Written for another path: the file of A moved to B by a hostile proxy does not open.
            let forPath = try cipher.seal(Data("text".utf8), path: "Nová složka/Jiný.md")
            let moved = try await rawRequest(client, .put, target, headers: [.ifNoneMatch: "*"], body: forPath)
            #expect(moved.status == .badRequest)
            // Plain text, and a changed byte.
            let plain = try await rawRequest(
                client, .put, target, headers: [.ifNoneMatch: "*"], body: Data("text".utf8))
            #expect(plain.status == .badRequest)
            var damaged = try cipher.seal(Data("text".utf8), path: "Nová složka/Cíl.md")
            damaged[damaged.count - 1] ^= 0x01
            let flipped = try await rawRequest(client, .put, target, headers: [.ifNoneMatch: "*"], body: damaged)
            #expect(flipped.status == .badRequest)
            #expect(
                !FileManager.default.fileExists(
                    atPath: setup.env.root.appendingPathComponent("Nová složka/Cíl.md").path))
            let left = try FileManager.default.contentsOfDirectory(
                atPath: setup.env.root.appendingPathComponent("Nová složka").path)
            #expect(left.isEmpty, "\(left)")

            // The right content is stored readable.
            let good = try cipher.seal(Data("text".utf8), path: "Nová složka/Cíl.md")
            let created = try await rawRequest(client, .put, target, headers: [.ifNoneMatch: "*"], body: good)
            #expect(created.status == .created)
            let onDisk = try String(
                contentsOf: setup.env.root.appendingPathComponent("Nová složka/Cíl.md"), encoding: .utf8)
            #expect(onDisk == "text")
            // A name that does not open, a name that is not a name of the vault, a token of another folder.
            let nonsense = try await rawRequest(client, .put, "Nová složka/Cíl.md", body: Data("text".utf8))
            #expect(nonsense.status == .forbidden)
            let otherFolder = try cipher.encryptPath("Cíl.md")
            let wrongPlace = try await rawRequest(client, .get, folder + "/" + otherFolder)
            #expect(wrongPlace.status == .notFound)
        }
    }

    @Test func theHiddenFoldersAndTheRealHeaderNameAreNotListed() async throws {
        let setup = try await EncryptedEnv()
        try Env.write(setup.env.root, ".git/config", "x")
        try Env.write(setup.env.root, ".trash/old.md", "x")
        try Env.write(setup.env.root, VaultHeader.fileName, "a note that happens to have the name")
        try Env.write(setup.env.root, "Dlouhé/" + String(repeating: "x", count: 200) + ".md", "too long")
        let cipher = try makeCipher(setup.files)
        try await setup.env.run { client in
            let root = try await rawRequest(client, .propfind, "", headers: [.depth: "1"])
            let text = String(buffer: root.body)
            #expect(text.contains(VaultHeader.fileName))
            #expect(!text.contains("git") && !text.contains("trash"))
            for name in ["Plán.md", "Ostatní.md", "Dlouhé"] {
                let token = try cipher.encryptPath(name)
                #expect(text.contains(token), "\(name)")
            }
            // The file that is called like the header is not the header.
            let header = try await rawRequest(client, .get, VaultHeader.fileName)
            #expect(String(buffer: header.body).contains("note62-vault"))
            // A name too long for a token is left out and the others are listed.
            let long = try await rawRequest(client, .propfind, try cipher.encryptPath("Dlouhé"), headers: [.depth: "1"])
            #expect(long.status.code == 207)
            #expect(!String(buffer: long.body).contains("<d:getetag>\n"))
            let hidden = try await rawRequest(client, .get, try cipher.encryptPath(".git/config"))
            #expect(hidden.status == .notFound)
        }
    }

    @Test func theLogOfChangesNamesTheChangedFilesAsTokens() async throws {
        let setup = try await EncryptedEnv()
        let cipher = try makeCipher(setup.files)
        try await setup.env.run { client in
            let start = try await rawRequest(client, .get, ".note62d/changes")
            let cursor = try #require(json(start)?["cursor"]?.stringValue)
            let token = try cipher.encryptPath("Změněno.md")
            let sealed = try cipher.seal(Data("text".utf8), path: "Změněno.md")
            let written = try await rawRequest(client, .put, token, body: sealed)
            #expect(written.status == .created)
            let changed = try await rawRequest(client, .get, ".note62d/changes?since=\(cursor)")
            let paths = json(changed)?["paths"]?.arrayValue?.compactMap(\.stringValue) ?? []
            #expect(paths == [token])
            #expect(!String(buffer: changed.body).contains("Změněno"))
        }
    }
}
