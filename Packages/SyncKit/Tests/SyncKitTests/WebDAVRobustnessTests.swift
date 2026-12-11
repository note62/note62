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
