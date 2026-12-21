import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

/// The real sequence of #1026 end to end: a Mac vault that synchronized with the server before the shared vault ID
/// existed, then the server with the new code (it writes `.note62/vault-id.json` at its start and serves the iCal
/// feed), then the Mac's sync client with the new code, which learns the shared ID and adopts it
/// (`VaultIDAdoption`). The link of a task taken from the generated `.ics` must name the ID the Mac ends up with,
/// whatever the transport. Synthetic vaults in temporary folders, the server in this process (no socket).
struct VaultIDLinkTests {
    /// A vault of the Mac in a temporary folder, with its own ID and its own support folder.
    final class MacVault: @unchecked Sendable {
        let base: URL
        let root: URL
        let support: URL
        let state = InMemoryStateStorage()

        init() throws {
            base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
                .appendingPathComponent("mac-\(UUID().uuidString)", isDirectory: true)
            root = base.appendingPathComponent("Vault on the Mac", isDirectory: true)
            support = base.appendingPathComponent("Application Support", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            _ = try Vault.open(at: root)
        }

        deinit { try? FileManager.default.removeItem(at: base) }

        var id: UUID { get throws { try Vault.open(at: root).id } }

        /// One run of the sync client: `shares` is the new code (it asks for the shared ID), without it the old one.
        func sync(_ adapter: any SyncAdapter, shares: Bool) async throws -> SharedVaultID.Outcome? {
            var options = SyncOptions(deviceName: "Mac", timeZone: .gmt)
            if shares { options.vaultID = try id }
            let engine = SyncEngine(
                local: VaultLocalStore(vault: try Vault.open(at: root)), adapter: adapter, storage: state,
                options: options)
            try await engine.sync()
            return await engine.sharedVaultID
        }

        /// What the app does with the outcome: adopts the server's ID.
        func adopt(_ outcome: SharedVaultID.Outcome?) throws {
            guard case .differs(let server) = outcome else { return }
            try VaultIDAdoption.adopt(vaultAt: root, from: try id, to: server, applicationSupport: support)
        }
    }

    private func plainAdapter(_ client: any TestClientProtocol) async throws -> WebDAVAdapter {
        let transport = InProcessTransport(client: client)
        let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
        let profile = try await WebDAVAdapter.probe(
            baseURL: transportURL, credentials: credentials, transport: transport, sleep: { _ in })
        return WebDAVAdapter(baseURL: transportURL, credentials: credentials, profile: profile, transport: transport)
    }

    /// A note with a stable ID and a task, so the feed has a link (#1030); the task of `Plán.md` has none.
    private func writeLinkedNote(_ env: Env) async throws {
        try Env.write(env.root, "Linked.md", "---\nid: linked\n---\n- [ ] Zavolat @2026-12-18\n")
        try await env.server.synchronize()
    }

    /// The links (`URL` and the one in `DESCRIPTION`) of the task in `Linked.md` in both variants of the feed.
    private func feedLinks(_ client: any TestClientProtocol) async throws -> [NoteLink] {
        var links: [NoteLink] = []
        for feed in ["tasks.ics", "tasks-vtodo.ics"] {
            let text = try await client.execute(uri: "/ical/\(feedSecret)/\(feed)", method: .get) {
                body($0).replacingOccurrences(of: "\r\n ", with: "")
            }
            for line in text.components(separatedBy: "\r\n") {
                guard line.hasPrefix("URL:") || line.hasPrefix("DESCRIPTION:"),
                    let start = line.range(of: "note62://")
                else { continue }
                let url = try #require(URL(string: String(line[start.lowerBound...])))
                links.append(try #require(NoteLink(url: url)))
            }
        }
        #expect(links.count == 4)
        return links
    }

    private func vaultIDFile(_ env: Env) -> URL { env.root.appendingPathComponent(SyncedMetadata.vaultIDFile) }

    /// A vault without encryption: synchronized by the old code (the server had no `vault-id.json`), then the server
    /// is updated (it writes its ID at the start), then the Mac with the new code.
    @Test func aPlainVaultSyncedBeforeTheUpdateOpensFromTheFeed() async throws {
        let mac = try MacVault()
        let env = try await Env()
        // The server before the update knew no shared ID.
        try FileManager.default.removeItem(at: vaultIDFile(env))
        try await env.run { client in
            let outcome = try await mac.sync(try await plainAdapter(client), shares: false)
            #expect(outcome == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: vaultIDFile(env).path))

        // The server with the new code starts over the same vault.
        try Env.write(env.root, "Linked.md", "---\nid: linked\n---\n- [ ] Zavolat @2026-12-18\n")
        let updated = try NoteServer(
            configuration: Env.configuration(root: env.root, index: env.base.appendingPathComponent("index")),
            extraTools: [])
        try await updated.synchronize()
        let shared = try #require(updated.services.first?.sharedID)
        let before = try mac.id
        #expect(shared != before)

        try await updated.makeApplication().test(.router) { client in
            let links = try await feedLinks(client)
            try mac.adopt(try await mac.sync(try await plainAdapter(client), shares: true))
            let after = try mac.id
            #expect(after == shared)
            #expect(links.allSatisfy { $0.vaultID == after && $0.noteID == "linked" })
        }
    }

    /// A vault whose shared ID a client wrote before the server had one (the server's own `vault.json` has another):
    /// the feed must name the shared ID, not the server's own.
    @Test func aVaultWhoseSharedIDAClientWroteOpensFromTheFeed() async throws {
        let mac = try MacVault()
        let written = UUID()
        let env = try await Env(prepare: { configuration in
            let root = URL(fileURLWithPath: configuration.vaults[0].path)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
            try SharedVaultID.encode(written).write(to: root.appendingPathComponent(SyncedMetadata.vaultIDFile))
        })
        try await writeLinkedNote(env)
        try await env.run { client in
            let links = try await feedLinks(client)
            try mac.adopt(try await mac.sync(try await plainAdapter(client), shares: true))
            let after = try mac.id
            #expect(after == written)
            #expect(links.allSatisfy { $0.vaultID == after }, "\(links.map(\.vaultID))")
        }
    }

    /// A vault served with the encrypted transport (ADR 0008): the shared ID is the one of the header the clients
    /// get, and the feed must name it.
    @Test func anEncryptedTransportVaultOpensFromTheFeed() async throws {
        let mac = try MacVault()
        let setup = try await EncryptedEnv()
        try await writeLinkedNote(setup.env)
        try await setup.env.run { client in
            let unlocked = try await VaultEncryption.unlock(
                try await plainAdapter(client), password: transportPassword, configuration: cheapEncryption)
            // Synchronized by the old code first.
            let old = try await mac.sync(unlocked.adapter, shares: false)
            #expect(old == nil)
            let links = try await feedLinks(client)
            try mac.adopt(try await mac.sync(unlocked.adapter, shares: true))
            let after = try mac.id
            #expect(after == SharedVaultID.id(ofHeaderVaultID: unlocked.adapter.headerVaultID))
            #expect(links.allSatisfy { $0.vaultID == after }, "\(links.map(\.vaultID))")
        }
    }
}
