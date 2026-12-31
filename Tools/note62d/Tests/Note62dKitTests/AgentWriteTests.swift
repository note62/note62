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
private let mcpHeaders: HTTPFields = [.contentType: "application/json", .accept: "application/json, text/event-stream"]

/// A tool call over HTTP, as an agent makes it.
private func call(
    _ client: any TestClientProtocol, _ tool: String, _ arguments: [String: JSONValue], secret: String = writeSecret,
    uri: String = "/mcp"
) async throws -> (status: HTTPResponse.Status, result: JSONValue?) {
    var headers = mcpHeaders
    headers[.authorization] = "Bearer \(secret)"
    let message = rpc("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
    return try await client.execute(uri: uri, method: .post, headers: headers, body: message) {
        ($0.status, json($0)?["result"])
    }
}

private final class Box: @unchecked Sendable {
    var value: String?
}

private func structured(_ result: JSONValue?) -> JSONValue? { result?["structuredContent"] }

private extension Env {
    var stateDirectory: URL { base.appendingPathComponent("index-state", isDirectory: true) }
    var auditURL: URL { stateDirectory.appendingPathComponent("audit.log") }

    func auditLines() throws -> [JSONValue] {
        let text = try String(contentsOf: auditURL, encoding: .utf8)
        return text.split(separator: "\n").compactMap { JSONValue.parse(Data($0.utf8)) }
    }

    func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    static func withProposer(_ configuration: inout ServerConfiguration) {
        configuration.tokens.append(
            AccessToken(
                name: "proposer", secret: proposeSecret, permission: .write, scopes: [.mcp], writeMode: .proposals))
    }
}

struct AgentWritePermissionTests {
    @Test func aReadTokenGets403ForEveryWriteToolAndNothingIsWritten() async throws {
        let env = try await Env()
        let before = try env.text("Plán.md")
        try await env.run { client in
            let calls: [(String, [String: JSONValue])] = [
                ("create_note", ["path": "Nova.md", "content": "x"]),
                ("append_to_note", ["path": "Plán.md", "text": "x"]),
                ("edit_note", ["path": "Plán.md", "old_text": "Plán", "new_text": "Jiný"]),
                ("add_task", ["text": "x"]),
                ("update_task", ["path": "Plán.md", "line": 3, "expected_text": "Odevzdat zprávu", "state": "done"]),
                ("move_note", ["from": "Plán.md", "to": "Jiný.md"]),
            ]
            for (tool, arguments) in calls {
                let outcome = try await call(client, tool, arguments, secret: readSecret)
                #expect(outcome.status == .forbidden, "\(tool)")
            }
        }
        #expect(try env.text("Plán.md") == before)
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Nova.md").path))
        #expect(!FileManager.default.fileExists(atPath: env.auditURL.path))
    }

    @Test func aTokenForTheSyncOnlyCannotUseMCPToWrite() async throws {
        let env = try await Env(adjust: { configuration in
            configuration.tokens.append(
                AccessToken(name: "sync", secret: "sync-secret-0123456789abcdefgh", permission: .write, scopes: [.dav]))
        })
        try await env.run { client in
            let outcome = try await call(
                client, "create_note", ["path": "Nova.md"], secret: "sync-secret-0123456789abcdefgh")
            #expect(outcome.status == .unauthorized)
        }
    }
}

struct AgentWriteAuditTests {
    @Test func everyWriteIsInTheAuditLogWithTheNameOfTheTokenAndNoText() async throws {
        let env = try await Env()
        try await env.run { client in
            let created = try await call(
                client, "create_note", ["path": "Nápady/Nový.md", "content": "TAJNÝ OBSAH NOTE-A"])
            #expect(structured(created.result)?["outcome"]?.stringValue == "applied")
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- PŘIDANÝ ŘÁDEK B"])
            _ = try await call(
                client, "edit_note", ["path": "Ostatní.md", "old_text": "kůň", "new_text": "KONÍK-C"])
            _ = try await call(client, "edit_note", ["path": "Ostatní.md", "old_text": "NENÍ-D", "new_text": "x"])
            _ = try await call(client, "create_note", ["path": "Private/Skryté.md", "content": "x"])
            _ = try await call(client, "move_note", ["from": "Nápady/Nový.md", "to": "Nápady/Přejmenovaný.md"])
        }
        let lines = try env.auditLines()
        #expect(lines.count == 6)
        #expect(
            lines.map { $0["tool"]?.stringValue } == [
                "create_note", "append_to_note", "edit_note", "edit_note", "create_note", "move_note",
            ])
        #expect(
            lines.map { $0["outcome"]?.stringValue } == [
                "applied", "applied", "applied", "refused", "refused", "applied",
            ])
        for line in lines {
            #expect(line["token"]?.stringValue == "writer")
            #expect(line["vault"]?.stringValue == "default")
            #expect(line["time"]?.stringValue?.hasSuffix("Z") == true)
        }
        #expect(lines[0]["path"]?.stringValue == "Nápady/Nový.md")
        #expect(lines[5]["to"]?.stringValue == "Nápady/Přejmenovaný.md")
        #expect(lines[1]["version"]?.stringValue != nil)
        let raw = try String(contentsOf: env.auditURL, encoding: .utf8)
        for forbidden in ["TAJNÝ OBSAH", "PŘIDANÝ ŘÁDEK", "KONÍK-C", "NENÍ-D", writeSecret, readSecret] {
            #expect(!raw.contains(forbidden), "\(forbidden)")
        }
    }

    @Test func theLogIsPrivateAndOutsideTheVault() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await call(client, "create_note", ["path": "Nová.md", "content": "x"])
            // Not through WebDAV, and not through the read tools.
            let listing = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(writeSecret, [(.depth, "1")])
            ) { hrefs($0).joined(separator: " ") }
            #expect(!listing.contains("audit"))
            let read = try await call(client, "read_note", ["path": "../index-state/audit.log"], secret: readSecret)
            #expect(read.result?["isError"] == true)
        }
        var info = stat()
        #expect(stat(env.auditURL.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(stat(env.stateDirectory.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o700)
        #expect(!env.stateDirectory.path.hasPrefix(env.root.path + "/"))
    }

    @Test func aStateFolderInsideTheVaultStopsTheStart() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("vault", isDirectory: true)
        try Env.write(root, "A.md", "# A\n")
        _ = try Vault.open(at: root)
        var configuration = ServerConfiguration(vaultPath: root.path)
        configuration.indexDirectory = base.appendingPathComponent("index").path
        configuration.vaults[0].stateDirectory = root.appendingPathComponent("historie").path
        #expect(throws: ConfigurationError.self) { _ = try NoteServer(configuration: configuration, log: { _ in }) }
    }

    @Test func theLogRotatesAndIsBounded() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = AuditLog(vault: "v", directory: directory, maxBytes: 4096, keep: 2)
        for number in 0..<200 {
            try await log.append(
                WriteAuditEntry(
                    time: Date(), token: "t", tool: "edit_note", path: "Poznámka \(number).md", outcome: .applied,
                    summary: "replaced 1 occurrence"))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(names == ["audit.log", "audit.log.1", "audit.log.2"])
        for name in names {
            let size =
                try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.size]
                as? Int
            #expect((size ?? 0) <= 4096)
        }
    }

    @Test func aLineCannotBeForgedThroughAPathOrASummary() {
        let entry = WriteAuditEntry(
            time: Date(), token: "t\nfake", tool: "edit_note", path: "a\n{\"outcome\":\"applied\"}.md",
            outcome: .refused, summary: WriteAuditEntry.clean("x\r\ny\u{0}"))
        let line = AuditLog.line(entry, vault: "v")
        #expect(!line.contains("\n") && !line.contains("\r"))
        #expect(JSONValue.parse(Data(line.utf8))?["outcome"]?.stringValue == "refused")
    }
}

