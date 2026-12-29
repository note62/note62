import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

let readSecret = "read-secret-0123456789abcdef"
let writeSecret = "write-secret-0123456789abcdef"
let feedSecret = "feed-secret-0123456789abcdef"

/// A small vault in a temporary folder with a server over it (no socket, no watcher).
final class Env: @unchecked Sendable {
    let base: URL
    let root: URL
    let server: NoteServer

    static func configuration(root: URL, index: URL) -> ServerConfiguration {
        var configuration = ServerConfiguration(vaultPath: root.path)
        configuration.indexDirectory = index.path
        configuration.excludedFolders = ["Private"]
        configuration.davEnabled = true
        // The WebSocket client of the tests always sends `Origin: ws://localhost` (without the port).
        configuration.allowedOrigins = ["ws://localhost"]
        configuration.timeZone = TimeZone(identifier: "Europe/Prague") ?? .gmt
        configuration.tokens = [
            AccessToken(name: "reader", secret: readSecret, permission: .read, scopes: [.mcp, .dav]),
            AccessToken(name: "writer", secret: writeSecret, permission: .write, scopes: [.mcp, .dav]),
        ]
        var work = CalendarFeed(name: "Work", secret: feedSecret)
        work.completedDays = 7
        configuration.feeds = [work]
        return configuration
    }

    init(
        ready: Bool = true, adjust: (inout ServerConfiguration) -> Void = { _ in },
        prepare: (ServerConfiguration) throws -> Void = { _ in },
        log: @escaping @Sendable (String) -> Void = { _ in }, hooks: NoteServer.Hooks = NoteServer.Hooks()
    ) async throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.write(
            root, "Plán.md",
            "# Plán\n\n- [ ] Odevzdat zprávu @2026-12-18 !!\n- [x] Hotovo @2026-12-01 done:2026-12-01\n")
        try Self.write(root, "Ostatní.md", "# Ostatní\n\nŽlutoučký kůň skáče.\n")
        try Self.write(root, "Private/Tajné.md", "# Tajné\n\n- [ ] Tajný úkol @2026-12-19\n")
        // Opening the vault once creates `.note62/vault.json`.
        _ = try Vault.open(at: root)
        var configuration = Self.configuration(root: root, index: base.appendingPathComponent("index"))
        adjust(&configuration)
        // What has to be there before the server starts (the files of `note62d encryption init`).
        try prepare(configuration)
        server = try NoteServer(configuration: configuration, extraTools: [], log: log, hooks: hooks)
        if ready { try await server.synchronize() }
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    static func write(_ root: URL, _ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func run(_ body: @escaping @Sendable (any TestClientProtocol) async throws -> Void) async throws {
        try await server.makeApplication().test(.router, body)
    }
}

func rpc(_ method: String, _ params: [String: JSONValue] = [:], id: Int = 1, modern: Bool = true) -> ByteBuffer {
    var params = params
    if modern { params["_meta"] = modernMeta }
    let message: JSONValue = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": .object(params)]
    return ByteBuffer(bytes: message.serialized())
}

let modernMeta: JSONValue = [
    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
    "io.modelcontextprotocol/clientCapabilities": [:],
]

func bearer(_ secret: String) -> HTTPFields {
    [.authorization: "Bearer \(secret)"]
}

func json(_ response: TestResponse) -> JSONValue? {
    JSONValue.parse(Data(response.body.readableBytesView))
}

func body(_ response: TestResponse) -> String {
    String(buffer: response.body)
}

extension ApplicationProtocol {
    /// `test(.live)` that does not hang unnoticed. A server that does not stop waits in a way that no cancellation
    /// ends, so a time limit of the test cannot help: the whole run is ended and the test is named.
    @discardableResult
    func testLive<Value: Sendable>(
        function: String = #function, _ body: @escaping @Sendable (any TestClientProtocol) async throws -> Value
    ) async throws -> Value {
        let name = Test.current?.name ?? function
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(180))
            preconditionFailure("the live server of the test '\(name)' did not stop within 3 minutes")
        }
        defer { watchdog.cancel() }
        return try await test(.live, body)
    }
}
