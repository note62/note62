import Foundation
import MCPKit
import NIOCore
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Note62 tools of the server's agent", .serialized)
struct ACPSessionToolsTests {
    /// The `mcpServers` the agent got in `session/new`, as the server wrote them into the line.
    private static let recording = #"""
        #!/bin/sh
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/^{"id":\([0-9]*\),.*/\1/p')
          case "$line" in
          *'"method":"initialize"'*) printf '{"id":%s,"jsonrpc":"2.0","result":{"protocolVersion":1}}\n' "$id" ;;
          *'"method":"session/new"'*)
            printf '%s\n' "$line" > "$1"
            printf '{"id":%s,"jsonrpc":"2.0","result":{"sessionId":"s1"}}\n' "$id" ;;
          esac
        done
        """#

    private struct Given {
        var address: String
        var token: String
        var command: String
        var arguments: [String]
    }

    private static func server(
        tools: Bool = true, record: URL, log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Env {
        let script = record.appendingPathExtension("sh")
        try Data(recording.utf8).write(to: script)
        return try await Env.withAgent(
            adjust: { configuration in
                configuration.acp.tools = tools
                configuration.acp.agents = [
                    ACPAgentConfiguration(name: "fake", command: "/bin/sh", arguments: [script.path, record.path])
                ]
            }, log: log)
    }

    private static func temporaryFile() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("note62d-tools-\(UUID().uuidString)")
    }

    private static func servers(_ record: URL) throws -> [JSONValue] {
        let line = try #require(JSONValue.parse(try Data(contentsOf: record)))
        return try #require(line["params"]?["mcpServers"]?.arrayValue)
    }

    private static func given(_ record: URL) throws -> Given {
        let server = try #require(try servers(record).first)
        var environment: [String: String] = [:]
        for variable in server["env"]?.arrayValue ?? [] {
            if let name = variable["name"]?.stringValue { environment[name] = variable["value"]?.stringValue }
        }
        return Given(
            address: try #require(environment[ACPToolServer.addressVariable]),
            token: try #require(environment[ACPToolServer.tokenVariable]),
            command: try #require(server["command"]?.stringValue),
            arguments: (server["args"]?.arrayValue ?? []).compactMap(\.stringValue))
    }

    /// One message to the tools, as the bridge sends it.
    private static func call(_ given: Given, _ body: String, token: String? = nil) async throws -> (Int, String) {
        // The test server listens on `localhost`, whichever loopback address that is.
        let address = given.address.replacingOccurrences(of: "127.0.0.1", with: "localhost")
        var request = URLRequest(url: try #require(URL(string: address)))
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("Bearer \(token ?? given.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = try #require(response as? HTTPURLResponse).statusCode
        return (status, String(bytes: data, encoding: .utf8) ?? "")
    }

    private static func message(_ method: String, _ params: [String: JSONValue] = [:]) -> String {
        String(buffer: rpc(method, params))
    }

    private static func tool(_ name: String, _ arguments: [String: JSONValue]) -> String {
        message("tools/call", ["name": .string(name), "arguments": .object(arguments)])
    }

    @Test("a session that may only read gets the read tools and a token that ends with it")
    func readToolsForTheSession() async throws {
        let record = Self.temporaryFile()
        let env = try await Self.server(record: record)
        try Env.write(env.root, "Kept.md", "needle in a kept note")
        try Env.write(env.root, "Secret/Hidden.md", "needle in a protected folder")
        try Env.write(env.root, ".note62/locked-folders/secret.json", #"{"path":"Secret"}"#)
        // Plain text left next to a locked note, also one spelled with another case.
        try Env.write(env.root, "Twin.md", "leftover of a locked note #twintag")
        try Env.write(env.root, "twin.md.n62lock", "N62LOCK 1 payload")
        // What the search finds comes from the index.
        try await env.server.synchronize()

        try await env.live { port in
            let used = LineBox()
            try await connectAgent(port: port, token: acpReadSecret) { link in
                let hello = try await link.next()
                #expect(hello == ACPSession.helloWithTools)
                try await link.send(#"{"event":"configure"}"#)
                try await link.open()

                let given = try Self.given(record)
                used.add(given.token)
                used.add(given.address)
                #expect(given.arguments == ["mcp-bridge"])
                #expect(!given.command.isEmpty)
                #expect(given.address == "http://127.0.0.1:\(port)/v/default/mcp")

                let (status, tools) = try await Self.call(given, Self.message("tools/list"))
                #expect(status == 200)
                #expect(tools.contains("search_notes"))
                #expect(!tools.contains("create_note") && !tools.contains("delete_note"))

                let (_, found) = try await Self.call(given, Self.tool("search_notes", ["query": "needle"]))
                #expect(found.contains("Kept.md"))
                #expect(!found.contains("Hidden"))
                let (_, hidden) = try await Self.call(given, Self.tool("read_note", ["path": "Secret/Hidden.md"]))
                #expect(!hidden.contains("needle in a protected folder"))

                for name in ["read_note", "get_outline"] {
                    let (_, twin) = try await Self.call(given, Self.tool(name, ["path": "Twin.md"]))
                    #expect(twin.contains("\"isError\":true"))
                    #expect(!twin.contains("leftover of a locked note"))
                }

                // Nor does what comes from the index show it.
                let search = Self.tool("search_notes", ["query": "leftover"])
                for query in [search, Self.tool("list_tags", [:])] {
                    let (_, indexed) = try await Self.call(given, query)
                    #expect(!indexed.contains("Twin") && !indexed.contains("twintag"))
                }

                // The token of the session opens nothing else.
                var other = given
                other.address = "http://127.0.0.1:\(port)/.note62d/info"
                let (refused, _) = try await Self.call(other, "{}")
                #expect(refused != 200)
            }
            try await env.sessionsEnded()
            let given = Given(address: used.lines[1], token: used.lines[0], command: "", arguments: [])
            let (status, _) = try await Self.call(given, Self.message("tools/list"))
            #expect(status == 401)
        }
    }

    @Test("write tools change the vault and the copy, and leave alone what the agent changed itself")
    func writeTools() async throws {
        let record = Self.temporaryFile()
        let env = try await Self.server(record: record)
        try Env.write(env.root, "Kept.md", "first line #old\n")
        try Env.write(env.root, "Folder/Other.md", "other #old\n")
        try Env.write(env.root, "Templates/Base.md", "template\n")
        try await env.server.synchronize()

        try await env.live { port in
            try await connectAgent(port: port) { link in
                _ = try await link.next()
                try await link.send(#"{"event":"configure"}"#)
                try await link.open()
                let given = try Self.given(record)
                let name = try #require(env.workingCopies.first)
                let copy = env.workFolder.appendingPathComponent(name).appendingPathComponent("workspace")
                func text(_ root: URL, _ path: String) -> String? {
                    try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
                }
                func use(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Bool {
                    let (_, reply) = try await Self.call(given, Self.tool(tool, arguments))
                    return reply.contains("\"isError\":false")
                }

                let (_, tools) = try await Self.call(given, Self.message("tools/list"))
                #expect(tools.contains("create_note") && tools.contains("delete_note"))

                #expect(try await use("append_to_note", ["path": "Kept.md", "text": "from the tool"]))
                #expect(text(copy, "Kept.md")?.contains("from the tool") == true)
                #expect(text(copy, "Kept.md") == text(env.root, "Kept.md"))
                #expect(try await use("create_note", ["path": "New/Made.md", "content": "made"]))
                #expect(text(copy, "New/Made.md") == text(env.root, "New/Made.md"))
                #expect(try await use("move_note", ["from": "New/Made.md", "to": "New/Moved.md"]))
                #expect(text(copy, "New/Made.md") == nil && text(copy, "New/Moved.md") != nil)
                #expect(try await use("delete_note", ["path": "New/Moved.md"]))
                #expect(text(copy, "New/Moved.md") == nil)

                // The agent changes a file in its copy: no tool writes over it, alone or among others.
                try Env.write(copy, "Kept.md", "the agent's own\n")
                let before = text(env.root, "Kept.md")
                #expect(try await !use("append_to_note", ["path": "Kept.md", "text": "too"]))
                #expect(try await !use("rename_tag", ["from": "old", "to": "new"]))
                #expect(text(env.root, "Kept.md") == before)
                #expect(text(env.root, "Folder/Other.md")?.contains("#old") == true)
                try Env.write(copy, "Templates/Base.md", "edited template\n")
                #expect(try await use("create_note", ["path": "Fresh.md", "template": "Base"]))
                // Reading and other files still work.
                #expect(try await use("list_versions", ["path": "Kept.md"]))
                #expect(try await use("append_to_note", ["path": "Folder/Other.md", "text": "more"]))
                #expect(text(copy, "Kept.md") == "the agent's own\n")
            }
            try await env.sessionsEnded()
        }
        // The end of the session applies the agent's file and keeps what the tools wrote elsewhere.
        let kept = try String(contentsOf: env.root.appendingPathComponent("Kept.md"), encoding: .utf8)
        #expect(kept == "the agent's own\n")
        let other = try String(contentsOf: env.root.appendingPathComponent("Folder/Other.md"), encoding: .utf8)
        #expect(other.contains("more"))
    }

    @Test("an edit the agent makes while the copy is brought up to date stays")
    func editDuringRefresh() async throws {
        let env = try await Env()
        try Env.write(env.root, "Edited.md", "given\n")
        try Env.write(env.root, "Gone.md", "given\n")
        let work = Self.temporaryFile()
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(policy: policy, limits: ACPConfiguration(), workDirectory: work)
        defer { copy.remove() }
        try Env.write(env.root, "Edited.md", "from a tool\n")
        try Env.write(env.root, "Made.md", "from a tool\n")

        copy.refresh(["Edited.md", "Made.md"], maxFileBytes: 1_000) { path in
            try? Env.write(copy.workspace, path, "the agent's\n")
        }

        for path in ["Edited.md", "Made.md"] {
            #expect(try String(contentsOf: copy.url(of: path), encoding: .utf8) == "the agent's\n")
            // Still a change of the agent, which the end of the turn compares with what it was given.
            #expect(copy.pendingChange(at: path) == path)
        }
        #expect(copy.base(of: "Edited.md")?.hash == ContentHash.sha256Hex(Data("given\n".utf8)))
    }

    @Test("tool calls running at once each bring the copy up to date with what they wrote")
    func parallelCalls() async throws {
        let env = try await Env()
        try Env.write(env.root, "First.md", "given\n")
        try Env.write(env.root, "Second.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        let changes = ACPToolChanges(copy: copy, maxFileBytes: 1_000, authorized: { true })
        let root = env.root
        // A call that names its file, then takes `before` milliseconds to write it and `after` to answer.
        func tool(_ path: String, before: Int, after: Int) -> MCPTool {
            MCPTool(name: "append_to_note", title: "", description: "", inputSchema: [:], readOnly: false) { _ in
                try changes.willChange(path)
                try await Task.sleep(for: .milliseconds(before))
                try Env.write(root, path, "from a tool\n")
                try await Task.sleep(for: .milliseconds(after))
                return ToolOutput([:])
            }
        }
        let first = changes.wrap(tool("First.md", before: 0, after: 200))
        let second = changes.wrap(tool("Second.md", before: 400, after: 0))

        async let one = first.handler(ToolArguments([:]))
        try await Task.sleep(for: .milliseconds(50))
        async let two = second.handler(ToolArguments([:]))
        _ = try await (one, two)

        for path in ["First.md", "Second.md"] {
            #expect(try String(contentsOf: copy.url(of: path), encoding: .utf8) == "from a tool\n")
        }
    }

    @Test("a change the agent made is found at the path, below it and under another spelling")
    func pendingChanges() async throws {
        let env = try await Env()
        try Env.write(env.root, "Folder/Removed.md", "given\n")
        try Env.write(env.root, "Linked/Note.md", "given\n")
        try Env.write(env.root, "Other.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        for path in ["Folder", "Linked", "Other.md"] { #expect(copy.pendingChange(at: path) == nil) }

        try FileManager.default.removeItem(at: copy.url(of: "Folder/Removed.md"))
        #expect(copy.pendingChange(at: "Folder") == "Folder/Removed.md")
        #expect(copy.pendingChange(at: "folder/removed.md") == "Folder/Removed.md")
        try Env.write(copy.workspace, "New/Made.md", "made\n")
        #expect(copy.pendingChange(at: "new/made.md") == "New/Made.md")
        // A link in the place of a folder is not followed.
        try FileManager.default.removeItem(at: copy.url(of: "Linked"))
        try FileManager.default.createSymbolicLink(
            at: copy.url(of: "Linked"), withDestinationURL: env.root.appendingPathComponent("Linked"))
        #expect(copy.pendingChange(at: "Linked/Note.md") == "Linked/Note.md")
        #expect(copy.pendingChange(at: "Other.md") == nil)
    }

    @Test("a folder renamed only in the case of its name is renamed in the copy too", arguments: [false, true])
    func caseOnlyRename(agentFile: Bool) async throws {
        let env = try await Env()
        try Env.write(env.root, "Folder/Note.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        // Something of the agent that keeps the old folder from being removed.
        if agentFile { try Env.write(copy.workspace, "Folder/scratch.txt", "mine") }
        try FileManager.default.moveItem(
            at: env.root.appendingPathComponent("Folder"), to: env.root.appendingPathComponent("folder"))

        copy.refresh(["Folder", "folder"], maxFileBytes: 1_000)

        let names = try FileManager.default.contentsOfDirectory(atPath: copy.workspace.path)
        #expect(names.contains("folder"))
        // On a volume that tells the cases apart, the old folder stays with what the agent has in it.
        if !FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Folder").path) {
            #expect(!names.contains("Folder") || agentFile)
        }
        #expect(copy.base(of: "folder/Note.md") != nil)
        #expect(copy.base(of: "Folder/Note.md") == nil)
        #expect(copy.pendingChange(at: "folder") == nil)
    }

    /// Whether the volume of the tests answers to a name in other cases (the default on macOS, not on Linux).
    private static let ignoresCase: Bool = {
        let probe = temporaryFile()
        FileManager.default.createFile(atPath: probe.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: probe) }
        let upper = probe.deletingLastPathComponent().appendingPathComponent(probe.lastPathComponent.uppercased())
        return FileManager.default.fileExists(atPath: upper.path)
    }()

    /// Every file agents may see below `root`, as the disk spells it, with its text.
    private static func files(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            var isFolder: ObjCBool = false
            let url = root.appendingPathComponent(path)
            guard !path.hasPrefix("."), !path.hasPrefix("Private"),
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue
            else { continue }
            result[path] = try Data(contentsOf: url)
        }
        return result
    }

    @Test("a path spelled in other cases than on the disk reaches the copy after every tool", .enabled(if: ignoresCase))
    func otherCases() async throws {
        let record = Self.temporaryFile()
        let env = try await Self.server(record: record)
        try Env.write(env.root, "Folder/Deep/Note.md", "first line\n")
        try Env.write(env.root, "Folder/Other.md", "other\n")
        try Env.write(env.root, "Folder/picture.png", "png")
        try await env.server.synchronize()

        try await env.live { port in
            try await connectAgent(port: port) { link in
                _ = try await link.next()
                try await link.send(#"{"event":"configure"}"#)
                try await link.open()
                let given = try Self.given(record)
                let name = try #require(env.workingCopies.first)
                let copy = env.workFolder.appendingPathComponent(name).appendingPathComponent("workspace")
                func use(_ tool: String, _ arguments: [String: JSONValue]) async throws {
                    let (_, reply) = try await Self.call(given, Self.tool(tool, arguments))
                    #expect(reply.contains("\"isError\":false"), "\(tool): \(reply)")
                    #expect(try Self.files(copy) == Self.files(env.root), "after \(tool) \(arguments)")
                }
                let data = JSONValue.string(Data("data".utf8).base64EncodedString())

                try await use("create_note", ["path": "folder/deep/New.md", "content": "new"])
                try await use("append_to_note", ["path": "FOLDER/deep/note.md", "text": "more"])
                try await use("edit_note", ["path": "folder/DEEP/note.md", "old_text": "first", "new_text": "1st"])
                try await use("move_note", ["from": "Folder/Deep/New.md", "to": "FOLDER/Moved.md"])
                try await use("move_note", ["from": "Folder/Moved.md", "to": "folder/MOVED.md"])
                try await use("write_attachment", ["name": "a.png", "data_base64": data, "note": "folder/other.md"])
                try await use("move_file", ["from": "folder/PICTURE.png", "to": "folder/deep/Image.png"])
                try await use("create_folder", ["path": "folder/deep/Sub"])
                try await use("create_note", ["path": "folder/deep/sub/In.md", "content": "in"])
                try await use("move_folder", ["from": "folder/deep/sub", "to": "FOLDER/Sub"])
                try await use("delete_note", ["path": "folder/OTHER.md"])
                let trash = env.root.appendingPathComponent(".trash")
                let trashed = try #require(
                    try FileManager.default.subpathsOfDirectory(atPath: trash.path).first { $0.hasSuffix("Other.md") })
                // The folder gets another spelling before the note comes back to it.
                try await use("move_folder", ["from": "Folder", "to": "folder"])
                try await use("restore_from_trash", ["path": .string(".trash/" + trashed)])
                try await use("delete_folder", ["path": "FOLDER/SUB"])
            }
            try await env.sessionsEnded()
        }
    }

    @Test("an edit the agent makes right after a file was put into the copy is seen", arguments: [false, true])
    func editAfterPlacing(replaced: Bool) async throws {
        let env = try await Env()
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        try Env.write(env.root, "Made.md", "from a tool\n")

        // As long as the text of the tool, written into the file or put in its place.
        copy.refresh(
            ["Made.md"], maxFileBytes: 1_000,
            afterPlacing: { path in
                try? Data("the agent's\n".utf8).write(to: copy.url(of: path), options: replaced ? .atomic : [])
            })

        #expect(try String(contentsOf: copy.url(of: "Made.md"), encoding: .utf8) == "the agent's\n")
        #expect(copy.pendingChange(at: "Made.md") == "Made.md")
        let base = try #require(copy.base(of: "Made.md"))
        #expect(base.hash == ContentHash.sha256Hex(Data("from a tool\n".utf8)))
        // The end of the turn compares only the size and the time: they must not be those of the edit.
        let file = try #require(ACPWorkingCopy.fileInfo(copy.url(of: "Made.md")))
        #expect(base.size != file.size || base.changed != file.changed)
    }

    @Test("a revoked token stops every write tool")
    func revoked() async throws {
        let env = try await Env()
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        let calls = LineBox()
        let tool = MCPTool(
            name: "empty_trash", title: "", description: "", inputSchema: [:], readOnly: false
        ) { _ in
            calls.add("called")
            return ToolOutput([:])
        }
        let wrapped = ACPToolChanges(copy: copy, maxFileBytes: 1_000, authorized: { false }).wrap(tool)
        await #expect(throws: ToolError.self) { try await wrapped.handler(ToolArguments([:])) }
        #expect(calls.lines.isEmpty)
    }

    @Test("with the tools switched off the session gets none and the hello does not announce them")
    func switchedOff() async throws {
        let record = Self.temporaryFile()
        let env = try await Self.server(tools: false, record: record)

        try await env.live { port in
            try await connectAgent(port: port) { link in
                let hello = try await link.next()
                #expect(hello == ACPSession.hello)
                try await link.send(#"{"event":"configure"}"#)
                try await link.open()
                #expect(try Self.servers(record).isEmpty)
            }
            try await env.sessionsEnded()
        }
    }

    @Test("the bridge does not start without the address and the token of a session")
    func bridgeWithoutSession() async {
        #expect(await SessionToolsBridge.run(environment: [:]) == false)
        let addressOnly = [ACPToolServer.addressVariable: "http://localhost/mcp"]
        #expect(await SessionToolsBridge.run(environment: addressOnly) == false)
    }

    @Test("the address of the tools is one a program on the server reaches")
    func addresses() {
        #expect(ACPToolServer.address(host: "0.0.0.0", port: 8080, vault: "a") == "http://127.0.0.1:8080/v/a/mcp")
        #expect(ACPToolServer.address(host: "::", port: 1, vault: "a b") == "http://[::1]:1/v/a%20b/mcp")
        #expect(ACPToolServer.address(host: "localhost", port: 2, vault: "a") == "http://localhost:2/v/a/mcp")
        #expect(ACPToolServer.address(host: "192.0.2.1", port: 2, vault: "a") == "http://192.0.2.1:2/v/a/mcp")
    }
}
