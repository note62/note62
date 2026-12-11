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
        if (300..<400).contains(stub.status), let location = stub.headers["Location"].flatMap(URL.init(string:)) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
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

    @Test func redirectIsNotFollowedSoTheKeyStaysWithTheEndpoint() async throws {
        StubProtocol.register(
            host: "redirect.test", .init(status: 307, headers: ["Location": "https://other.test/steal"], chunks: []))
        StubProtocol.register(host: "other.test", .init(status: 200, headers: [:], chunks: [Data("leaked".utf8)]))
        let (head, _) = try await transport().send(
            HTTPRequest(
                url: URL(string: "https://redirect.test/v1/messages")!, headers: ["x-api-key": "secret-key"],
                body: Data()))
        #expect(head.statusCode == 307)
        #expect(StubProtocol.requests(host: "other.test").isEmpty)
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
