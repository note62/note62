import Foundation
import Testing

@testable import SyncKit

/// Changes an object right after the adapter's `CopyObject` (or before it), as another client.
private final class InterferingTransport: WebDAVTransport, @unchecked Sendable {
    let server: FakeS3Server
    var beforeCopy: (@Sendable () -> Void)?
    var afterCopy: (@Sendable () -> Void)?
    init(_ server: FakeS3Server) { self.server = server }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        let isCopy = request.method == "PUT" && request.headers["x-amz-copy-source"] != nil
        if isCopy, let hook = beforeCopy {
            beforeCopy = nil
            hook()
        }
        let response = try await server.send(request)
        if isCopy, let hook = afterCopy {
            afterCopy = nil
            hook()
        }
        return response
    }
}

@Suite struct S3ReviewTests {
    private func adapter(_ fake: FakeS3Server, _ transport: any WebDAVTransport) async throws -> S3Adapter {
        var endpoint = try await S3Endpoint.fake(fake)
        endpoint.transport = transport
        return endpoint.adapter()
    }

    @Test func moveNeverDeletesASourceThatChangedAfterTheCopy() async throws {
        for quirks in [FakeS3Server.Quirks(), .init(honorsDeleteCondition: false)] {
            let fake = FakeS3Server(configuration: FakeS3Server.configuration(), quirks: quirks)
            let transport = InterferingTransport(fake)
            let adapter = try await adapter(fake, transport)
            _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
            transport.afterCopy = { fake.put("vault/a.md", Data("edited by another device".utf8)) }
            await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
                _ = try await adapter.move(from: "a.md", to: "b.md")
            }
            #expect(fake.data("vault/a.md") == Data("edited by another device".utf8))
        }
    }

    @Test func moveDoesNotCopyASourceThatChangedBeforeTheCopy() async throws {
        let fake = FakeS3Server(configuration: FakeS3Server.configuration())
        let transport = InterferingTransport(fake)
        let adapter = try await adapter(fake, transport)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        transport.beforeCopy = { fake.put("vault/a.md", Data("edited by another device".utf8)) }
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
            _ = try await adapter.move(from: "a.md", to: "b.md")
        }
        #expect(fake.data("vault/a.md") == Data("edited by another device".utf8) && fake.data("vault/b.md") == nil)
    }
}
