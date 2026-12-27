import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import NIOCore
import SyncKit
import Testing

@testable import Note62dKit

/// The one-time upload link (docs/13, "Nahrávací odkaz"), with synthetic files.
private func call(
    _ client: any TestClientProtocol, _ method: String, _ params: [String: JSONValue], secret: String = writeSecret
) async throws -> JSONValue? {
    var headers = bearer(secret)
    headers[.contentType] = "application/json"
    headers[.accept] = "application/json, text/event-stream"
    return try await client.execute(uri: "/mcp", method: .post, headers: headers, body: rpc(method, params)) {
        json($0)?["result"]
    }
}

/// The path of a new link (`/upload/<key>`), or nil and the text of the refusal.
private func link(
    _ client: any TestClientProtocol, _ arguments: [String: JSONValue] = ["name": "scan.pdf"],
    secret: String = writeSecret
) async throws -> (path: String?, text: String) {
    let result = try await call(
        client, "tools/call", ["name": "request_upload", "arguments": .object(arguments)], secret: secret)
    let url = result?["structuredContent"]?["url"]?.stringValue
    let path = url.flatMap { $0.range(of: "/upload/").map { range in String(url![range.lowerBound...]) } }
    return (path, result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "")
}

private func send(
    _ client: any TestClientProtocol, _ path: String, _ bytes: Data, method: HTTPRequest.Method = .put
) async throws -> (status: HTTPResponse.Status, body: JSONValue?) {
    try await client.execute(uri: path, method: method, body: ByteBuffer(bytes: bytes)) { ($0.status, json($0)) }
}

private let file = Data((0..<2_097_152).map { UInt8(truncatingIfNeeded: $0 &* 7) })

private extension Env {
    var auditText: String {
        (try? String(contentsOf: base.appendingPathComponent("index-state/audit.log"), encoding: .utf8)) ?? ""
    }

    var stagedFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: base.appendingPathComponent("index-state/uploads").path)) ?? []
    }

    var attachments: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("attachments").path)) ?? [])
            .sorted()
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0

    func advance(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
    var now: @Sendable () -> Date { { self.lock.withLock { Date().addingTimeInterval(self.offset) } } }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}

struct UploadLinkTests {
    @Test func aFileIsStoredOnceAndNothingSecretIsLogged() async throws {
        let log = Log()
        let env = try await Env(log: { log.add($0) })
        let paths = Log()
        try await env.run { client in
            let made = try await link(client, ["name": "scan.pdf", "size": .int(file.count)])
            let path = try #require(made.path, "\(made.text)")
            paths.add(path)
            let stored = try await send(client, path, file)
            #expect(stored.status == .created)
            let name = try #require(stored.body?["path"]?.stringValue)
            #expect(stored.body?["link"]?.stringValue == "![[\(name.split(separator: "/").last ?? "")]]")
            #expect(try Data(contentsOf: env.root.appendingPathComponent(name)) == file)
            let value1 = try await send(client, path, file).status
            #expect(value1 == .notFound, "used")
            // POST works as PUT does; the same name never replaces the first file.
            let again = try #require(try await link(client).path)
            paths.add(again)
            let second = try await send(client, again, Data("x".utf8), method: .post)
            #expect(second.status == .created)
            #expect(second.body?["path"]?.stringValue != name)
        }
        #expect(env.attachments.count == 2)
        #expect(env.stagedFiles.isEmpty)
        let keys = paths.text.split(separator: "\n").map { String($0.split(separator: "/").last ?? "") }
        #expect(keys.count == 2)
        #expect(env.auditText.contains("\"tool\":\"upload\"") && env.auditText.contains("request_upload"))
        for secret in keys + [writeSecret] {
            #expect(!env.auditText.contains(secret))
            #expect(!log.text.contains(secret))
        }
    }

    @Test func twoUploadsAtOnceGetTwoNamesAndTheKeyIsCutFromALoggedPath() async throws {
        let env = try await Env()
        try await env.run { client in
            let one = try #require(try await link(client).path)
            let two = try #require(try await link(client).path)
            async let first = send(client, one, Data("one".utf8))
            async let second = send(client, two, Data("two".utf8))
            let both = try await [first, second]
            #expect(both.map(\.status) == [.created, .created])
            #expect(both[0].body?["path"]?.stringValue != both[1].body?["path"]?.stringValue)
        }
        #expect(env.attachments.count == 2)
        let route = env.server.route(path: "/upload/sesame", prefix: ([], []))
        #expect(LogPath.redacted("/upload/sesame", route: route, kind: .upload) == "/upload/<redacted>")
    }

