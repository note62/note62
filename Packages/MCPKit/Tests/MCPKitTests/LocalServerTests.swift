import Foundation
import Testing
import VaultKit

@testable import MCPKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The local HTTP server over a copy of the sample vault: real sockets on the loopback, real requests.
private final class LocalEnv: @unchecked Sendable {
    let env: Env
    let server: LocalMCPServer
    let token = MCPToken.generate()
    let port: UInt16

    init(excluded: [String] = [], prepare: (URL) throws -> Void = { _ in }) async throws {
        env = try await Env(excluded: excluded, prepare: prepare)
        server = LocalMCPServer(token: token, port: 0)
        port = try server.start()
        server.setVault(env.configuration)
    }

    deinit { server.stop() }

    struct Reply {
        var status: Int
        var headers: [String: String]
        var body: Data
        var json: JSONValue? { JSONValue.parse(body) }
    }

    enum Credentials {
        case valid
        case missing
        case token(String)
    }

    /// One POST to `/mcp`, with the right token unless `credentials` say otherwise.
    func post(
        _ body: JSONValue, credentials: Credentials = .valid, session: String? = nil, headers: [String: String] = [:]
    ) async throws -> Reply {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = body.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch credentials {
        case .token(let given): request.setValue("Bearer \(given)", forHTTPHeaderField: "Authorization")
        case .valid: request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .missing: break
        }
        if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        var fields: [String: String] = [:]
        for (key, value) in http.allHeaderFields { fields["\(key)".lowercased()] = "\(value)" }
        return Reply(status: http.statusCode, headers: fields, body: data)
    }

