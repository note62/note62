import Foundation
import Testing

@testable import SyncKit

@Suite struct WebDAVRobustnessTests {
    @Test func timeAndSizeVersionOfAFreshFileIsRacyUntilTheSecondIsOver() async throws {
        let server = FakeWebDAVServer(quirks: .init(etags: false, honorsConditions: false, putReturnsETag: false))
        let baseURL = URL(string: "http://fake.test/dav/vault/")!
        let credentials = StaticCredentialProvider(nil)
        let profile = try await WebDAVAdapter.probe(
            baseURL: baseURL, credentials: credentials, transport: server, sleep: { _ in })
        let adapter = WebDAVAdapter(
            baseURL: baseURL, credentials: credentials, profile: profile, transport: server, sleep: { _ in })
        _ = try await adapter.write("a.md", data: Data("fresh".utf8), condition: .createOnly)
        #expect(try await adapter.list(since: nil).entries.map(\.isRacy) == [true])
        server.advanceClock(5)
        #expect(try await adapter.list(since: nil).entries.map(\.isRacy) == [false])
    }

    @Test func refusalsOfOneRequestAreNotErrorsOfTheWholeRun() {
        #expect(WebDAVSession.failure(WebDAVResponse(status: 403), "PUT", path: "a.md") == .rejected("PUT: HTTP 403"))
        #expect(WebDAVSession.failure(WebDAVResponse(status: 423), "PUT", path: "a.md") == .rejected("PUT: HTTP 423"))
        #expect(!SyncAdapterError.rejected("x").abortsRun)
        #expect(WebDAVSession.failure(WebDAVResponse(status: 503), "PUT", path: "a.md").abortsRun)
        #expect(WebDAVSession.failure(WebDAVResponse(status: 429), "PUT", path: "a.md").abortsRun)
        let s3 = S3Session.failure(WebDAVResponse(status: 400), "PutObject", path: "a.md")
        #expect(s3 == .rejected("PutObject: HTTP 400"))
    }
}

/// A server that answers every `PROPFIND` with a listing under another path than the one asked for.
private struct ForeignListingTransport: WebDAVTransport {
    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:"><d:response><d:href>/elsewhere/</d:href><d:propstat><d:prop>\
            <d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>\
            </d:response><d:response><d:href>/elsewhere/a.md</d:href><d:propstat><d:prop><d:resourcetype/>\
            <d:getetag>"1"</d:getetag><d:getcontentlength>1</d:getcontentlength></d:prop>\
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
            """
        return WebDAVResponse(status: 207, headers: [:], body: Data(xml.utf8))
    }
}

@Suite struct WebDAVForeignListingTests {
    @Test func aListingOutsideTheBaseURLIsAnErrorNotAnEmptyVault() async throws {
        let adapter = WebDAVAdapter(
            baseURL: URL(string: "http://fake.test/dav/")!, credentials: StaticCredentialProvider(nil),
            profile: WebDAVServerProfile(), transport: ForeignListingTransport())
        await #expect(throws: SyncAdapterError.self) { try await adapter.list(since: nil) }
    }
}

private final class RecordingTransport: WebDAVTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [WebDAVRequest] = []
    var requests: [WebDAVRequest] {
        lock.withLock { seen }
    }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        lock.withLock { seen.append(request) }
        return WebDAVResponse(status: 204)
    }
}

@Suite struct WebDAVExtraHeaderTests {
    @Test func aGatewayHeaderNeverReplacesAHeaderOfTheRequest() async throws {
        let transport = RecordingTransport()
        let session = WebDAVSession(
            baseURL: URL(string: "http://fake.test/dav/")!,
            credentials: StaticCredentialProvider(.bearer(token: "real")),
            transport: transport,
            extraHeaders: [
                "x-gateway-key": "gate", "IF-MATCH": "\"gateway\"", "destination": "elsewhere", "Depth": "infinity",
                "authorization": "Bearer gateway", "content-type": "text/evil",
            ])
        _ = try await session.send(
            "PUT", "a.md",
            headers: ["If-Match": "\"mine\"", "Destination": "mine", "depth": "1", "Content-Type": "text/plain"],
            body: Data())
        let sent = try #require(transport.requests.first).headers
        func value(_ name: String) -> [String] {
            sent.filter { $0.key.lowercased() == name }.map(\.value)
        }
        #expect(value("x-gateway-key") == ["gate"])
        #expect(value("if-match") == ["\"mine\""])
        #expect(value("destination") == ["mine"])
        #expect(value("depth") == ["1"])
        #expect(value("content-type") == ["text/plain"])
        #expect(value("authorization") == ["Bearer real"])
    }
}