struct AgentWriteHistoryTests {
    @Test func aWriteCanBeUndoneFromTheVersionHistory() async throws {
        let env = try await Env()
        let original = try env.text("Plán.md")
        let box = Box()
        try await env.run { client in
            let edit = try await call(
                client, "edit_note", ["path": "Plán.md", "old_text": "Odevzdat zprávu", "new_text": "Zrušeno"])
            #expect(structured(edit.result)?["outcome"]?.stringValue == "applied")
            box.value = structured(edit.result)?["version"]?.stringValue
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- další"])
        }
        #expect(try env.text("Plán.md") != original)
        let history = try VaultHistory(configuration: env.server.configuration)
        let versions = try await history.versions(of: "Plán.md")
        #expect(versions.count == 2)
        #expect(versions.allSatisfy { $0.reason == .replacedByAgent && $0.device == "note62d" })
        let versionID = box.value
        #expect(versions.last?.id == versionID)

        // The oldest version is the original text.
        try await history.restore("Plán.md", versionID: versionID)
        #expect(try env.text("Plán.md") == original)
        // The restore kept what it replaced: it can be undone too.
        let after = try await history.versions(of: "Plán.md")
        #expect(after.contains { $0.reason == .beforeRestore })
        _ = try await history.restore("Plán.md", versionID: after.first { $0.reason == .beforeRestore }?.id)
        #expect(try env.text("Plán.md").contains("- další"))

        // A path typed in the other Unicode form is the same note, no second one is made beside it.
        try await history.restore("Plán.md".decomposedStringWithCanonicalMapping, versionID: versionID)
        #expect(try env.text("Plán.md") == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
        #expect(names.filter { $0 == "Plán.md" }.count == 1)
    }

