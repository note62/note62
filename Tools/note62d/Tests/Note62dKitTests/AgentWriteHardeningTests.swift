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

private func structured(_ result: JSONValue?) -> JSONValue? { result?["structuredContent"] }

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
                notify_connections_per_token = 3
                """)
        #expect(configuration.limits.historyMaxBytes == 2_000_000 && configuration.limits.maxPendingProposals == 5)
        #expect(configuration.limits.maxPendingProposalBytes == 100_000 && configuration.limits.writesPerMinute == 10)
        #expect(configuration.limits.notifyConnectionsPerToken == 3)
        let defaults = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n")
        #expect(defaults.limits.notifyConnectionsPerToken == 8)
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(
                fileText: "[vault]\npath = \"/v\"\n[limits]\nnotify_connections_per_token = 0\n")
        }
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
            let service = env.server.services[0]
            await service.cleaner.setWork { await service.forgetLockedNotesAtStart() }
            var output = service.forgettingLockedNotes(in: input).makeAsyncIterator()
            continuation.yield([change])
            _ = await output.next()
            for _ in 0..<100 where try await history.paths() != ["Plán.md"] {
                try await Task.sleep(for: .milliseconds(50))
            }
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

struct ThirdReviewTests {
    @Test func aDamagedMarkerDoesNotCostTheHistory() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Tajná.md", data: Data("a".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Plán.md", data: Data("b".utf8), tool: "edit_note")
        let markers = env.root.appendingPathComponent(".note62/locked-folders")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: markers.appendingPathComponent("broken.json"))
        await env.server.services[0].forgetLockedNotesAtStart()
        #expect(try await history.paths() == ["Plán.md", "Tajná.md"])
        // Once the marker is fine again and the note is locked, the cleaning removes it.
        try FileManager.default.removeItem(at: markers.appendingPathComponent("broken.json"))
        try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: env.root.appendingPathComponent("Tajná.md.n62lock"))
        await env.server.services[0].forgetLockedNotesAtStart()
        #expect(try await history.paths() == ["Plán.md"])
    }

    @Test func theCleanerServesTheLastRequestAtTheEndOfTheWindow() async throws {
        let counter = Counter()
        let cleaner = HistoryCleaner(interval: 0.3)
        await cleaner.setWork { counter.add() }
        await cleaner.request()
        try await Task.sleep(for: .milliseconds(100))
        await cleaner.request()
        await cleaner.request()
        for _ in 0..<60 where counter.value < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(counter.value == 2)
        try await Task.sleep(for: .milliseconds(500))
        #expect(counter.value == 2)
    }

    @Test func aChangedMarkerFolderIsNoticed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mark-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let watch = MarkerWatch(vault: try Vault.open(at: root))
        #expect(!watch.changed())
        #expect(!watch.changed())
        let markers = root.appendingPathComponent(".note62/locked-folders")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try Data(#"{"version":1,"path":"B"}"#.utf8).write(to: markers.appendingPathComponent("b.json"))
        #expect(watch.changed())
        #expect(!watch.changed())
    }

    @Test func aStateFolderThatCannotBeMadeStopsTheStart() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("st-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try Vault.open(at: root)
        try Data("x".utf8).write(to: base.appendingPathComponent("file"))
        var configuration = ServerConfiguration(vaultPath: root.path)
        configuration.indexDirectory = base.appendingPathComponent("index").path
        configuration.vaults[0].stateDirectory = base.appendingPathComponent("file/state").path
        #expect(throws: ConfigurationError.self) { _ = try NoteServer(configuration: configuration) }
    }

    @Test func aLockHeldTooLongMakesAWriteGiveUpInsteadOfWaitingForEver() async throws {
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent("lk-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lock) }
        try await ProcessLock.exclusive(at: lock) {
            #expect(throws: ProcessLock.Failure.self) {
                try ProcessLock.exclusiveBlocking(at: lock, timeout: 0.2) {}
            }
        }
        #expect(throws: Never.self) { try ProcessLock.exclusiveBlocking(at: lock, timeout: 0.2) {} }
    }

    @Test func aRestoreChecksAgainOnceItHasTheLocks() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- x"])
        }
        let history = try VaultHistory(configuration: env.server.configuration)
        let result = Box2()
        try await ProcessLock.exclusive(at: env.state.writeLock) {
            let task = Task {
                do {
                    try await history.restore("Plán.md")
                } catch let error as HistoryRestoreError {
                    result.set(error.message)
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            // The owner locks the note while the restore waits (a sync client brought `X.md.n62lock`).
            try FileManager.default.removeItem(at: env.root.appendingPathComponent("Plán.md"))
            try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: env.root.appendingPathComponent("Plán.md.n62lock"))
            _ = task
        }
        for _ in 0..<100 where result.value == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(result.value?.contains("locked") == true)
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Plán.md").path))
    }

    @Test func restoreRefusesAStateFolderInsideTheIndex() async throws {
        let env = try await Env(adjust: { $0.vaults[0].stateDirectory = nil })
        var configuration = env.server.configuration
        configuration.vaults[0].stateDirectory = env.base.appendingPathComponent("index/state").path
        #expect(throws: ConfigurationError.self) { _ = try VaultHistory(configuration: configuration) }
    }

    @Test func linksAreResolvedBeforeDotDot() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("cc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("c"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("c/link"), withDestinationURL: real)
        // c/link/.. is a (the parent of the target), not c.
        let viaLink = NoteServer.canonicalComponents(URL(fileURLWithPath: base.path + "/c/link/../x"))
        let direct = NoteServer.canonicalComponents(URL(fileURLWithPath: base.path + "/a/x"))
        #expect(viaLink == direct)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class Box2: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? { lock.withLock { stored } }
    func set(_ text: String) { lock.withLock { stored = text } }
}

private func taskIDs(_ client: any TestClientProtocol) async throws -> [String] {
    let listed = try await call(client, "list_tasks", ["view": "no-date", "limit": 100])
    let items = structured(listed.result)?["items"]?.arrayValue ?? []
    let mine = items.filter { ($0["text"]?.stringValue ?? "").contains("Přečíst") }
    return mine.sorted { ($0["text"]?.stringValue ?? "") < ($1["text"]?.stringValue ?? "") }.compactMap {
        $0["id"]?.stringValue
    }
}

struct ReviewFollowUpTests {
    @Test func aRestoreThatCannotBeLoggedChangesNothing() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- x"])
        }
        let changed = try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8)
        // The audit log cannot be opened for writing (a folder is in its place).
        let log = env.state.directory.appendingPathComponent("audit.log")
        try FileManager.default.removeItem(at: log)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: false)
        let history = try VaultHistory(configuration: env.server.configuration)
        await #expect(throws: HistoryRestoreError.self) { try await history.restore("Plán.md") }
        #expect(try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8) == changed)
    }

    @Test func aTaskKeepsItsIdWhenAMoveRewritesItsLink() async throws {
        let env = try await Env()
        try Env.write(env.root, "Odkazy.md", "- [ ] Přečíst [[Ostatní]]\n- [ ] Přečíst znovu [[Ostatní]] a [[Plán]]\n")
        try await env.server.synchronize()
        try await env.run { client in
            let before = try await taskIDs(client)
            #expect(before.count == 2)
            let moved = try await call(client, "move_note", ["from": "Ostatní.md", "to": "Jiné/Ostatní 2.md"])
            #expect(structured(moved.result)?["outcome"]?.stringValue == "applied")
            try await env.server.synchronize()
            #expect(
                try String(contentsOf: env.root.appendingPathComponent("Odkazy.md"), encoding: .utf8)
                    .contains("[[Ostatní 2]]"))
            #expect(try await taskIDs(client) == before)
        }
    }
}
