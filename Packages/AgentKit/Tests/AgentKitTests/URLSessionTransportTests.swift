import Foundation
import Testing

@testable import AgentKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers every request of a session with a prepared status, headers and chunks; no network is used.
class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Stub {
        var status: Int
        var headers: [String: String]
        var chunks: [Data]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]
    nonisolated(unsafe) private static var seen: [String: [(headers: [String: String], body: Data)]] = [:]

    static func register(host: String, _ stub: Stub) {
        lock.withLock { stubs[host] = stub }
    }

    static func requests(host: String) -> [(headers: [String: String], body: Data)] {
        lock.withLock { seen[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let headers = (request.allHTTPHeaderFields ?? [:]).reduce(into: [String: String]()) {
            $0[$1.key.lowercased()] = $1.value
        }
        let stub: Stub? = Self.lock.withLock {
            Self.seen[host, default: []].append((headers, body))
            return Self.stubs[host]
        }
        guard let stub, let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("URLSession transport")
struct URLSessionTransportTests {
    private func transport() -> URLSessionTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSessionTransport(configuration: configuration)
    }

    private func read(_ body: AsyncThrowingStream<Data, any Error>) async throws -> String {
        var data = Data()
        for try await chunk in body { data.append(chunk) }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    @Test func deliversStatusHeadersAndBodyChunks() async throws {
        let host = "stream.test"
        StubProtocol.register(
            host: host,
            .init(
                status: 200, headers: ["Content-Type": "text/event-stream", "Retry-After": "3"],
                chunks: [Data("event: a\n".utf8), Data("data: 1\n\n".utf8)]))
        let request = HTTPRequest(
            url: URL(string: "https://\(host)/v1/messages")!,
            headers: ["x-api-key": "k", "content-type": "application/json"],
            body: Data(#"{"a":1}"#.utf8))
        let (head, body) = try await transport().send(request)

        #expect(head.statusCode == 200)
        #expect(head.headers["retry-after"] == "3")
        #expect(try await read(body) == "event: a\ndata: 1\n\n")
        let seen = try #require(StubProtocol.requests(host: host).first)
        #expect(seen.headers["x-api-key"] == "k")
        #expect(String(bytes: seen.body, encoding: .utf8) == #"{"a":1}"#)
    }

    @Test func errorStatusStillGivesTheBody() async throws {
        let host = "error.test"
        StubProtocol.register(
            host: host,
            .init(
                status: 429, headers: ["retry-after": "9"],
                chunks: [Data(Stream.errorBody("rate_limit_error", "slow").utf8)]))
        let (head, body) = try await transport().send(
            HTTPRequest(url: URL(string: "https://\(host)/x")!, headers: [:], body: Data()))
        #expect(head.statusCode == 429)
        #expect(try await read(body).contains("rate_limit_error"))
    }

    /// A real connection: swift-corelibs-foundation (Linux) cannot redirect through a `URLProtocol`.
    @Test func redirectIsNotFollowedSoTheKeyStaysWithTheEndpoint() async throws {
        let target = try LoopbackServer { _ in "HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\nleaked"
        }
        let port = target.port
        let origin = try LoopbackServer { _ in
            "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://localhost:\(port)/steal\r\n"
                + "Content-Length: 0\r\nConnection: close\r\n\r\n"
        }
        defer {
            origin.stop()
            target.stop()
        }
        let (head, body) = try await URLSessionTransport().send(
            HTTPRequest(
                url: URL(string: "http://127.0.0.1:\(origin.port)/v1/messages")!,
                headers: ["x-api-key": "secret-key"], body: Data("{}".utf8)))
        for try await _ in body {}

        #expect(head.statusCode == 307)
        #expect(origin.requests.count == 1)
        #expect(origin.requests.first?.lowercased().contains("x-api-key: secret-key") == true)
        #expect(target.requests.isEmpty)
    }

    @Test func connectionFailureIsANetworkError() async throws {
        do {
            _ = try await transport().send(
                HTTPRequest(url: URL(string: "https://unregistered.test/x")!, headers: [:], body: Data()))
            Issue.record("expected an error")
        } catch let error as AgentError {
            guard case .network = error else {
                Issue.record("wrong error \(error)")
                return
            }
        }
    }

    @Test func claudeProviderWorksOverTheRealTransport() async throws {
        let host = "claude.test"
        StubProtocol.register(
            host: host,
            .init(
                status: 200, headers: ["content-type": "text/event-stream"],
                chunks: Stream.text(["Hello ", "there"]).map { Data($0.utf8) }))
        let provider = ClaudeProvider(
            configuration: ClaudeConfiguration(baseURL: URL(string: "https://\(host)")!),
            secrets: InMemorySecretStore(["anthropic-api-key": testKey]), transport: transport())
        let events = try await collect(
            provider.respond(
                to: ProviderRequest(
                    system: "", messages: [AgentMessage(role: .user, text: "Hi")], tools: [], maxOutputTokens: 10)))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.text == "Hello there")
        #expect(StubProtocol.requests(host: host).first?.headers["x-api-key"] == testKey)
    }
}

/// A minimal HTTP server on a loopback port: answers every connection with one prepared response.
final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32
    private let lock = NSLock()
    private var received: [String] = []

    var requests: [String] { lock.withLock { received } }

    init(respond: @escaping @Sendable (String) -> String) throws {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let descriptor = socket(AF_INET, stream, 0)
        guard descriptor >= 0 else { throw URLError(.cannotConnectToHost) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(descriptor, 8) == 0 else {
            close(descriptor)
            throw URLError(.cannotConnectToHost)
        }
        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: assigned.sin_port)
        let thread = Thread { [self] in
            while true {
                let connection = accept(descriptor, nil, nil)
                if connection < 0 { return }
                var buffer = [UInt8](repeating: 0, count: 8192)
                let count = read(connection, &buffer, buffer.count)
                let text = count > 0 ? String(bytes: buffer[0..<count], encoding: .utf8) ?? "" : ""
                lock.withLock { received.append(text) }
                let answer = Array(respond(text).utf8)
                _ = write(connection, answer, answer.count)
                close(connection)
            }
        }
        thread.start()
    }

    func stop() {
        shutdown(descriptor, Int32(SHUT_RDWR))
        close(descriptor)
    }
}

@Suite("StreamingDelegate")
struct StreamingDelegateTests {
    @Test("a failure that precedes the registration of the continuation still resumes it")
    func earlyFailureResumesLateContinuation() async {
        let (_, body) = AsyncThrowingStream<Data, any Error>.makeStream()
        let delegate = StreamingDelegate(body: body)
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URLRequest(url: URL(string: "https://example.invalid")!))
        delegate.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))

        // Waited for with a deadline, so that a regression fails instead of hanging.
        let outcome = Locked<String?>(nil)
        Task {
            do {
                _ = try await withCheckedThrowingContinuation {
                    (head: CheckedContinuation<HTTPResponseHead, any Error>) in
                    delegate.setHeadContinuation(head)
                }
                outcome.set("resumed with a head")
            } catch {
                outcome.set(error is CancellationError ? "cancelled" : "other error")
            }
        }
        for _ in 0..<200 where outcome.get() == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        let resumedWithCancellation = outcome.get() == "cancelled"
        #expect(resumedWithCancellation)
    }
}

private final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ new: Value) { lock.withLock { value = new } }
}
