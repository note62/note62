import Foundation
import Testing

@testable import SyncKit

/// Removes the `ETag` from `PutObject` answers and runs `afterPUT` once such a request was applied.
private final class PutRewritingTransport: WebDAVTransport, @unchecked Sendable {
    let server: FakeS3Server
    var afterPUT: (@Sendable () -> Void)?
    init(_ server: FakeS3Server) { self.server = server }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        var response = try await server.send(request)
        if request.method == "PUT", request.headers["x-amz-copy-source"] == nil, afterPUT != nil {
            response.headers["etag"] = nil
            let hook = afterPUT
            afterPUT = nil
            hook?()
        }
        return response
    }
}

@Suite struct S3PutTrustTests {
    private func adapter(_ fake: FakeS3Server, _ transport: any WebDAVTransport) async throws -> S3Adapter {
        var endpoint = try await S3Endpoint.fake(fake)
        endpoint.transport = transport
        return endpoint.adapter()
    }

    @Test func putWithoutETagStaysUntrustedWhenTheObjectLacksTheHash() async throws {
        let fake = FakeS3Server(configuration: FakeS3Server.configuration())
        let transport = PutRewritingTransport(fake)
        let adapter = try await adapter(fake, transport)
        // The answer has no ETag; another client replaces the object (same size, no hash metadata) before the HEAD.
        transport.afterPUT = { fake.put("vault/a.md", Data("XXXX".utf8)) }
        let info = try await adapter.write("a.md", data: Data("mine".utf8), condition: .createOnly)
        #expect(info.isRacy)
    }

    @Test func putWithoutETagIsTrustedWhenTheHashOfTheObjectMatches() async throws {
        let fake = FakeS3Server(configuration: FakeS3Server.configuration())
        let transport = PutRewritingTransport(fake)
        let adapter = try await adapter(fake, transport)
        transport.afterPUT = {}
        let info = try await adapter.write("a.md", data: Data("mine".utf8), condition: .createOnly)
        #expect(!info.isRacy)
    }
}
