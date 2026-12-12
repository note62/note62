import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

private let proposeSecret = "propose-secret-0123456789abcdef"

private func call(
    _ client: any TestClientProtocol, _ tool: String, _ arguments: [String: JSONValue], secret: String = writeSecret
) async throws -> (status: HTTPResponse.Status, result: JSONValue?) {
    var headers: HTTPFields = [.contentType: "application/json", .accept: "application/json, text/event-stream"]
    headers[.authorization] = "Bearer \(secret)"
    let message = rpc("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
    return try await client.execute(uri: "/mcp", method: .post, headers: headers, body: message) {
        ($0.status, json($0)?["result"])
    }
}

private extension Env {
    var state: VaultState { VaultState(directory: base.appendingPathComponent("index-state", isDirectory: true)) }
}

struct ProposeTokensAndWebDAVTests {
    @Test func aProposeTokenWithTheDAVScopeIsRefusedByTheConfiguration() {
        let file = """
            [vault]
            path = "/v"

            [[tokens]]
            name = "agent"
            token = "agent-token-0123456789abcdef"
            permission = "propose"
            scopes = ["mcp", "dav"]
            """
        #expect(throws: ConfigurationError.self) { _ = try ServerConfiguration.parse(fileText: file) }
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: "[vault]\npath = \"/v\"\n",
                environment: ["NOTE62D_TOKENS": "a#mcp+dav:propose:aaaaaaaaaaaaaaaaaaaaaaaa"])
        }
        // With the MCP scope only it is fine.
        #expect(
            throws: Never.self,
            performing: {
                _ = try ServerConfiguration.parse(
                    fileText: "[vault]\npath = \"/v\"\n",
                    environment: ["NOTE62D_TOKENS": "a:propose:aaaaaaaaaaaaaaaaaaaaaaaa"])
            })
    }

    @Test func webDAVTreatsAProposingTokenAsReadOnlyEvenIfItGotThere() async throws {
        let env = try await Env(adjust: { configuration in
            configuration.tokens.append(
                AccessToken(
                    name: "proposer", secret: proposeSecret, permission: .write, scopes: [.mcp, .dav],
                    writeMode: .proposals))
        })
        try await env.run { client in
            let put = try await client.execute(
                uri: "/dav/Nova.md", method: .put, headers: basic(proposeSecret), body: ByteBuffer(string: "x")
            ) { $0.status }
            #expect(put.code == 403)
            let delete = try await client.execute(uri: "/dav/Plán.md", method: .delete, headers: basic(proposeSecret)) {
                $0.status
            }
            #expect(delete.code == 403)
            let read = try await client.execute(uri: "/dav/Plán.md", method: .get, headers: basic(proposeSecret)) {
                $0.status
            }
            #expect(read.code == 200)
        }
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Nova.md").path))
        #expect(FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Plán.md").path))
    }
}

struct AgentHistoryLimitsTests {
    @Test func theHistoryStaysUnderItsSizeAndKeepsTheNewestVersion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hist-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AgentHistory(state: VaultState(directory: directory), maxBytes: 1_000_000)
        var last: String?
        for index in 1...5 {
            last = try await history.preserve(
                path: "a.md", data: Data(repeating: UInt8(index), count: 400_000), tool: "append_to_note")
        }
        let all = try await StoredVersionHistory(
            storage: FileVersionHistoryStorage(directory: VaultState(directory: directory).historyDirectory),
            deviceName: "x"
        ).versions(of: "a.md")
        #expect(all.count == 2)
        #expect(all.first?.id == last)
    }

    @Test func versionsOfANoteThatIsLockedNowAreRemovedAtStart() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Tajná.md", data: Data("plain".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Plán.md", data: Data("plan".utf8), tool: "edit_note")
        try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: env.root.appendingPathComponent("Tajná.md.n62lock"))
        await env.server.services[0].forgetLockedNotesAtStart()
        #expect(try await history.paths() == ["Plán.md"])
    }
}