    @Test func theHistoryIsOutsideTheVaultAndSurvivesARebuiltIndex() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await call(client, "append_to_note", ["path": "Plán.md", "text": "- x"])
        }
        let history = env.stateDirectory.appendingPathComponent("history/index.json")
        #expect(FileManager.default.fileExists(atPath: history.path))
        try FileManager.default.removeItem(at: env.base.appendingPathComponent("index"))
        #expect(FileManager.default.fileExists(atPath: history.path))
    }

    @Test func aMovePutsTheRewrittenNotesIntoTheHistory() async throws {
        let env = try await Env(adjust: { _ in })
        try Env.write(env.root, "Odkazy.md", "Viz [[Ostatní]] a [[Plán]].\n")
        try await env.server.synchronize()
        try await env.run { client in
            let moved = try await call(client, "move_note", ["from": "Ostatní.md", "to": "Jiné/Ostatní 2.md"])
            #expect(
                structured(moved.result)?["outcome"]?.stringValue == "applied", "\(String(describing: moved.result))")
        }
        #expect(try env.text("Odkazy.md").contains("[[Ostatní 2]]"))
        let history = try VaultHistory(configuration: env.server.configuration)
        let versions = try await history.versions(of: "Odkazy.md")
        #expect(versions.count == 1)
        try await history.restore("Odkazy.md")
        #expect(try env.text("Odkazy.md") == "Viz [[Ostatní]] a [[Plán]].\n")
    }
}