    @Test func onlyATokenThatMayWriteIsOfferedTheTool() async throws {
        let env = try await Env(adjust: {
            $0.tokens.append(
                AccessToken(
                    name: "proposer", secret: "propose-secret-0123456789abcdef", permission: .write,
                    writeMode: .proposals))
        })
        try await env.run { client in
            for (secret, offered) in [
                (writeSecret, true), (readSecret, false), ("propose-secret-0123456789abcdef", false),
            ] {
                let tools = try await call(client, "tools/list", [:], secret: secret)?["tools"]?.arrayValue ?? []
                let names = tools.compactMap { $0["name"]?.stringValue }
                #expect(names.contains("request_upload") == offered, "\(secret.prefix(7))")
            }
        }
    }

    @Test func aPlaceThatIsNotForAgentsGivesNoLink() async throws {
        let env = try await Env()
        try await env.run { client in
            for arguments: [String: JSONValue] in [
                ["name": "a.pdf", "folder": "Private"], ["name": "a.pdf", "note": "Private/Tajné.md"],
                ["name": "a.pdf", "folder": ".note62"], ["name": "note.md"], ["name": "a/b.pdf"],
                ["name": "a.pdf", "size": .int(60_000_000)], ["name": "a.pdf", "sha256": "abc"],
            ] {
                let value2 = try await link(client, arguments).path
                #expect(value2 == nil, "\(arguments)")
            }
        }
        #expect(env.auditText.contains("refused"))
    }

    @Test func anExpiredAnUnknownAndAWrongKeyGetTheSameAnswerAndGuessingIsStopped() async throws {
        let clock = TestClock()
        var hooks = NoteServer.Hooks()
        hooks.uploadClock = clock.now
        let env = try await Env(adjust: { $0.rateLimit.failedLogins = 3 }, hooks: hooks)
        try await env.run { client in
            let path = try #require(try await link(client).path)
            clock.advance(31 * 60)
            let expired = try await send(client, path, Data("x".utf8))
            let unknown = try await send(client, "/upload/" + String(repeating: "0", count: 64), Data("x".utf8))
            #expect(expired.status == .notFound && unknown.status == .notFound)
            #expect(expired.body == unknown.body)
            _ = try await send(client, "/upload/guess", Data("x".utf8))
            let value3 = try await send(client, "/upload/guess", Data("x".utf8)).status
            #expect(value3 == .tooManyRequests)
        }
        #expect(env.attachments.isEmpty)
    }

    @Test func revokingTheTokenEndsItsLinks() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("up-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let path = base.appendingPathComponent("tokens.json")
        let store = TokenStore(path: path.path)
        let secret = try TokenCommands.add(
            NewToken(name: "agent", permission: "write", vaults: [], scopes: ["mcp"]), store: store,
            configuration: ServerConfiguration(vaultPath: base.path))
        let env = try await Env(adjust: { $0.tokenStore = path.path }, hooks: NoteServer.Hooks(registryInterval: 0))
        try await env.run { client in
            let made = try #require(try await link(client, secret: secret).path)
            try TokenCommands.revoke(name: "agent", store: store)
            let value4 = try await send(client, made, Data("x".utf8)).status
            #expect(value4 == .notFound)
        }
        #expect(env.attachments.isEmpty)
        #expect(env.auditText.contains("the token of the link is gone"))
    }

    @Test func aRefusedUploadStoresNothingAndTheLinkMayBeUsedAgain() async throws {
        let env = try await Env(adjust: { $0.uploads.maxBytes = 8 })
        try await env.run { client in
            let path = try #require(try await link(client, ["name": "a.bin", "size": .int(4)]).path)
            let value5 = try await send(client, path, Data("12345".utf8)).status
            #expect(value5 == .contentTooLarge)
            let value6 = try await send(client, path, Data("12".utf8)).status
            #expect(value6 == .badRequest, "shorter than declared")
            let value7 = try await send(client, path, Data("1234".utf8)).status
            #expect(value7 == .created)
            // The SHA-256 of "abc".
            let sum = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            let checked = try #require(try await link(client, ["name": "b.bin", "sha256": .string(sum)]).path)
            let value8 = try await send(client, checked, Data("abd".utf8)).status
            #expect(value8 == .unprocessableContent)
            let value9 = try await send(client, checked, Data("123456789".utf8)).status
            #expect(value9 == .contentTooLarge)
            let value10 = try await send(client, checked, Data("abc".utf8)).status
            #expect(value10 == .created)
        }
        #expect(env.attachments.count == 2)
        #expect(env.stagedFiles.isEmpty)
    }

