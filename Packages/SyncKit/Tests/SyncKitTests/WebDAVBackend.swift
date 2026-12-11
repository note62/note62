import Foundation

@testable import SyncKit

/// Where a WebDAV adapter connects: a real server, or the in-process fake.
struct WebDAVEndpoint: Sendable {
    var baseURL: URL
    var credentials: any WebDAVCredentialProvider
    var transport: any WebDAVTransport
    var profile: WebDAVServerProfile

    func adapter() -> WebDAVAdapter {
        WebDAVAdapter(baseURL: baseURL, credentials: credentials, profile: profile, transport: transport)
    }
}

/// Fuzz backend over WebDAV: all devices connect to one folder, "another client" works through its own adapter.
final class WebDAVFuzzBackend: FuzzBackend, @unchecked Sendable {
    private let endpoint: WebDAVEndpoint
    private let raw: WebDAVAdapter
    private let cleanup: @Sendable () async -> Void

    init(endpoint: WebDAVEndpoint, cleanup: @escaping @Sendable () async -> Void = {}) {
        self.endpoint = endpoint
        raw = endpoint.adapter()
        self.cleanup = cleanup
    }

    var allowsInterleaving: Bool { endpoint.profile.protectsConcurrentWrites }

    func connect(device index: Int, roller: Roller, hooks: AdapterHooks) async throws -> any SyncAdapter {
        endpoint.adapter()
    }

    func put(_ path: String, _ data: Data) async throws {
        for _ in 0..<3 {
            let current = try await raw.stat(path)
            do {
                _ = try await raw.write(
                    path, data: data, condition: current.map { .matches(version: $0.version) } ?? .createOnly)
                return
            } catch SyncAdapterError.preconditionFailed {
                continue
            }
        }
        throw SyncAdapterError.preconditionFailed(path)
    }

    func remove(_ path: String) async throws { try await raw.delete(path, ifVersion: nil) }

    func data(_ path: String) async throws -> Data? {
        do { return try await raw.read(path).data } catch SyncAdapterError.notFound { return nil }
    }

    func snapshot() async throws -> [String: Data] {
        var result: [String: Data] = [:]
        for entry in try await raw.list(since: nil).entries { result[entry.path] = try await raw.read(entry.path).data }
        return result
    }

    func tearDown() async { await cleanup() }
}

/// A real server given by environment variables (`SYNCKIT_WEBDAV_URL`, `SYNCKIT_WEBDAV_USER`,
/// `SYNCKIT_WEBDAV_PASSWORD`); the integration tests are skipped when `SYNCKIT_WEBDAV_URL` is not set.
struct IntegrationServer: Sendable {
    let url: URL
    let credentials: StaticCredentialProvider

    static var configured: IntegrationServer? {
        let environment = ProcessInfo.processInfo.environment
        guard let text = environment["SYNCKIT_WEBDAV_URL"], !text.isEmpty, let url = URL(string: text) else {
            return nil
        }
        var credential: WebDAVCredential?
        if let user = environment["SYNCKIT_WEBDAV_USER"], !user.isEmpty {
            credential = .basic(user: user, password: environment["SYNCKIT_WEBDAV_PASSWORD"] ?? "")
        }
        return IntegrationServer(url: url, credentials: StaticCredentialProvider(credential))
    }

    /// Real time must pass for the server's clock: files written in the last seconds are "racy" (their version may
    /// repeat for other content), and the engine does not write over them until they are older.
    static func pause() async {
        try? await Task.sleep(for: .seconds(2.3))
    }

    /// A fresh empty folder on the server, with the measured profile. `cleanup` removes it.
    func freshEndpoint() async throws -> (endpoint: WebDAVEndpoint, cleanup: @Sendable () async -> Void) {
        let transport = URLSessionTransport()
        let parent = WebDAVSession(baseURL: url, credentials: credentials, transport: transport)
        let name = "note62-it-" + UUID().uuidString.lowercased()
        try await parent.ensureFolder(name)
        let root = url.appendingPathComponent(name, isDirectory: true)
        let profile = try await WebDAVAdapter.probe(baseURL: root, credentials: credentials, transport: transport)
        let endpoint = WebDAVEndpoint(baseURL: root, credentials: credentials, transport: transport, profile: profile)
        return (endpoint, { _ = try? await parent.send("DELETE", name, collection: true) })
    }
}