struct AgentWriteChangesAndSerializationTests {
    @Test func aWriteShowsUpInTheChangeFeedOfWebDAV() async throws {
        let env = try await Env(ready: false)
        let watching = Task { await env.server.indexAndWatch() }
        defer { watching.cancel() }
        try await env.run { client in
            func changes(since: String?) async throws -> ChangeFeedReply {
                let query =
                    since.map { "?since=" + $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! } ?? ""
                return try await client.execute(
                    uri: "/dav/.note62d/changes" + query, method: .get, headers: basic(readSecret)
                ) {
                    let value = json($0)
                    return ChangeFeedReply(
                        cursor: value?["cursor"]?.stringValue ?? "",
                        paths: value?["paths"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                        reset: value?["reset"] == true)
                }
            }
            let start = try await changes(since: nil).cursor
            for _ in 0..<100 where await env.server.state.phase != .ready {
                try await Task.sleep(for: .milliseconds(100))
            }
            _ = try await call(client, "append_to_note", ["path": "Ostatní.md", "text": "řádek od agenta"])
            _ = try await call(client, "create_note", ["path": "Z agenta.md", "content": "# Z agenta"])
            var seen: [String] = []
            for _ in 0..<100 where !(seen.contains("Ostatní.md") && seen.contains("Z agenta.md")) {
                try await Task.sleep(for: .milliseconds(100))
                let answer = try await changes(since: start)
                seen = answer.paths.map { $0.precomposedStringWithCanonicalMapping }
                if answer.reset { break }
            }
            #expect(seen.contains("Ostatní.md") && seen.contains("Z agenta.md"), "\(seen)")
            #expect(!seen.contains { $0.contains(DAVStore.temporaryPrefix) || $0.contains("audit") })
        }
    }

    @Test func manyAgentsWritingAtOnceLoseNothing() async throws {
        let env = try await Env()
        try await env.run { client in
            try await withThrowingTaskGroup(of: Bool.self) { group in
                for number in 0..<12 {
                    group.addTask {
                        let outcome = try await call(
                            client, "append_to_note", ["path": "Plán.md", "text": "- řádek \(number)"])
                        return outcome.result?["isError"] == false
                    }
                }
                var ok = 0
                for try await success in group where success { ok += 1 }
                #expect(ok == 12)
            }
        }
        let text = try env.text("Plán.md")
        for number in 0..<12 { #expect(text.contains("- řádek \(number)\n"), "\(number)") }
    }

    @Test func aSyncClientAndAnAgentWritingAtOnceNeverLoseAnAcknowledgedWrite() async throws {
        let env = try await Env()
        try await env.run { client in
            for round in 0..<8 {
                let path = "Soucasne\(round).md"
                try Env.write(env.root, path, "# Začátek\n")
                let etag = try await client.execute(uri: "/dav/" + path, method: .head, headers: basic(writeSecret)) {
                    $0.headers[.eTag] ?? ""
                }
                async let dav: Bool = {
                    let response = try await client.execute(
                        uri: "/dav/" + path, method: .put,
                        headers: headers(writeSecret, [(.ifMatch, etag)]),
                        body: ByteBuffer(string: "# Začátek\nOD-DAV\n")
                    ) { $0.status }
                    return response == .ok || response == .created || response == .noContent
                }()
                async let agent: Bool = {
                    let outcome = try await call(
                        client, "append_to_note", ["path": .string(path), "text": "OD-AGENTA"])
                    return outcome.result?["isError"] == false
                }()
                let (davWon, agentWon) = try await (dav, agent)
                let text = try env.text(path)
                #expect(davWon || agentWon, "round \(round): both failed")
                if davWon { #expect(text.contains("OD-DAV"), "round \(round): the acknowledged PUT is lost: \(text)") }
                if agentWon {
                    #expect(text.contains("OD-AGENTA"), "round \(round): the acknowledged append is lost: \(text)")
                }
            }
        }
    }
}

struct AgentProposalTests {
    @Test func aProposeTokenLeavesProposalsInTheInboxAndChangesNothing() async throws {
        let env = try await Env(adjust: Env.withProposer)
        let before = try env.text("Plán.md")
        try await env.run { client in
            let outcome = try await call(
                client, "edit_note", ["path": "Plán.md", "old_text": "Odevzdat zprávu", "new_text": "Zrušit zprávu"],
                secret: proposeSecret)
            #expect(structured(outcome.result)?["outcome"]?.stringValue == "proposed")
            let proposal = try #require(structured(outcome.result)?["proposal"]?.stringValue)
            let text = try env.text(proposal)
            #expect(text.contains("token: \"proposer\"") && text.contains("-- [ ] Odevzdat zprávu"))
            #expect(text.contains("+- [ ] Zrušit zprávu"))
            let created = try await call(
                client, "create_note", ["path": "Návrh.md", "content": "x"], secret: proposeSecret)
            #expect(structured(created.result)?["outcome"]?.stringValue == "proposed")
        }
        #expect(try env.text("Plán.md") == before)
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Návrh.md").path))
        let lines = try env.auditLines()
        #expect(lines.map { $0["outcome"]?.stringValue } == ["proposed", "proposed"])
        #expect(lines.allSatisfy { $0["token"]?.stringValue == "proposer" })
        #expect(lines[0]["proposal"]?.stringValue?.hasPrefix("Inbox/Proposal ") == true)
    }

    @Test func aProposeTokenDoesNotMakeOtherTokensProposeToo() async throws {
        let env = try await Env(adjust: Env.withProposer)
        try await env.run { client in
            let outcome = try await call(client, "create_note", ["path": "Přímo.md", "content": "x"])
            #expect(structured(outcome.result)?["outcome"]?.stringValue == "applied")
        }
    }
}

struct AgentWriteVaultsTests {
    @Test func everyVaultHasItsOwnHistoryAndAuditLog() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let one = base.appendingPathComponent("one", isDirectory: true)
        let two = base.appendingPathComponent("two", isDirectory: true)
        for root in [one, two] {
            try Env.write(root, "Pozn.md", "# Poznámka\n")
            _ = try Vault.open(at: root)
        }
        var configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(name: "one", path: one.path, indexDirectory: base.appendingPathComponent("i1").path),
                VaultConfiguration(name: "two", path: two.path, indexDirectory: base.appendingPathComponent("i2").path),
            ])
        configuration.tokens = [
            AccessToken(name: "w1", secret: "w1-secret-0123456789abcdefghijk", permission: .write, vaults: ["one"]),
            AccessToken(name: "w2", secret: "w2-secret-0123456789abcdefghijk", permission: .write, vaults: ["two"]),
        ]
        let server = try NoteServer(configuration: configuration, log: { _ in })
        try await server.synchronize()
        try await server.makeApplication().test(.router) { client in
            let ok = try await call(
                client, "append_to_note", ["path": "Pozn.md", "text": "jedna"],
                secret: "w1-secret-0123456789abcdefghijk",
                uri: "/v/one/mcp")
            #expect(structured(ok.result)?["outcome"]?.stringValue == "applied")
            // The token of one vault does not open the other, and nothing is written there.
            let other = try await call(
                client, "append_to_note", ["path": "Pozn.md", "text": "dva"], secret: "w1-secret-0123456789abcdefghijk",
                uri: "/v/two/mcp")
            #expect(other.status == .unauthorized)
        }
        #expect(try String(contentsOf: one.appendingPathComponent("Pozn.md"), encoding: .utf8) == "# Poznámka\njedna\n")
        #expect(try String(contentsOf: two.appendingPathComponent("Pozn.md"), encoding: .utf8) == "# Poznámka\n")
        let audits = ["i1-state", "i2-state"].map { base.appendingPathComponent($0 + "/audit.log").path }
        #expect(FileManager.default.fileExists(atPath: audits[0]))
        #expect(!FileManager.default.fileExists(atPath: audits[1]))
        #expect(try String(contentsOfFile: audits[0], encoding: .utf8).contains("\"vault\":\"one\""))
    }
}

