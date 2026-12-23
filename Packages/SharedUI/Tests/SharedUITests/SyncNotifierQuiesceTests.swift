import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Holds whoever waits on it until it is released; ignores the cancellation, as the network does.
private final class NotifierGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private var holding = false

    var isHolding: Bool { lock.withLock { holding } }

    func wait() async {
        await withCheckedContinuation { next in
            let resumeNow = lock.withLock { () -> Bool in
                if released { return true }
                continuation = next
                holding = true
                return false
            }
            if resumeNow { next.resume() }
        }
    }

    func release() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { continuation = nil }
            return continuation
        }
        next?.resume()
    }
}

/// A socket that says nothing and ends when it is closed.
private final class IdleSocket: ChangeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private var iterator: AsyncThrowingStream<String, any Error>.AsyncIterator

    private let closed: @Sendable () -> Void

    init(closed: @escaping @Sendable () -> Void) {
        self.closed = closed
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    func receive() async throws -> String {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let text = try await local.next() else { throw SyncAdapterError.network("closed") }
        return text
    }

    func ping() async throws {}
    func close() {
        continuation.finish()
        closed()
    }
}

/// Remembers who connected where: the address and the password the notifier was made with.
private final class Connections: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var value: [String] { lock.withLock { all } }
    func add(_ text: String) { lock.withLock { all.append(text) } }

    private var ended = 0
    var closedCount: Int { lock.withLock { ended } }
    func closed() { lock.withLock { ended += 1 } }
}

private struct TaggedConnector: ChangeSocketConnector {
    let tag: String
    let connections: Connections

    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        connections.add("\(endpoint.url.absoluteString) \(tag)")
        return IdleSocket { [connections] in connections.closed() }
    }
}

/// Counts what reaches the network: the probes, and the notifiers that were asked for. The notifier is made the way
/// the live backend does it: the secret is read once, then it takes its time (the gate), then it connects.
private struct WatchedBackend: SyncBackend {
    let base: MemorySyncBackend
    let stores: InMemorySyncStores
    let gate: NotifierGate
    let connections = Connections()
    let counters = Counters()

    final class Counters: @unchecked Sendable {
        private let lock = NSLock()
        private var probes = 0
        private var notifiers = 0
        var probeCount: Int { lock.withLock { probes } }
        var notifierCount: Int { lock.withLock { notifiers } }
        func probed() { lock.withLock { probes += 1 } }
        func notified() { lock.withLock { notifiers += 1 } }
    }

    func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount {
        counters.probed()
        return try await base.probe(account, secret: secret)
    }

    func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter {
        try await base.makeAdapter(account: account, vault: vault)
    }

    func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine {
        try await base.makeEngine(
            account: account, vault: vault, principal: principal, allowMassDeletion: allowMassDeletion,
            preparation: preparation)
    }

    func makeNotifier(account: SyncAccount, vault: Vault) async throws -> ChangeNotifier? {
        counters.notified()
        guard case .webDAV(_, let password)? = try await stores.secret(for: vault.id),
            let base = account.webDAVBaseURL
        else { return nil }
        await gate.wait()
        let url = base.appendingPathComponent(".note62d/notify")
        return ChangeNotifier(
            endpoint: { NotificationEndpoint(url: url) },
            connector: TaggedConnector(tag: password, connections: connections))
    }
}

@MainActor
@Suite struct SyncNotifierQuiesceTests {
    private func service(_ rig: Rig, _ backend: WatchedBackend) -> SyncService {
        SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: rig.stores, backend: backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
    }

    @Test func theNotifierOfTheOldAccountHasEndedBeforeTheSecretsAreReplaced() async throws {
        let rig = try await Rig()
        let backend = WatchedBackend(base: rig.backend, stores: rig.stores, gate: NotifierGate())
        let service = service(rig, backend)
        service.start()
        // The notifier has read the secret of the old account and is held before it connects.
        #expect(await eventually { backend.gate.isHolding })
        var changed = service.account
        changed.webDAVURL = "https://example.test/other/"
        changed = try await rig.backend.probe(changed, secret: testSecret)
        changed.isEnabled = true
        let newSecret = SyncSecret.webDAV(user: "tester", password: "new-password")
        let saving = Task { @MainActor in try await service.save(changed, secret: newSecret) }
        try await Task.sleep(for: .milliseconds(300))
        // The replacement waits for the notifier: the old password is still the stored one.
        #expect(try await rig.stores.secret(for: rig.vault.id) == testSecret)
        backend.gate.release()
        try await saving.value
        #expect(try await rig.stores.secret(for: rig.vault.id) == newSecret)
        // The new notifier connects with the new password to the new address, and nothing else ever connected.
        #expect(await eventually { !backend.connections.value.isEmpty })
        #expect(
            backend.connections.value.allSatisfy { $0 == "https://example.test/other/.note62d/notify new-password" })
        service.stop()
    }

    @Test func nothingIsOpenedWhileTheSecretsCannotBeTrusted() async throws {
        let rig = try await Rig()
        var account = try #require(rig.stores.load(vault: rig.vault.id))
        account.testedAt = Date(timeIntervalSinceNow: -10 * 86400)  // old enough to be measured again
        try rig.stores.save(account, vault: rig.vault.id)
        let gate = NotifierGate()
        gate.release()
        let backend = WatchedBackend(base: rig.backend, stores: rig.stores, gate: gate)
        let service = service(rig, backend)
        service.secretsUntrusted = true
        service.start()
        service.appDidBecomeActive()
        try await Task.sleep(for: .milliseconds(400))
        #expect(backend.counters.notifierCount == 0)
        #expect(backend.counters.probeCount == 0)
        #expect(backend.connections.value.isEmpty)
        service.stop()
    }

    @Test func listeningToTheServerDoesNotKeepTheServiceAlive() async throws {
        let rig = try await Rig()
        let gate = NotifierGate()
        gate.release()
        let backend = WatchedBackend(base: rig.backend, stores: rig.stores, gate: gate)
        var owned: SyncService? = service(rig, backend)
        weak var released = owned
        owned?.start()
        #expect(await eventually { !backend.connections.value.isEmpty })
        // Dropped without `stop()`: the listening task must neither keep it nor stay connected.
        owned = nil
        #expect(await eventually { released == nil })
        #expect(await eventually { backend.connections.closedCount > 0 })
    }
}
