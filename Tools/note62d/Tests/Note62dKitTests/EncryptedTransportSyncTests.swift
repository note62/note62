import Foundation
import HTTPTypes
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// The apps against a server in the encrypted transport mode (ADR 0008): the client is the one of ADR 0007 without
/// a change (`EncryptedSyncAdapter` over `WebDAVAdapter`), the server keeps the notes readable.
struct EncryptedTransportSyncTests {
    private let secret = "Zlatý poklad pod dubem"

    private func disk(_ env: Env, _ path: String) -> String? {
        try? String(contentsOf: env.root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func twoDevicesSyncRenameDeleteAndTheDiskStaysReadable() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let phone = try await TransportDevice(client, name: "Phone")

            // What was on the server before the transport was switched on arrives (the folder `Private` is excluded).
            let first = try await mac.sync()
            #expect(
                Set(first.downloaded.map { $0.precomposedStringWithCanonicalMapping }) == ["Plán.md", "Ostatní.md"])
            try await phone.sync()

            await mac.edit("Projekty/Tajný plán.md", "# Plán\n\(secret)\n")
            try await mac.sync()
            // The server keeps the note readable, under its real name.
            #expect(disk(env, "Projekty/Tajný plán.md") == "# Plán\n\(secret)\n")

            let received = try await phone.sync()
            #expect(received.downloaded == ["Projekty/Tajný plán.md"])
            #expect(await phone.local.text("Projekty/Tajný plán.md") == "# Plán\n\(secret)\n")

            // A change on the second device goes back.
            await phone.edit("Projekty/Tajný plán.md", "# Plán\n\(secret)\nDruhý řádek\n")
            try await phone.sync()
            #expect(disk(env, "Projekty/Tajný plán.md") == "# Plán\n\(secret)\nDruhý řádek\n")
            try await mac.sync()
            #expect(await mac.local.text("Projekty/Tajný plán.md") == "# Plán\n\(secret)\nDruhý řádek\n")

            // A rename: the old name is gone on the disk and in the other device.
            let stored = await phone.local.data("Projekty/Tajný plán.md")
            let content = try #require(stored)
            await phone.local.put("Archiv/Přejmenovaný plán.md", content)
            await phone.local.remove("Projekty/Tajný plán.md")
            try await phone.sync()
            #expect(disk(env, "Archiv/Přejmenovaný plán.md") != nil)
            #expect(disk(env, "Projekty/Tajný plán.md") == nil)
            try await mac.sync()
            #expect(await mac.local.text("Archiv/Přejmenovaný plán.md") == "# Plán\n\(secret)\nDruhý řádek\n")
            #expect(await mac.local.data("Projekty/Tajný plán.md") == nil)

            // A deletion.
            await mac.local.remove("Archiv/Přejmenovaný plán.md")
            try await mac.sync()
            #expect(disk(env, "Archiv/Přejmenovaný plán.md") == nil)
            try await phone.sync()
            #expect(await phone.local.data("Archiv/Přejmenovaný plán.md") == nil)
        }
    }

    @Test func aConflictIsKeptOnBothSides() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            let phone = try await TransportDevice(client, name: "Phone")
            try await mac.sync()
            try await phone.sync()

            await mac.edit("Ostatní.md", "# Ostatní\n\nVersion from the Mac.\n")
            await phone.edit("Ostatní.md", "# Ostatní\n\nVersion from the phone.\n")
            try await mac.sync()
            let report = try await phone.sync()
            #expect(report.conflicts.count == 1)
            let copy = try #require(report.conflicts.first?.copyPath)
            // Both texts are kept, and the server holds both as readable notes.
            let texts = Set([disk(env, "Ostatní.md"), disk(env, copy)])
            #expect(texts.contains { $0?.contains("Mac") == true })
            #expect(texts.contains { $0?.contains("phone") == true })
            try await mac.sync()
            #expect(await mac.local.data(copy) != nil)
        }
    }

    @Test func nothingReadableCrossesTheWire() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let recorder = WireRecorder()
            let mac = try await TransportDevice(client, name: "Mac", recorder: recorder)
            let phone = try await TransportDevice(client, name: "Phone", recorder: recorder)
            try await mac.sync()
            await mac.edit("Projekty/Tajný plán.md", "# Plán\n\(secret)\n")
            await mac.local.put("Přílohy/obrázek.png", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]))
            try await mac.sync()
            try await phone.sync()
            await phone.local.remove("Projekty/Tajný plán.md")
            try await phone.sync()
            try await mac.sync()

            let transcript = recorder.transcript
            let words = [
                secret, "Zlatý", "poklad", "Tajný", "plán", "Projekty", "Přílohy", "obrázek", ".md", ".png", "Plán",
                "Ostatní", "Žlutoučký", "kůň", "skáče",
            ]
            for word in words {
                #expect(!transcript.contains(word), "\(word) was on the wire")
                for body in recorder.bodies { #expect(body.range(of: Data(word.utf8)) == nil, "\(word) in a body") }
            }
            // The addresses are the header, the folder of the probe and the extensions, or tokens: no dots, no
            // spaces, no percent-escapes (an encoded name would be a name of the vault).
            let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_/".unicodeScalars)
            for exchange in recorder.exchanges {
                let path = exchange.request.url.path.replacingOccurrences(of: "/dav", with: "")
                if path.contains(VaultHeader.fileName) || path.contains(".note62-probe-") || path.contains(".note62d") {
                    continue
                }
                #expect(path.unicodeScalars.allSatisfy(allowed.contains), "\(path)")
            }
        }
    }

    @Test func versionsAndTokensDoNotDependOnTheRandomSalt() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let device = try await TransportDevice(client, name: "Mac")
            await device.edit("Stabilní.md", "Obsah\n")
            try await device.sync()
            let firstListing = try await device.encrypted.list(since: nil)
            let secondListing = try await device.encrypted.list(since: nil)
            let first = try #require(firstListing.entries.first { $0.path == "Stabilní.md" })
            let second = try #require(secondListing.entries.first { $0.path == "Stabilní.md" })
            #expect(first.version == second.version)
            #expect(first.size == Int64("Obsah\n".utf8.count))

            let files = setup.files
            let key = try TransportKeyFile.read(from: files.keyFile)
            let header = try VaultHeader.parse(try Data(contentsOf: files.header))
            let cipher = try VaultTransportCipher(key: key, header: header, policy: cheapEncryption.policy)
            let token = try cipher.encryptPath("Stabilní.md")
            var versions = Set<String>()
            var bodies = Set<Data>()
            for _ in 0..<3 {
                let response = try await rawRequest(client, .get, token)
                #expect(response.status == .ok)
                let version = try #require(response.headers[.eTag])
                versions.insert(version)
                bodies.insert(Data(response.body.readableBytesView))
            }
            // The version is the one of the store: it stays the same while the salt of every answer is new.
            #expect(versions.count == 1)
            #expect(versions.first == first.version)
            #expect(bodies.count == 3)
        }
    }

    @Test func aPasswordChangeFromAClientKeepsTheDevicesWorking() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            try await mac.sync()
            let before = try Data(contentsOf: setup.files.header)

            try await VaultEncryption.changePassword(
                on: mac.remote, from: transportPassword, to: "another long password", configuration: cheapEncryption)
            let after = try Data(contentsOf: setup.files.header)
            #expect(after != before)
            // The header before the change is kept for the owner, and so is the first one.
            let kept = try FileManager.default.contentsOfDirectory(atPath: setup.files.history.path)
            let replaced = try #require(kept.first)
            let archived = try Data(contentsOf: setup.files.history.appendingPathComponent(replaced))
            let original = try Data(contentsOf: setup.files.original)
            #expect(archived == before)
            #expect(original == before)

            // The data is untouched: the device that holds the key goes on, a new one needs the new password.
            await mac.edit("Po změně hesla.md", "Text\n")
            try await mac.sync()
            #expect(disk(env, "Po změně hesla.md") == "Text\n")
            await #expect(throws: VaultEncryptionError.wrongPassword) {
                _ = try await TransportDevice(client, name: "Old", password: transportPassword)
            }
            let phone = try await TransportDevice(client, name: "Phone", password: "another long password")
            let report = try await phone.sync()
            #expect(report.downloaded.contains("Po změně hesla.md"))
        }
    }

    @Test func aClientWithoutEncryptionRefusesTheServer() async throws {
        let setup = try await EncryptedEnv()
        try await setup.env.run { client in
            let transport = InProcessTransport(client: client)
            let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
            let profile = try await WebDAVAdapter.probe(
                baseURL: transportURL, credentials: credentials, transport: transport, sleep: { _ in })
            let plain = PlaintextGuardAdapter(
                WebDAVAdapter(baseURL: transportURL, credentials: credentials, profile: profile, transport: transport))
            await #expect(throws: VaultEncryptionError.remoteIsEncrypted) { _ = try await plain.list(since: nil) }
        }
    }

    @Test func theServerIndexAndMCPSeeTheReadableNotes() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let mac = try await TransportDevice(client, name: "Mac")
            try await mac.sync()
            await mac.edit("Projekty/Strašidelný hrad.md", "# Hrad\n\nZlatý poklad pod dubem u strašidelného hradu.\n")
            try await mac.sync()
            try await env.server.synchronize()

            var headers: HTTPFields = [
                .contentType: "application/json", .accept: "application/json, text/event-stream",
            ]
            headers[.authorization] = "Bearer \(readSecret)"
            let call = rpc(
                "tools/call", ["name": "read_note", "arguments": ["path": "Projekty/Strašidelný hrad.md"]])
            let response = try await client.execute(uri: "/mcp", method: .post, headers: headers, body: call) { $0 }
            #expect(response.status == .ok)
            #expect(String(buffer: response.body).contains("Zlatý poklad pod dubem"))
            let search = rpc("tools/call", ["name": "search_notes", "arguments": ["query": "strasidelneho"]])
            let found = try await client.execute(uri: "/mcp", method: .post, headers: headers, body: search) { $0 }
            let items = json(found)?["result"]?["structuredContent"]?["items"]?.arrayValue ?? []
            #expect(items.contains { $0["path"] == "Projekty/Strašidelný hrad.md" })

            // The key and the header are not in the vault, so no tool sees them.
            let folder = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            #expect(!folder.contains("encryption") && !folder.contains(VaultHeader.fileName))
            let key = try String(contentsOf: setup.files.keyFile, encoding: .utf8).trimmingCharacters(
                in: .whitespacesAndNewlines)
            #expect(!String(buffer: found.body).contains(key))
        }
    }
}