struct RestoreWhileTheServerRunsTests {
    @Test func aRestoreOfANoteThatIsLockedNowIsRefusedAndLogged() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- x"])
        }
        let original = try Data(contentsOf: env.root.appendingPathComponent("Plán.md"))
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Plán.md"))
        try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: env.root.appendingPathComponent("Plán.md.n62lock"))
        let history = try VaultHistory(configuration: env.server.configuration)
        await #expect(throws: HistoryRestoreError.self) { try await history.restore("Plán.md") }
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Plán.md").path))
        let log = try String(contentsOf: env.state.directory.appendingPathComponent("audit.log"), encoding: .utf8)
        #expect(log.contains("\"tool\":\"restore\"") && log.contains("\"outcome\":\"refused\""))
        #expect(!original.isEmpty)
    }

    @Test func aRestoreIsLoggedAndWaitsForTheLockOfTheServer() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- x"])
        }
        let changed = try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8)
        let history = try VaultHistory(configuration: env.server.configuration)
        let finished = FinishedFlag()
        try await ProcessLock.exclusive(at: env.state.writeLock) {
            let task = Task {
                try await history.restore("Plán.md")
                finished.set()
            }
            try await Task.sleep(for: .milliseconds(300))
            #expect(!finished.value)
            #expect(try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8) == changed)
            _ = task
        }
        for _ in 0..<100 where !finished.value { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished.value)
        #expect(try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8) != changed)
        let log = try String(contentsOf: env.state.directory.appendingPathComponent("audit.log"), encoding: .utf8)
        #expect(log.contains("\"tool\":\"restore\"") && log.contains("\"token\":\"cli\""))
    }
}

private final class FinishedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

struct LimitsConfigurationTests {
    @Test func theLimitsAreReadAndChecked() throws {
        let configuration = try ServerConfiguration.parse(
            fileText: """
                [vault]
                path = "/v"

                [limits]
                history_max_bytes = 2000000
                max_pending_proposals = 5
                max_pending_proposal_bytes = 100000
                writes_per_minute = 10
                """)
        #expect(configuration.limits.historyMaxBytes == 2_000_000 && configuration.limits.maxPendingProposals == 5)
        #expect(configuration.limits.maxPendingProposalBytes == 100_000 && configuration.limits.writesPerMinute == 10)
        let environment = try ServerConfiguration.parse(
            fileText: "[vault]\npath = \"/v\"\n", environment: ["NOTE62D_WRITES_PER_MINUTE": "0"])
        #expect(environment.limits.writesPerMinute == 0)
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n[limits]\nhistory_max_bytes = 5\n")
        }
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n[limits]\nbogus = 5\n")
        }
    }
}

struct SecondReviewTests {
    @Test func aRescanOrAChangedFolderCleansTheHistoryOfNotesLockedMeanwhile() async throws {
        for change in [VaultChange.rescan, VaultChange.subtreeChanged("")] {
            let env = try await Env()
            let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
            _ = try await history.preserve(path: "Tajná.md", data: Data("plain".utf8), tool: "edit_note")
            _ = try await history.preserve(path: "Plán.md", data: Data("plan".utf8), tool: "edit_note")
            try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: env.root.appendingPathComponent("Tajná.md.n62lock"))
            let (input, continuation) = AsyncStream<[VaultChange]>.makeStream()
            var output = env.server.services[0].forgettingLockedNotes(in: input).makeAsyncIterator()
            continuation.yield([change])
            _ = await output.next()
            #expect(try await history.paths() == ["Plán.md"])
            continuation.finish()
        }
    }

    @Test func aWebDAVWriteWaitsForTheLockOfTheVaultThatRestoreTakes() async throws {
        let env = try await Env()
        let finished = FinishedFlag()
        try await ProcessLock.exclusive(at: env.state.writeLock) {
            let put = Task {
                try await env.run { client in
                    let status = try await client.execute(
                        uri: "/dav/Nova.md", method: .put, headers: basic(writeSecret), body: ByteBuffer(string: "x")
                    ) { $0.status }
                    #expect(status.code == 201)
                }
                finished.set()
            }
            try await Task.sleep(for: .milliseconds(400))
            #expect(!finished.value)
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Nova.md").path))
            _ = put
        }
        for _ in 0..<100 where !finished.value { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished.value)
        #expect(FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Nova.md").path))
    }

    @Test func aStateFolderInsideTheIndexIsRefused() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("iso-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try Vault.open(at: root)
        var configuration = ServerConfiguration(vaultPath: root.path)
        configuration.indexDirectory = base.appendingPathComponent("index").path
        configuration.vaults[0].stateDirectory = base.appendingPathComponent("index/state").path
        #expect(throws: ConfigurationError.self) { _ = try NoteServer(configuration: configuration) }
        configuration.vaults[0].stateDirectory = base.appendingPathComponent("index").path
        #expect(throws: ConfigurationError.self) { _ = try NoteServer(configuration: configuration) }
    }
}
