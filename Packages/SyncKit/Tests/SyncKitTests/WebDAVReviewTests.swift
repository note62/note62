import Foundation
import Testing

@testable import SyncKit

/// Runs `afterGET` once a `GET` was answered, so a test can rewrite the file between download and the next request.
private final class RewritingTransport: WebDAVTransport, @unchecked Sendable {
    let server: FakeWebDAVServer
    var afterGET: (@Sendable () async throws -> Void)?
    var afterPUT: (@Sendable () async throws -> Void)?
    init(_ server: FakeWebDAVServer) { self.server = server }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        let response = try await server.send(request)
        if request.method == "GET", let hook = afterGET {
            afterGET = nil
            try await hook()
        }
        if request.method == "PUT", let hook = afterPUT {
            afterPUT = nil
            try await hook()
        }
        return response
    }
}

/// Answers every `PROPFIND` of one folder with a `207` whose `response` carries a failure status.
private final class RefusingTransport: WebDAVTransport, @unchecked Sendable {
    let server: FakeWebDAVServer
    init(_ server: FakeWebDAVServer) { self.server = server }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        guard request.method == "PROPFIND", request.url.absoluteString.hasSuffix("/Locked/") else {
            return try await server.send(request)
        }
        let xml = """
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:">
              <d:response><d:href>/dav/vault/Locked/</d:href><d:status>HTTP/1.1 403 Forbidden</d:status></d:response>
            </d:multistatus>
            """
        return WebDAVResponse(status: 207, body: Data(xml.utf8))
    }
}

/// Answers a `PROPFIND` of one folder with a redirect.
private final class RedirectingTransport: WebDAVTransport, @unchecked Sendable {
    let server: FakeWebDAVServer
    let redirectedSuffix: String
    init(_ server: FakeWebDAVServer, redirecting suffix: String) {
        self.server = server
        redirectedSuffix = suffix
    }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        if request.method == "PROPFIND", request.url.absoluteString.hasSuffix(redirectedSuffix) {
            return WebDAVResponse(status: 301, headers: ["location": request.url.absoluteString + "/"])
        }
        return try await server.send(request)
    }
}

@Suite struct WebDAVReviewTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!
    private static let noETags = FakeWebDAVServer.Quirks(etags: false, honorsConditions: false, putReturnsETag: false)

    private func adapter(_ transport: any WebDAVTransport) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: transport, sleep: { _ in })
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: transport, sleep: { _ in })
    }

    @Test func fallbackVersionBelongsToTheDownloadedBytesNotToALaterRewrite() async throws {
        let server = FakeWebDAVServer(quirks: Self.noETags)
        let transport = RewritingTransport(server)
        let adapter = try await adapter(transport)
        _ = try await adapter.write("a.md", data: Data("old".utf8), condition: .createOnly)
        let before = try #require(try await adapter.stat("a.md"))
        transport.afterGET = {
            _ = try await adapter.write("a.md", data: Data("newer content".utf8), condition: .createOnly)
        }
        let file = try await adapter.read("a.md")
        #expect(file.data == Data("old".utf8))
        #expect(file.info.version == before.version)
        let after = try #require(try await adapter.stat("a.md"))
        #expect(!RemoteVersion.same(file.info.version, after.version))
    }

    @Test func hrefsUnderABasePathWithPercentSequencesAreDecodedOnce() {
        let session = WebDAVSession(
            baseURL: URL(string: "https://h/dav/a%2520/")!, credentials: StaticCredentialProvider(nil),
            transport: FakeWebDAVServer())
        #expect(session.relativePath(ofHref: "/dav/a%2520/note%2520.md")?.raw == "note%20.md")
        #expect(session.relativePath(ofHref: "/dav/a%20/note.md") == nil)
    }

    @Test func redirectedFolderListingFailsInsteadOfReportingTheFolderGone() async throws {
        let server = FakeWebDAVServer()
        let setup = try await adapter(server)
        _ = try await setup.write("Folder/a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await setup.write("b.md", data: Data("b".utf8), condition: .createOnly)
        let redirecting = try await adapter(RedirectingTransport(server, redirecting: "/Folder/"))
        await #expect(throws: SyncAdapterError.self) { _ = try await redirecting.list(since: nil) }
    }

    @Test func putWithoutETagDoesNotAdoptAnotherClientsRewrite() async throws {
        let server = FakeWebDAVServer(quirks: .init(putReturnsETag: false))
        let transport = RewritingTransport(server)
        let adapter = try await adapter(transport)
        transport.afterPUT = {
            let url = Self.baseURL.appendingPathComponent("a.md")
            let rewrite = WebDAVRequest(
                method: "PUT", url: url, headers: [:], body: Data("another client wrote more".utf8))
            _ = try await server.send(rewrite)
        }
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
            _ = try await adapter.write("a.md", data: Data("mine".utf8), condition: .createOnly)
        }
    }

    @Test func putWithoutETagMarksAVersionItCannotVerifyAsRacy() async throws {
        let server = FakeWebDAVServer(quirks: .init(putReturnsETag: false))
        let adapter = try await adapter(server)
        let info = try await adapter.write("a.md", data: Data("mine".utf8), condition: .createOnly)
        #expect(info.isRacy)  // the next run reads the content before trusting the version
    }

    @Test func aRefusedResourceInAMultistatusFailsTheListing() async throws {
        let server = FakeWebDAVServer()
        let setup = try await adapter(server)
        _ = try await setup.write("Locked/a.md", data: Data("a".utf8), condition: .createOnly)
        let refusing = try await adapter(RefusingTransport(server))
        await #expect(throws: SyncAdapterError.self) { _ = try await refusing.list(since: nil) }
    }

    @Test func multistatusKeepsFailureStatusesApart() throws {
        let xml = """
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:">
              <d:response><d:href>/a/</d:href><d:status>HTTP/1.1 403 Forbidden</d:status></d:response>
              <d:response><d:href>/b</d:href>
                <d:propstat><d:prop><d:getetag/></d:prop><d:status>HTTP/1.1 403 Forbidden</d:status></d:propstat></d:response>
              <d:response><d:href>/c</d:href>
                <d:propstat><d:prop><d:getetag>"x"</d:getetag></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                <d:propstat><d:prop><d:getlastmodified/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>
              </d:response>
            </d:multistatus>
            """
        let resources = try WebDAVMultistatus.parse(Data(xml.utf8))
        #expect(resources.map(\.failureStatus) == [403, 403, nil])
    }

    @Test func downloadWithoutETagInTheAnswerLeavesTheStatVersionUntrusted() async throws {
        let server = FakeWebDAVServer()
        let transport = StrippingTransport(server)
        let adapter = try await adapter(transport)
        _ = try await adapter.write("a.md", data: Data("AAAA".utf8), condition: .createOnly)
        transport.stripETagOfGET = true
        let file = try await adapter.read("a.md")
        #expect(file.data == Data("AAAA".utf8))
        #expect(file.info.isRacy)  // the version came from another request, the next run checks the content
    }
}

/// Removes the `ETag` from `GET` answers.
private final class StrippingTransport: WebDAVTransport, @unchecked Sendable {
    let server: FakeWebDAVServer
    var stripETagOfGET = false
    init(_ server: FakeWebDAVServer) { self.server = server }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        var response = try await server.send(request)
        if request.method == "GET", stripETagOfGET { response.headers["etag"] = nil }
        return response
    }
}
