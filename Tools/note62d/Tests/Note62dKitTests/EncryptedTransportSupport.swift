import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// The helpers of the tests of the encrypted transport (ADR 0008): a server set up the way `note62d encryption init`
/// does it, and the devices of the app (engine, WebDAV adapter, encryption layer) that talk to it.

let transportPassword = "correct horse Příliš"

/// A cheap key derivation (the tests must not wait for 600 000 rounds), accepted by the server and by the clients.
let cheapEncryption = VaultEncryptionConfiguration(
    timeCost: 2, memoryKiB: 64, parallelism: 1,
    policy: VaultEncryptionPolicy(
        minimumTimeCost: 1, maximumTimeCost: 6, minimumMemoryKiB: 8, maximumMemoryKiB: 262_144, maximumParallelism: 4))

/// A server whose vault has the encrypted transport set up before it starts. `tamper` may change the files first.
struct EncryptedEnv {
    let env: Env
    let recoveryPhrase: String
    let files: TransportFiles

    init(
        password: String = transportPassword, adjust: (inout ServerConfiguration) -> Void = { _ in },
        log: @escaping @Sendable (String) -> Void = { _ in }, unmarked: Bool = false,
        tamper: (TransportFiles) throws -> Void = { _ in }
    ) async throws {
        var phrase = ""
        var found: TransportFiles?
        var hooks = NoteServer.Hooks()
        hooks.encryptionPolicy = cheapEncryption.policy
        env = try await Env(
            adjust: adjust,
            prepare: { configuration in
                phrase = try EncryptionCommands.initialize(
                    configuration: configuration, password: password, encryption: cheapEncryption
                ).recoveryPhrase
                // `init` marks the vault; a test of a server that is not required takes the mark away.
                if unmarked { try EncryptionMarker.remove(in: URL(fileURLWithPath: configuration.vaults[0].path)) }
                let opened = try NoteServer.openedVault(configuration, named: nil)
                let files = TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
                try tamper(files)
                found = files
            }, log: log, hooks: hooks)
        recoveryPhrase = phrase
        files = try #require(found)
    }
}

/// Everything that crossed the wire between the devices and the server.
final class WireRecorder: @unchecked Sendable {
    struct Exchange {
        var request: WebDAVRequest
        var response: WebDAVResponse
    }

    private let lock = NSLock()
    private var stored: [Exchange] = []
    var exchanges: [Exchange] { lock.withLock { stored } }

    func add(_ exchange: Exchange) { lock.withLock { stored.append(exchange) } }

    /// All the bytes that were sent or received (addresses, headers and bodies), as one text.
    var transcript: String {
        var text = ""
        for item in exchanges {
            text += "\(item.request.method) \(item.request.url.absoluteString)\n"
            for (name, value) in item.request.headers { text += "\(name): \(value)\n" }
            text += String(bytes: item.request.body ?? Data(), encoding: .utf8) ?? "" + "\n"
            for (name, value) in item.response.headers { text += "\(name): \(value)\n" }
            text += String(bytes: item.response.body, encoding: .utf8) ?? "" + "\n"
        }
        return text
    }

    /// The bodies as raw bytes, for a search for bytes that are no valid text.
    var bodies: [Data] { exchanges.flatMap { [$0.request.body ?? Data(), $0.response.body] } }
}

private struct RecordingTransport: WebDAVTransport {
    let inner: InProcessTransport
    let recorder: WireRecorder

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        let response = try await inner.send(request)
        recorder.add(WireRecorder.Exchange(request: request, response: response))
        return response
    }
}

let transportURL = URL(string: "http://sync.example/dav/")!

/// A device of the app: local files, an engine, and the encryption layer over the WebDAV adapter of the server.
final class TransportDevice: @unchecked Sendable {
    let local: InMemoryLocalStore
    let clock = TestClock()
    let engine: SyncEngine
    let remote: WebDAVAdapter
    let encrypted: EncryptedSyncAdapter
    let key: VaultKey

    init(
        _ client: any TestClientProtocol, name: String, password: String = transportPassword,
        recorder: WireRecorder = WireRecorder()
    ) async throws {
        let transport = RecordingTransport(inner: InProcessTransport(client: client), recorder: recorder)
        let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
        let profile = try await WebDAVAdapter.probe(
            baseURL: transportURL, credentials: credentials, transport: transport, sleep: { _ in })
        remote = WebDAVAdapter(baseURL: transportURL, credentials: credentials, profile: profile, transport: transport)
        let unlocked = try await VaultEncryption.unlock(remote, password: password, configuration: cheapEncryption)
        encrypted = unlocked.adapter
        key = unlocked.key
        let clock = clock
        local = InMemoryLocalStore(clock: clock)
        engine = SyncEngine(
            local: local, adapter: encrypted, storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: name, timeZone: .gmt), clock: { clock.now })
    }

    @discardableResult
    func sync() async throws -> SyncReport {
        clock.advance(by: 10)
        return try await engine.sync()
    }

    /// Edits as the user does: the clock moves first, so the file gets a new modification time.
    func edit(_ path: String, _ text: String) async {
        clock.advance(by: 10)
        await local.put(path, text)
    }
}

/// A request of a client that does not use the adapters of the app (a hostile or a broken one).
func rawRequest(
    _ client: any TestClientProtocol, _ method: HTTPRequest.Method, _ path: String, headers: HTTPFields = [:],
    body: Data? = nil
) async throws -> TestResponse {
    var all = bearer(writeSecret)
    for field in headers { all[field.name] = field.value }
    return try await client.execute(
        uri: "/dav/" + path, method: method, headers: all, body: body.map { ByteBuffer(bytes: $0) }
    ) { $0 }
}

extension HTTPRequest.Method {
    static let propfind = HTTPRequest.Method("PROPFIND")!
    static let mkcol = HTTPRequest.Method("MKCOL")!
}
