import Foundation
import Testing

@testable import SyncKit

@Suite struct CustomHeadersTests {
    private static let baseURL = URL(string: "https://fake.test/dav/vault/")!
    private static let secret = "gateway-secret-value-123"

    @Test func namesAreCheckedAndTheProtocolHeadersAreRefused() throws {
        try CustomHeaders.validate(name: "X-Gateway-Key", value: Self.secret)
        for name in [
            "Authorization", "authorization", "Host", "Content-Length", "Content-Type", "If-Match", "Depth",
            "Destination", "Transfer-Encoding", "Upgrade", "Sec-WebSocket-Key", "Proxy-Authorization", "Origin",
            "If", "Timeout", "Forwarded", "X-Forwarded-For", "X-Forwarded-Host", "X-HTTP-Method-Override",
            "X-HTTP-Method", "X-Method-Override",
        ] {
            #expect(throws: CustomHeaders.Problem.forbiddenName(name), "\(name)") {
                try CustomHeaders.validate(name: name)
            }
        }
        #expect(throws: CustomHeaders.Problem.emptyName) { try CustomHeaders.validate(name: "") }
        #expect(throws: CustomHeaders.Problem.invalidName("Bad Name")) { try CustomHeaders.validate(name: "Bad Name") }
        #expect(throws: CustomHeaders.Problem.invalidName("Name:")) { try CustomHeaders.validate(name: "Name:") }
        #expect(throws: CustomHeaders.Problem.invalidName("Název")) { try CustomHeaders.validate(name: "Název") }
        #expect(throws: CustomHeaders.Problem.invalidValue("X-A")) {
            try CustomHeaders.validate(name: "X-A", value: "")
        }
        #expect(throws: CustomHeaders.Problem.invalidValue("X-A")) {
            try CustomHeaders.validate(name: "X-A", value: "a\r\nX-Injected: 1")
        }
        #expect(throws: CustomHeaders.Problem.invalidValue("X-A")) {
            try CustomHeaders.validate(name: "X-A", value: "a\u{0}b")
        }
        #expect(throws: CustomHeaders.Problem.invalidValue("X-A")) {
            try CustomHeaders.validate(name: "X-A", value: String(repeating: "a", count: 5000))
        }
    }

    @Test func aSetOfNamesHasNoDuplicatesAndIsNotTooLong() throws {
        try CustomHeaders.validate(names: ["X-A", "X-B"])
        #expect(throws: CustomHeaders.Problem.duplicateName("x-a")) {
            try CustomHeaders.validate(names: ["X-A", "x-a"])
        }
        let many = (0...CustomHeaders.maximumCount).map { "X-\($0)" }
        #expect(throws: CustomHeaders.Problem.tooMany) { try CustomHeaders.validate(names: many) }
    }

    @Test func everyRequestOfTheAdapterCarriesTheHeadersAndNeverReplacesTheCredential() async throws {
        let server = FakeWebDAVServer()
        let headers = ["X-Gateway-Key": Self.secret, "authorization": "Bearer evil", "Host": "evil.test"]
        let credentials = StaticCredentialProvider(.bearer(token: "real"))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, extraHeaders: headers, sleep: { _ in })
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server,
            extraHeaders: headers, sleep: { _ in })
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await adapter.list(since: nil)
        _ = try await adapter.read("a.md")
        _ = try await adapter.move(from: "a.md", to: "b.md")
        try await adapter.delete("b.md", ifVersion: nil)

        let requests = server.recordedRequests()
        let expected: Set<String> = ["OPTIONS", "PROPFIND", "PUT", "GET", "MOVE", "DELETE", "MKCOL"]
        #expect(Set(requests.map(\.method)).isSuperset(of: expected))
        for request in requests {
            #expect(request.headers["X-Gateway-Key"] == Self.secret, "\(request.method)")
            #expect(request.headers["Authorization"] == "Bearer real")
            #expect(request.headers["Host"] == nil && request.headers["authorization"] == nil)
        }
    }

    @Test func theNotificationSocketGetsTheHeadersToo() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let credentials = StaticCredentialProvider(.bearer(token: "real"))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: { _ in })
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server,
            extraHeaders: ["X-Gateway-Key": Self.secret, "Sec-WebSocket-Key": "x"])
        let endpoint = try #require(try await adapter.notificationEndpoint())
        #expect(endpoint.url.absoluteString == "wss://fake.test/dav/vault/.note62d/notify")
        #expect(endpoint.headers["X-Gateway-Key"] == Self.secret)
        #expect(endpoint.headers["Authorization"] == "Bearer real")
        #expect(endpoint.headers["Sec-WebSocket-Key"] == nil)

        let plain = WebDAVAdapter(
            baseURL: URL(string: "http://h/dav/")!, credentials: credentials, profile: WebDAVServerProfile(),
            transport: server)
        #expect(try await plain.notificationEndpoint() == nil)
        let http = WebDAVAdapter(
            baseURL: URL(string: "http://h/dav/")!, credentials: credentials, profile: profile, transport: server)
        #expect(try await http.notificationEndpoint()?.url.scheme == "ws")
    }

    @Test func noValueEverShowsInADescriptionOrAnError() async throws {
        let server = FakeWebDAVServer(quirks: .init(requiredAuthorization: "Bearer other"))
        let credentials = StaticCredentialProvider(.bearer(token: "real-token-value"))
        let headers = ["X-Gateway-Key": Self.secret]
        let request = WebDAVRequest(
            method: "GET", url: Self.baseURL,
            headers: ["X-Gateway-Key": Self.secret, "Authorization": "Bearer real-token-value"])
        let endpoint = NotificationEndpoint(url: Self.baseURL, headers: headers)
        var texts = ["\(request)", "\(String(reflecting: request))", "\(endpoint)", "\(String(reflecting: endpoint))"]
        do {
            _ = try await WebDAVAdapter.probe(
                baseURL: Self.baseURL, credentials: credentials, transport: server, extraHeaders: headers,
                sleep: { _ in })
        } catch {
            texts.append("\(error)")
            texts.append((error as NSError).localizedDescription)
        }
        #expect(texts.count == 6)
        for text in texts {
            #expect(!text.contains(Self.secret))
            #expect(!text.contains("real-token-value"))
        }
    }
}
