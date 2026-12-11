import Foundation

@testable import SyncKit

/// Where an S3 adapter connects: a real service, or the in-process fake.
struct S3Endpoint: Sendable {
    var configuration: S3Configuration
    var credentials: any S3CredentialProvider
    var transport: any WebDAVTransport
    var profile: S3ServerProfile

    func adapter(pageSize: Int? = nil) -> S3Adapter {
        S3Adapter(
            configuration: configuration, credentials: credentials, profile: profile, transport: transport,
            pageSize: pageSize)
    }

    /// The adapter of the in-process fake: probes it first, like the app does when an account is set up.
    static func fake(
        _ server: FakeS3Server, configuration: S3Configuration = FakeS3Server.configuration()
    ) async throws -> S3Endpoint {
        let credentials = StaticS3CredentialProvider(FakeS3Server.credential)
        let profile = try await S3Adapter.probe(
            configuration: configuration, credentials: credentials, transport: server)
        return S3Endpoint(configuration: configuration, credentials: credentials, transport: server, profile: profile)
    }
}

extension FakeS3Server {
    static var credential: S3Credential { S3Credential(accessKeyID: accessKey, secretAccessKey: secretKey) }

    static func configuration(
        prefix: String = "vault", addressing: S3Configuration.Addressing = .pathStyle
    ) -> S3Configuration {
        S3Configuration(
            endpoint: URL(string: "http://fake.test:9000")!, region: "us-east-1", bucket: "notes", prefix: prefix,
            addressing: addressing)
    }
}

/// Fuzz backend over S3: all devices connect to one prefix, "another client" works through its own adapter.
final class S3FuzzBackend: FuzzBackend, @unchecked Sendable {
    private let endpoint: S3Endpoint
    private let raw: S3Adapter
    private let cleanup: @Sendable () async -> Void

    init(endpoint: S3Endpoint, cleanup: @escaping @Sendable () async -> Void = {}) {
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

/// A real service given by environment variables (`SYNCKIT_S3_ENDPOINT`, `SYNCKIT_S3_BUCKET`,
/// `SYNCKIT_S3_ACCESS_KEY`, `SYNCKIT_S3_SECRET_KEY`, optionally `SYNCKIT_S3_REGION` (`us-east-1`) and
/// `SYNCKIT_S3_ADDRESSING` (`path` or `virtual`)); the integration tests are skipped when `SYNCKIT_S3_ENDPOINT` is
/// not set.
struct S3IntegrationServer: Sendable {
    let endpoint: URL
    let region: String
    let bucket: String
    let addressing: S3Configuration.Addressing
    let credentials: StaticS3CredentialProvider

    static var configured: S3IntegrationServer? {
        let environment = ProcessInfo.processInfo.environment
        guard let text = environment["SYNCKIT_S3_ENDPOINT"], !text.isEmpty, let url = URL(string: text),
            let bucket = environment["SYNCKIT_S3_BUCKET"], !bucket.isEmpty
        else { return nil }
        let credential = S3Credential(
            accessKeyID: environment["SYNCKIT_S3_ACCESS_KEY"] ?? "",
            secretAccessKey: environment["SYNCKIT_S3_SECRET_KEY"] ?? "")
        return S3IntegrationServer(
            endpoint: url, region: environment["SYNCKIT_S3_REGION"] ?? "us-east-1", bucket: bucket,
            addressing: environment["SYNCKIT_S3_ADDRESSING"] == "virtual" ? .virtualHost : .pathStyle,
            credentials: StaticS3CredentialProvider(credential))
    }

    /// A fresh empty prefix in the bucket (the bucket is created when missing), with the measured profile.
    /// `cleanup` removes the objects.
    func freshEndpoint() async throws -> (endpoint: S3Endpoint, cleanup: @Sendable () async -> Void) {
        let transport = URLSessionTransport()
        let bucketLevel = S3Configuration(endpoint: endpoint, region: region, bucket: bucket, addressing: addressing)
        let bucketSession = S3Session(
            configuration: bucketLevel, credentials: credentials, transport: transport, now: { Date() })
        // Created when missing (200; 409 when it exists). A service whose key may not create buckets answers 403:
        // the bucket is then made beforehand.
        _ = try? await bucketSession.send("PUT")
        let configuration = S3Configuration(
            endpoint: endpoint, region: region, bucket: bucket, prefix: "note62-it-" + UUID().uuidString.lowercased(),
            addressing: addressing)
        let profile = try await S3Adapter.probe(
            configuration: configuration, credentials: credentials, transport: transport)
        let result = S3Endpoint(
            configuration: configuration, credentials: credentials, transport: transport, profile: profile)
        return (
            result,
            {
                let adapter = result.adapter()
                for entry in (try? await adapter.list(since: nil).entries) ?? [] {
                    try? await adapter.delete(entry.path, ifVersion: nil)
                }
            }
        )
    }
}
