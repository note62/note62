import Foundation
import Testing

@testable import SyncKit

/// Forwards to the fake server, but a request made by a cancelled task fails like it does with `URLSession`.
private struct CancellationAwareTransport: WebDAVTransport {
    let server: FakeWebDAVServer

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        try Task.checkCancellation()
        return try await server.send(request)
    }
}

/// The temporary folder of the capability probe is on the server for a moment, in the vault of everybody who syncs
/// it: it must not be synchronized, and it must not stay when the probe is cancelled.
@Suite struct ProbeFolderTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!
    private static let leftover = WebDAVAdapter.probeFolderPrefix + "0000/probe.txt"

    private func adapter(_ server: FakeWebDAVServer) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: { _ in })
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: { _ in })
    }

    @Test func aFullListingDoesNotShowTheProbeFolder() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await adapter(server)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await adapter.write(Self.leftover, data: Data("p".utf8), condition: .createOnly)
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.map(\.path) == ["a.md"])
    }

    @Test func theChangesOfNote62dDoNotShowItEither() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let adapter = try await adapter(server)
        let first = try await adapter.list(since: nil)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await adapter.write(Self.leftover, data: Data("p".utf8), condition: .createOnly)
        let changes = try await adapter.list(since: first.token)
        #expect(!changes.isComplete)
        #expect(changes.entries.map(\.path) == ["a.md"])
    }

    @Test func aCancelledProbeStillRemovesItsFolder() async throws {
        let server = FakeWebDAVServer()
        let transport = CancellationAwareTransport(server: server)
        let probe = Task {
            try await WebDAVAdapter.probe(
                baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: transport,
                sleep: { _ in
                    // The user closes the settings while the probe waits: this task is cancelled.
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        await #expect(throws: (any Error).self) { _ = try await probe.value }
        #expect(server.filePaths().isEmpty)
        let deletes = server.recordedRequests().filter { $0.method == "DELETE" }
        #expect(!deletes.isEmpty)
    }

    @Test func aPassingErrorOnTheConditionalPutIsNotTakenForNoProtection() async throws {
        for status in [429, 503] {
            let server = FakeWebDAVServer(quirks: .init(conditionalPutStatus: status))
            await #expect(throws: SyncAdapterError.self) {
                _ = try await WebDAVAdapter.probe(
                    baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server,
                    sleep: { _ in })
            }
        }
        // A server that ignores the condition (answers with a success) has no protection, and that is a result.
        let ignoring = FakeWebDAVServer(quirks: .init(honorsConditions: false))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: ignoring, sleep: { _ in })
        #expect(!profile.conditionalMatch && !profile.conditionalCreate)
    }
}