    @Test func theLimitAndAnInterruptionWithoutAKnownSize() async throws {
        let env = try await Env(adjust: { $0.uploads.maxBytes = 8 })
        let writes = try #require(env.server.services.first?.writes)
        let grant = UploadGrant(
            vault: "default", token: "writer", secret: writeSecret,
            slot: try AttachmentSlot(
                name: "a.bin", note: nil, folder: nil, writes: writes, actor: WriteActor(name: "writer")),
            expires: Date().addingTimeInterval(60))
        let receiver = UploadReceiver(directory: env.base.appendingPathComponent("index-state/uploads"), maxBytes: 8)
        let tooMuch = AsyncStream<ByteBuffer> { pieces in
            pieces.yield(ByteBuffer(string: "12345"))
            pieces.yield(ByteBuffer(string: "6789"))
            pieces.finish()
        }
        await #expect(throws: UploadReceiver.Refusal.self) {
            _ = try await receiver.receive(tooMuch, contentLength: nil, grant: grant, stillAllowed: { true })
        }
        let broken = AsyncThrowingStream<ByteBuffer, any Error> { pieces in
            pieces.yield(ByteBuffer(string: "12"))
            pieces.finish(throwing: CancellationError())
        }
        do {
            _ = try await receiver.receive(broken, contentLength: nil, grant: grant, stillAllowed: { true })
            Issue.record("an interrupted upload was stored")
        } catch let refusal as UploadReceiver.Refusal {
            #expect(refusal.status == 400)
        }
        #expect(env.attachments.isEmpty)
        #expect(env.stagedFiles.isEmpty)
    }

    @Test func theNumberOfOpenLinksTheRateAndTheBytesOnTheWayAreLimited() async throws {
        let env = try await Env(adjust: {
            $0.uploads.maxOpenLinks = 2
            $0.uploads.maxBytes = 100
            $0.uploads.maxPendingBytes = 100
        })
        try await env.run { client in
            let first = try #require(try await link(client).path)
            let second = try #require(try await link(client).path)
            let value11 = try await link(client).path
            #expect(value11 == nil, "too many open")
            let uploads = env.server.uploads
            let key = String(first.dropFirst("/upload/".count))
            guard case .granted = await uploads.claim(key, vault: "default") else {
                Issue.record("not granted")
                return
            }
            // While it runs the link is busy, and another one does not fit in the bytes on the way.
            let value12 = try await send(client, first, Data("x".utf8)).status
            #expect(value12 == .conflict)
            let value13 = try await send(client, second, Data("x".utf8)).status
            #expect(value13 == .serviceUnavailable)
            #expect(env.auditText.contains("an upload with this link is running"))
            #expect(env.auditText.contains("too many uploads at once"))
            #expect(!env.auditText.contains(key))
            await uploads.release(key)
            let value14 = try await send(client, second, Data("x".utf8)).status
            #expect(value14 == .created)
        }
        let limited = try await Env(adjust: { $0.uploads.perMinute = 1 })
        try await limited.run { client in
            let value15 = try await link(client).path
            #expect(value15 != nil)
            let value16 = try await link(client).path
            #expect(value16 == nil)
        }
    }

    @Test func aBigAttachmentCallNamesTheUpload() async throws {
        let env = try await Env()
        try await env.run { client in
            let big = Data(repeating: 1, count: 700_001).base64EncodedString()
            let result = try await call(
                client, "tools/call",
                ["name": "write_attachment", "arguments": ["name": "a.bin", "data_base64": .string(big)]])
            #expect(result?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("request_upload") == true)
        }
    }

    @Test func theLimitsComeFromTheConfigurationFile() throws {
        var configuration = ServerConfiguration(vaultPath: "/vault")
        try ServerConfiguration.applyUploads(
            file: ["uploads": .table(["max_bytes": .integer(10), "per_minute": .integer(0)])], to: &configuration)
        #expect(configuration.uploads.maxBytes == 10 && configuration.uploads.perMinute == 0)
        #expect(throws: ConfigurationError.self) {
            try ServerConfiguration.applyUploads(
                file: ["uploads": .table(["max_open_links": .integer(0)])], to: &configuration)
        }
    }
}