struct AgentWriteConfigurationTests {
    @Test func proposePermissionAndStateSettingsAreRead() throws {
        let text = """
            [vault]
            path = "/data/vault"
            state_dir = "/data/state"

            [audit]
            max_bytes = 100000
            keep = 3

            [[tokens]]
            name = "agent"
            token = "agent-token-0123456789abcdef"
            permission = "propose"
            """
        let configuration = try ServerConfiguration.parse(fileText: text)
        #expect(configuration.vaults[0].stateDirectory == "/data/state")
        #expect(configuration.auditMaxBytes == 100_000 && configuration.auditKeep == 3)
        #expect(configuration.tokens[0].permission == .write && configuration.tokens[0].writeMode == .proposals)
        let env = try ServerConfiguration.parse(
            fileText: "[vault]\npath = \"/v\"\n",
            environment: [
                "NOTE62D_TOKENS": "a:propose:aaaaaaaaaaaaaaaaaaaaaaaa,b:write:bbbbbbbbbbbbbbbbbbbbbbbb",
                "NOTE62D_STATE_DIR": "/state", "NOTE62D_AUDIT_MAX_BYTES": "9999",
            ])
        #expect(env.tokens.map(\.writeMode) == [.proposals, .direct])
        #expect(env.vaults[0].stateDirectory == "/state" && env.auditMaxBytes == 9999)
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n[audit]\nkeep = 0\n")
        }
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n[audit]\nmax_bytes = 10\n")
        }
        #expect(throws: ConfigurationError.self) {
            _ = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n[audit]\nbogus = 1\n")
        }
    }

    @Test func theDefaultStateFolderIsNotTheFolderOfTheApp() {
        let index = URL(fileURLWithPath: "/data/index")
        #expect(
            VaultState.defaultDirectory(configured: nil, index: index, indexIsDefault: false, name: "a", shared: false)
                .path == "/data/index-state")
        #expect(
            VaultState.defaultDirectory(configured: "/s", index: index, indexIsDefault: false, name: "a", shared: false)
                .path == "/s")
        let standard = URL(fileURLWithPath: "/app/Note62/ID/index")
        #expect(
            VaultState.defaultDirectory(
                configured: nil, index: standard, indexIsDefault: true, name: "a", shared: false
            )
            .path == "/app/Note62/ID/note62d")
        let shared = URL(fileURLWithPath: "/app/Note62/ID/index-a")
        #expect(
            VaultState.defaultDirectory(configured: nil, index: shared, indexIsDefault: true, name: "a", shared: true)
                .path == "/app/Note62/ID/note62d-a")
    }
}

private struct ChangeFeedReply {
    let cursor: String
    let paths: [String]
    let reset: Bool
}
