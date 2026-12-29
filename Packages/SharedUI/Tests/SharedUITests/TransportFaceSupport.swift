import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// What `note62d` does when its encrypted transport is switched on (ADR 0008), in memory: the same files, shown to the
/// clients under tokens and with the header of the vault; what a client writes is opened and stored readable. The
/// versions of the files are those of the readable store, so they do not change when the mode is switched on.
final class TransportFace: @unchecked Sendable {
    private let lock = NSLock()
    private var cipher: VaultTransportCipher?
    private var header = Data()

    var isOn: Bool { lock.withLock { cipher != nil } }

    /// `note62d encryption init` and the restart that follows it.
    func switchOn(password: String) throws {
        let made = try VaultEncryption.makeVault(password: password, configuration: fastEncryption)
        let made2 = try VaultTransportCipher(key: made.key, header: made.header, policy: fastEncryption.policy)
        let encoded = try made.header.encoded()
        lock.withLock {
            cipher = made2
            header = encoded
        }
    }

    /// `note62d encryption disable` and the restart that follows it.
    func switchOff() { lock.withLock { cipher = nil } }

    var current: (cipher: VaultTransportCipher, header: Data)? {
        lock.withLock { cipher.map { ($0, header) } }
    }
}

/// The server in memory as a client sees it: readable until the face is on, then an encrypted store.
struct TransportFaceAdapter: SyncAdapter {
    static let headerVersion = "header-1"

    let inner: any SyncAdapter
    let face: TransportFace

    var identifier: String { inner.identifier }
    var capabilities: SyncCapabilities { inner.capabilities }

    func list(since token: String?) async throws -> RemoteListing {
        guard let (cipher, header) = face.current else { return try await inner.list(since: token) }
        let listing = try await inner.list(since: nil)
        var entries = try listing.entries.map { try sealed($0, cipher) }
        entries.append(
            RemoteFileInfo(path: VaultHeader.fileName, version: Self.headerVersion, size: Int64(header.count)))
        return RemoteListing(entries: entries.sorted { $0.path < $1.path }, token: nil, isComplete: true)
    }

    func stat(_ path: String) async throws -> RemoteFileInfo? {
        guard let (cipher, header) = face.current else { return try await inner.stat(path) }
        if path == VaultHeader.fileName {
            return RemoteFileInfo(path: path, version: Self.headerVersion, size: Int64(header.count))
        }
        return try await inner.stat(try cipher.decryptPath(path)).map { try sealed($0, cipher) }
    }

    func read(_ path: String) async throws -> RemoteFile {
        guard let (cipher, header) = face.current else { return try await inner.read(path) }
        if path == VaultHeader.fileName {
            return RemoteFile(
                info: RemoteFileInfo(path: path, version: Self.headerVersion, size: Int64(header.count)), data: header)
        }
        let plain = try cipher.decryptPath(path)
        let file = try await inner.read(plain)
        return RemoteFile(info: try sealed(file.info, cipher), data: try cipher.seal(file.data, path: plain))
    }

    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        guard let (cipher, _) = face.current else {
            return try await inner.write(path, data: data, condition: condition)
        }
        guard path != VaultHeader.fileName else { throw SyncAdapterError.rejected(path) }
        let plain = try cipher.decryptPath(path)
        let info = try await inner.write(plain, data: try cipher.open(data, path: plain), condition: condition)
        return try sealed(info, cipher)
    }

    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        if face.isOn { throw SyncAdapterError.rejected("MOVE") }
        return try await inner.move(from: source, to: destination)
    }

    func delete(_ path: String, ifVersion version: String?) async throws {
        guard let (cipher, _) = face.current else { return try await inner.delete(path, ifVersion: version) }
        try await inner.delete(try cipher.decryptPath(path), ifVersion: version)
    }

    private func sealed(_ info: RemoteFileInfo, _ cipher: VaultTransportCipher) throws -> RemoteFileInfo {
        RemoteFileInfo(
            path: try cipher.encryptPath(info.path), version: info.version,
            size: info.size + VaultTransportCipher.fileOverhead)
    }
}

/// ``MemorySyncBackend`` whose server can turn into the encrypted transport in the middle of a test.
struct TransportFaceBackend: SyncBackend {
    let base: MemorySyncBackend
    let face: TransportFace
    private let states = InMemoryStateStorage()
    private let history = InMemorySyncHistory()

    init(base: MemorySyncBackend, face: TransportFace) {
        self.base = base
        self.face = face
    }

    func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount {
        try await base.probe(account, secret: secret)
    }

    func probe(_ account: SyncAccount, secret: SyncSecret, headers: [String: String]) async throws -> SyncAccount {
        try await base.probe(account, secret: secret, headers: headers)
    }

    func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter {
        TransportFaceAdapter(inner: try await base.makeAdapter(account: account, vault: vault), face: face)
    }

    func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine {
        let adapter = try await preparation.prepare(try await makeAdapter(account: account, vault: vault))
        return SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: adapter, storage: states, history: history,
            options: SyncOptions(deviceName: "Test Mac"))
    }

    func makeNotifier(account: SyncAccount, vault: Vault) async throws -> ChangeNotifier? { nil }
}

/// What reached the readable store of the server, by operation and path.
final class StoreTraffic: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [(operation: String, path: String)] = []

    func note(_ operation: String, _ path: String) { lock.withLock { seen.append((operation, path)) } }
    func clear() { lock.withLock { seen = [] } }
    func paths(_ operation: String) -> [String] {
        lock.withLock { seen.filter { $0.operation == operation }.map(\.path).sorted() }
    }
}

/// One Mac of the conversion tests: a vault, a plain account for the server and the face of that server.
@MainActor
struct ConversionClient {
    let folder: TempFolder
    /// Holds the account file. It is kept here because a ``TempFolder`` nobody holds removes itself in the background,
    /// while the service writes the account into it.
    let support: TempFolder
    let vault: Vault
    let server = InMemoryRemoteServer()
    let face = TransportFace()
    let traffic = StoreTraffic()
    let keys = InMemoryVaultKeyStore()
    let service: SyncService
    let model: SyncSettingsModel

    init(files: [String: String]) throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        for (path, text) in files { try folder.write(path, text) }
        self.folder = folder
        self.support = support
        let vault = try Vault.open(at: folder.url)
        self.vault = vault
        let hooks = AdapterHooks()
        let traffic = traffic
        hooks.setInterleave { operation, path in traffic.note(operation, path) }
        let stores = InMemorySyncStores()
        let backend = TransportFaceBackend(
            base: MemorySyncBackend(server: server, hooks: hooks, deviceName: "Test Mac"), face: face)
        service = SyncService(
            vault: vault,
            services: SyncServices(
                accounts: FileSyncAccountStore(applicationSupport: support.url), credentials: stores, backend: backend,
                keys: keys, encryption: fastEncryption, schedule: fastSchedule))
        model = SyncSettingsModel(service: service)
    }

    /// Fills in the connection and turns the plain synchronization on, as a user without encryption does.
    func startPlainSynchronization() async {
        await model.load()
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "correct-horse-battery"
        await model.setEnabled(true)
        #expect(model.setupError == nil)
    }

    func text(_ path: String) -> String? {
        try? String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }
}