    func rpc(_ method: String, _ params: [String: JSONValue] = [:], id: Int = 1) -> JSONValue {
        var params = params
        params["_meta"] = Env.modernMeta
        return ["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": .object(params)]
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async throws -> ToolResult {
        let reply = try await post(rpc("tools/call", ["name": .string(tool), "arguments": .object(arguments)]))
        #expect(reply.status == 200)
        let result = reply.json?["result"]
        return ToolResult(
            isError: result?["isError"]?.boolValue ?? true,
            text: result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "",
            data: result?["structuredContent"])
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct LocalServerTests {
    // MARK: Protocol over HTTP

    @Test func modernRequestsDiscoverListAndCallTools() async throws {
        let local = try await LocalEnv()
        let discover = try await local.post(local.rpc("server/discover"))
        #expect(discover.status == 200)
        #expect(discover.json?["result"]?["supportedVersions"] == ["2026-07-28"])

        let list = try await local.post(local.rpc("tools/list"))
        let names = list.json?["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        #expect(
            names == [
                "search_notes", "read_note", "list_notes", "get_backlinks", "list_tasks", "list_tags", "get_outline",
                "list_recent_notes", "list_favorites", "count_tasks",
                "list_journals", "get_daily_note",
                "get_vault_instructions", "list_habits", "get_habit",
            ])

        let found = try await local.call("search_notes", ["query": "zlutoucky KUN"])
        #expect(!found.isError)
        #expect(found.paths.contains("Resources/Český název s diakritikou.md"))
        let read = try await local.call("read_note", ["path": "Uvod.md"])
        #expect(!read.isError)
        #expect(read.data?["text"]?.stringValue?.isEmpty == false)
        let tags = try await local.call("list_tags")
        #expect(!tags.isError)
        let tasks = try await local.call("list_tasks", ["view": "no-date"])
        #expect(!tasks.isError)
        let folder = try await local.call("list_notes", ["folder": "Areas"])
        #expect(folder.paths.contains("Areas/Sport.md"))
    }

    @Test func legacyClientsInitializeWithTheirOwnSession() async throws {
        let local = try await LocalEnv()
        func initialize(id: Int) -> JSONValue {
            [
                "jsonrpc": "2.0", "id": .int(id), "method": "initialize",
                "params": [
                    "protocolVersion": "2025-11-25", "capabilities": [:],
                    "clientInfo": ["name": "test", "version": "1"],
                ],
            ]
        }
        let first = try await local.post(initialize(id: 1))
        #expect(first.status == 200)
        #expect(first.json?["result"]?["protocolVersion"] == "2025-11-25")
        #expect(first.json?["result"]?["instructions"]?.stringValue?.contains("only reads") == true)
        let sessionA = try #require(first.headers["mcp-session-id"])

        // A second client does its own handshake: it must not be told that the server is initialized already.
        let second = try await local.post(initialize(id: 1))
        let sessionB = try #require(second.headers["mcp-session-id"])
        #expect(second.json?["error"] == nil)
        #expect(sessionA != sessionB)

        let notice = try await local.post(
            ["jsonrpc": "2.0", "method": "notifications/initialized"], session: sessionA)
        #expect(notice.status == 202)
        #expect(notice.body.isEmpty)

        let list = try await local.post(
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"], session: sessionA)
        #expect(list.json?["result"]?["tools"]?.arrayValue?.count == 15)
        let call = try await local.post(
            [
                "jsonrpc": "2.0", "id": 3, "method": "tools/call",
                "params": ["name": "list_tags", "arguments": [:]],
            ], session: sessionB)
        #expect(call.json?["result"]?["isError"] == false)

        // A legacy request without a session has no handshake behind it.
        let bare = try await local.post(["jsonrpc": "2.0", "id": 4, "method": "tools/list"])
        #expect(bare.json?["error"]?["code"] == .int(RPCErrorCode.invalidParams))
        let unknown = try await local.post(
            ["jsonrpc": "2.0", "id": 5, "method": "tools/list"], session: "no-such-session")
        #expect(unknown.status == 404)
    }

    @Test func noVaultMeansServiceUnavailable() async throws {
        let local = try await LocalEnv()
        local.server.setVault(nil)
        let reply = try await local.post(local.rpc("tools/list"))
        #expect(reply.status == 503)
        local.server.setVault(local.env.configuration)
        #expect(try await local.post(local.rpc("tools/list")).status == 200)
    }

    // MARK: Authentication

    @Test func missingOrWrongTokenIsRefusedAndNothingRuns() async throws {
        let local = try await LocalEnv()
        let call = local.rpc("tools/call", ["name": "list_tags", "arguments": [:]])
        let missing = try await local.post(call, credentials: .missing)
        #expect(missing.status == 401)
        #expect(missing.headers["www-authenticate"]?.hasPrefix("Bearer") == true)
        #expect(missing.json == nil)
        for wrong in ["", "x", MCPToken.generate(), local.token + "x", String(local.token.dropLast())] {
            let reply = try await local.post(call, credentials: .token(wrong))
            #expect(reply.status == 401)
        }
        let basic = try await local.post(
            call, credentials: .missing, headers: ["Authorization": "Basic \(local.token)"])
        #expect(basic.status == 401)
        let right = try await local.post(call)
        #expect(right.status == 200)
    }

    @Test func aNewTokenReplacesTheOldOne() async throws {
        let local = try await LocalEnv()
        let old = local.token
        let new = MCPToken.generate()
        local.server.setToken(new)
        #expect(try await local.post(local.rpc("ping"), credentials: .token(old)).status == 401)
        #expect(try await local.post(local.rpc("ping"), credentials: .token(new)).status == 200)
        #expect(local.server.description?.token == new)
    }

    @Test func tokensAreRandomAndLongEnough() {
        let tokens = Set((0..<50).map { _ in MCPToken.generate() })
        #expect(tokens.count == 50)
        #expect(tokens.allSatisfy { $0.hasPrefix("n62_") && $0.count >= 40 })
        #expect(MCPToken.matches("abc", "abc"))
        #expect(!MCPToken.matches("abc", "abd"))
        #expect(!MCPToken.matches("abc", "abcd"))
        #expect(!MCPToken.matches("", "abc"))
    }

    // MARK: Endpoint rules without a socket

    @Test func hostAndOriginMustBeLoopback() async throws {
        let env = try await Env()
        let endpoint = MCPHTTPEndpoint(token: "secret") {
            MCPServer(info: MCPServerInfo(name: "t", version: "0"), tools: readOnlyNoteTools(env.configuration))
        }
        let ping: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "ping", "params": ["_meta": Env.modernMeta],
        ]
        let body = ping.serialized()
        func send(host: String?, origin: String? = nil, method: String = "POST", target: String = "/mcp") async -> Int {
            var headers = ["Authorization": "Bearer secret", "Content-Type": "application/json"]
            if let host { headers["Host"] = host }
            if let origin { headers["Origin"] = origin }
            return await endpoint.handle(
                HTTPRequest(method: method, target: target, headers: headers, body: body, localPort: 4000)
            ).status
        }
        #expect(await send(host: "127.0.0.1:4000") == 200)
        #expect(await send(host: "localhost:4000") == 200)
        #expect(await send(host: "LOCALHOST:4000") == 200)
        #expect(await send(host: "evil.example:4000") == 403)
        #expect(await send(host: "127.0.0.1:4001") == 403)
        #expect(await send(host: "127.0.0.1") == 403)
        #expect(await send(host: nil) == 403)
        #expect(await send(host: "127.0.0.1:4000", origin: "https://evil.example") == 403)
        #expect(await send(host: "127.0.0.1:4000", origin: "http://127.0.0.1:4000") == 200)
        #expect(await send(host: "127.0.0.1:4000", method: "GET") == 405)
        #expect(await send(host: "127.0.0.1:4000", target: "/other") == 404)
        #expect(await send(host: "127.0.0.1:4000", target: "/mcp?x=1") == 200)
    }

    @Test func aScopedTokenKeepsItsServersWhenTheMainOnesChange() async throws {
        let env = try await Env()
        let tools = readOnlyNoteTools(env.configuration)
        let make: @Sendable () -> MCPServer = { MCPServer(info: MCPServerInfo(name: "t", version: "0"), tools: tools) }
        let endpoint = MCPHTTPEndpoint(token: "main", serverFactory: make)
        endpoint.setScope(token: "scoped", factory: make)
        let ping: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "ping", "params": ["_meta": Env.modernMeta]]
        func send(_ token: String) async -> Int {
            let headers = [
                "Authorization": "Bearer \(token)", "Content-Type": "application/json", "Host": "127.0.0.1:4000",
            ]
            return await endpoint.handle(
                HTTPRequest(method: "POST", target: "/mcp", headers: headers, body: ping.serialized(), localPort: 4000)
            ).status
        }
        #expect(await send("main") == 200)
        #expect(await send("scoped") == 200)
        // Another vault is served (or none): the main token follows it, the scoped one does not.
        endpoint.setServerFactory(nil)
        #expect(await send("main") == 503)
        #expect(await send("scoped") == 200)
        // A revoked scoped token is refused like an unknown one.
        endpoint.setScope(token: "scoped", factory: nil)
        #expect(await send("scoped") == 401)
        #expect(await send("other") == 401)
    }

    @Test func aSessionOfAScopedTokenCannotBeUsedWithAnotherToken() async throws {
        let env = try await Env()
        let tools = readOnlyNoteTools(env.configuration)
        let make: @Sendable () -> MCPServer = { MCPServer(info: MCPServerInfo(name: "t", version: "0"), tools: tools) }
        let endpoint = MCPHTTPEndpoint(token: "main", serverFactory: make)
        endpoint.setScope(token: "scoped", factory: make)
        func send(_ token: String, _ method: String, session: String? = nil) async -> HTTPResponse {
            var headers = [
                "Authorization": "Bearer \(token)", "Content-Type": "application/json", "Host": "127.0.0.1:4000",
            ]
            if let session { headers["Mcp-Session-Id"] = session }
            let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": [:]]
            return await endpoint.handle(
                HTTPRequest(
                    method: "POST", target: "/mcp", headers: headers, body: message.serialized(), localPort: 4000))
        }
        let opened = await send("scoped", "initialize")
        let session = try #require(opened.headers["Mcp-Session-Id"])
        #expect(await send("scoped", "ping", session: session).status == 200)
        #expect(await send("main", "ping", session: session).status == 404)
        // The main servers change: the session of the scoped token stays, the ones of the main token end.
        let mainSession = try #require(await send("main", "initialize").headers["Mcp-Session-Id"])
        endpoint.setServerFactory(nil)
        #expect(await send("scoped", "ping", session: session).status == 200)
        #expect(await send("main", "ping", session: mainSession).status == 404)
    }

    @Test func clientConfigurationsCarryTheUrlAndTheToken() throws {
        let description = MCPServerDescription(url: URL(string: "http://127.0.0.1:47262/mcp")!, token: "n62_tok")
        let code = try #require(JSONValue.parse(Data(description.clientConfiguration(for: .claudeCode).utf8)))
        let entry = try #require(code["mcpServers"]?["note62"])
        #expect(entry["type"] == "http")
        #expect(entry["url"] == "http://127.0.0.1:47262/mcp")
        #expect(entry["headers"]?["Authorization"] == "Bearer n62_tok")
        let desktop = try #require(JSONValue.parse(Data(description.clientConfiguration(for: .claudeDesktop).utf8)))
        let command = try #require(desktop["mcpServers"]?["note62"])
        #expect(command["command"] == "npx")
        #expect(command["args"]?.arrayValue?.contains("http://127.0.0.1:47262/mcp") == true)
        #expect(command["env"]?["N62_AUTH"] == "Bearer n62_tok")
        #expect(description.acpServer["type"] == "http")
        #expect(description.acpServer["headers"]?.arrayValue?.first?["value"] == "Bearer n62_tok")
    }

    // MARK: What agents may see

    @Test func excludedFoldersAndLockedNotesAreNotReturned() async throws {
        let payload = "N62LOCK 1\n{\"ciphertext\":\"AAAA\"}\n"
        let local = try await LocalEnv(excluded: ["Resources"]) { root in
            try Data(payload.utf8).write(to: root.appendingPathComponent("Hesla.md.n62lock"))
            try Data(payload.utf8).write(to: root.appendingPathComponent("Resources/Tajne.md.n62lock"))
        }
        let search = try await local.call("search_notes", ["query": "zlutoucky KUN"])
        #expect(!search.isError)
        #expect(!search.paths.contains { $0.hasPrefix("Resources") })
        let hidden = try await local.call("read_note", ["path": "Resources/Český název s diakritikou.md"])
        #expect(hidden.isError)
        #expect(hidden.text.contains("not found"))
        let hiddenLock = try await local.call("read_note", ["path": "Resources/Tajne.md.n62lock"])
        #expect(hiddenLock.text.contains("not found"))
        let listing = try await local.call("list_notes")
        #expect(!listing.paths.contains { $0.hasPrefix("Resources") })
        let locked = listing.items.first { $0["path"] == "Hesla.md.n62lock" }
        #expect(locked?["type"] == "locked")
        let read = try await local.call("read_note", ["path": "Hesla.md.n62lock"])
        #expect(read.isError)
        #expect(read.text.contains("locked"))
        #expect(!read.text.contains("AAAA"))
        let tags = try await local.call("list_tags")
        #expect(!tags.text.contains("AAAA"))
    }

    @Test func theServerFollowsTheLiveIndex() async throws {
        let local = try await LocalEnv()
        let before = try await local.call("search_notes", ["query": "mimozemsky papousek"])
        #expect(before.paths.isEmpty)
        try local.env.write("Nova.md", "# Nova\n\nMimozemsky papousek.\n")
        try await local.env.sync()
        let after = try await local.call("search_notes", ["query": "mimozemsky papousek"])
        #expect(after.paths == ["Nova.md"])
    }

    // MARK: Network exposure

    @Test func listensOnTheLoopbackOnly() async throws {
        let local = try await LocalEnv()
        let address = try #require(local.server.address)
        #expect(address.host == "127.0.0.1")
        #expect(address.port == local.port)
        #expect(local.server.description?.url.host == "127.0.0.1")

        // The socket is bound to 127.0.0.1, so an address of another interface of this machine is refused.
        for other in Self.nonLoopbackAddresses() {
            #expect(Self.canConnect(host: other, port: local.port) == false, "reachable on \(other)")
        }
        #expect(Self.canConnect(host: "127.0.0.1", port: local.port))
    }

    @Test func stoppingClosesThePortAndItCanStartAgain() async throws {
        let local = try await LocalEnv()
        let port = local.port
        local.server.stop()
        #expect(!local.server.isRunning)
        try await Task.sleep(for: .milliseconds(500))
        #expect(Self.canConnect(host: "127.0.0.1", port: port) == false)
        let again = try local.server.start()
        #expect(local.server.isRunning)
        #expect(Self.canConnect(host: "127.0.0.1", port: again))
    }

    @Test func aTakenPortIsReported() async throws {
        let first = LocalMCPServer(token: "a", port: 0)
        let port = try first.start()
        defer { first.stop() }
        let second = LocalMCPServer(token: "b", port: port)
        #expect(throws: LoopbackListenerError.self) { try second.start() }
    }

    @Test func malformedRequestsGetAnErrorNotAHang() async throws {
        let local = try await LocalEnv()
        let oversized = String(repeating: "a", count: 20_000)
        let raw = [
            "GARBAGE\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(local.port)\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(local.port)\r\nTransfer-Encoding: chunked\r\n\r\n",
            "GET /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(local.port)\r\nX-Big: \(oversized)\r\n\r\n",
            "GET /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(local.port)\r\nHost: evil\r\n\r\n",
        ]
        let expected = [400, 411, 501, 431, 400]
        for (request, status) in zip(raw, expected) {
            let answer = Self.rawExchange(port: local.port, request: request)
            #expect(answer.hasPrefix("HTTP/1.1 \(status) "), "\(request.prefix(30)) -> \(answer.prefix(30))")
        }
    }

    @Test func aClientThatSendsSlowlyIsCutOffByTheTotalDeadline() async throws {
        // One byte every 300 ms never trips a timeout of a single read, but the whole request has 1 s.
        let listener = LoopbackHTTPListener(port: 0, requestTimeoutSeconds: 1) { _ in .text(200, "ok") }
        let port = try listener.start()
        defer { listener.stop() }
        let fd = try #require(Self.connect(host: "127.0.0.1", port: port))
        defer { close(fd) }
        #if canImport(Darwin)
        var noSigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        #endif
        let head = Array("GET /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-Slow: ".utf8)
        _ = head.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(300))
            _ = send(fd, "a", 1, Self.noSignal)
        }
        var chunk = [UInt8](repeating: 0, count: 512)
        let count = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        #expect(count > 0, "the server kept waiting")
        let answer = String(bytes: chunk[0..<max(count, 0)], encoding: .utf8) ?? ""
        #expect(answer.hasPrefix("HTTP/1.1 408 "), "\(answer.prefix(30))")
    }

    @Test func theSamePortIsFreeAsSoonAsStopReturns() throws {
        let first = LoopbackHTTPListener(port: 0) { _ in .text(200, "ok") }
        let port = try first.start()
        first.stop()
        let second = LoopbackHTTPListener(port: port) { _ in .text(200, "ok") }
        #expect(throws: Never.self) { try second.start() }
        second.stop()
    }

    // MARK: Socket helpers

    private static var noSignal: Int32 {
        #if canImport(Darwin)
        0
        #else
        Int32(MSG_NOSIGNAL)
        #endif
    }

    private static func nonLoopbackAddresses() -> [String] {
        var result: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var item: UnsafeMutablePointer<ifaddrs>? = first
        while let current = item {
            if let address = current.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) {
                let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                if ip >> 24 != 127 {
                    result.append("\(ip >> 24).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)")
                }
            }
            item = current.pointee.ifa_next
        }
        return result
    }

    private static func connect(host: String, port: UInt16) -> Int32? {
        #if canImport(Darwin)
        let type = SOCK_STREAM
        #else
        let type = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, type, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            close(fd)
            return nil
        }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // A non-blocking connect with a short wait: an address that drops packets must not stall the test.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var connected = result == 0
        if !connected, errno == EINPROGRESS {
            var item = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            if poll(&item, 1, 1000) > 0 {
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
                connected = error == 0
            }
        }
        guard connected else {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        return fd
    }

    private static func canConnect(host: String, port: UInt16) -> Bool {
        guard let fd = connect(host: host, port: port) else { return false }
        close(fd)
        return true
    }

    private static func rawExchange(port: UInt16, request: String) -> String {
        guard let fd = connect(host: "127.0.0.1", port: port) else { return "" }
        defer { close(fd) }
        _ = Array(request.utf8).withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        var answer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if count <= 0 { break }
            answer.append(contentsOf: chunk[0..<count])
        }
        return String(bytes: answer, encoding: .utf8) ?? ""
    }
}
