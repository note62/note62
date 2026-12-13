import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// A socket of the notifier the test drives.
private final class FakeSocket: ChangeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private let stream: AsyncThrowingStream<String, any Error>
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private var iterator: AsyncThrowingStream<String, any Error>.AsyncIterator
    private var closed = false

    init() {
        (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        iterator = stream.makeAsyncIterator()
    }

    var isClosed: Bool { lock.withLock { closed } }
    func changed() { continuation.yield(#"{"event":"changed","cursor":"e:2"}"#) }
    /// The greeting of a connection; the cursor is what the server is at.
    func hello(_ cursor: String? = nil) {
        continuation.yield(cursor.map { #"{"event":"hello","cursor":"\#($0)"}"# } ?? #"{"event":"hello"}"#)
    }
    func cut() { continuation.finish(throwing: SyncAdapterError.network("cut")) }

    func receive() async throws -> String {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let text = try await local.next() else { throw SyncAdapterError.network("closed") }
        return text
    }

    func ping() async throws {}

    func close() {
        lock.withLock { closed = true }
        continuation.finish()
    }
}

/// Gives a new socket for every connection and remembers them.
private final class FakeConnector: ChangeSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [FakeSocket] = []

    var sockets: [FakeSocket] { lock.withLock { all } }

    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        let socket = FakeSocket()
        socket.hello()
        lock.withLock { all.append(socket) }
        return socket
    }
}

private let notifySchedule = SyncSchedule(
    debounce: .milliseconds(60), maxDebounce: .milliseconds(300), interval: .seconds(300),
    backoffBase: .seconds(300), backoffMax: .seconds(300), notifyDelay: .milliseconds(20))

@MainActor
private struct Notified {
    let rig: Rig
    let connector = FakeConnector()
    let service: SyncService

    init(enabled: Bool = true, notifyDelay: Duration = .milliseconds(20), changeToken: Bool = false) async throws {
        rig = try await Rig(enabled: enabled)
        var backend = rig.backend
        if changeToken { backend.capabilities.insert(.changeToken) }
        var options = ChangeNotifier.Options()
        options.backoffBase = 0.01
        options.backoffMax = 0.05
        options.pollInterval = 3600
        let connector = connector
        backend.notifier = ChangeNotifier(
            endpoint: { NotificationEndpoint(url: URL(string: "wss://example.test/dav/.note62d/notify")!) },
            connector: connector, options: options)
        service = SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: rig.stores, backend: backend,
                keys: InMemoryVaultKeyStore(),
                schedule: SyncSchedule(
                    debounce: notifySchedule.debounce, maxDebounce: notifySchedule.maxDebounce,
                    interval: notifySchedule.interval, backoffBase: notifySchedule.backoffBase,
                    backoffMax: notifySchedule.backoffMax, notifyDelay: notifyDelay)))
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: rig.folder.url.appendingPathComponent(path).path)
    }
}

@MainActor
@Suite struct SyncNotificationTests {
    @Test func aNotificationStartsARunWithoutWaitingForTheInterval() async throws {
        let setup = try await Notified()
        setup.service.start()
        #expect(await eventually { setup.service.indicator == .synced })
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        let runs = setup.service.runCount
        _ = await setup.rig.backend.server.put("Z druhého zařízení.md", "# Nové\n")
        setup.connector.sockets[0].changed()
        #expect(await eventually { setup.exists("Z druhého zařízení.md") })
        #expect(setup.service.runCount == runs + 1)
        // The periodic run is five minutes away: only the notification can have started this one.
        #expect(await eventually { setup.service.nextRun.map { $0.timeIntervalSinceNow > 100 } == true })
        setup.service.stop()
    }

    @Test func aSteadyStreamOfNotificationsDoesNotPostponeTheRunForEver() async throws {
        // The server sends at most every 100 ms; the pause of the service is as long, so a pause that restarted with
        // every notification would never end.
        let setup = try await Notified(notifyDelay: .milliseconds(150))
        setup.service.start()
        #expect(await eventually { setup.service.indicator == .synced })
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        let runs = setup.service.runCount
        // The stream goes on until a run has started (the cap only keeps a pause that never ends from hanging the
        // test). The notifications that come while that run goes ask for one more, so how many runs there are by the
        // time of the check depends on the speed of the machine: the point is that the first one started.
        var sent = 0
        while setup.service.runCount == runs && sent < 400 {
            setup.connector.sockets[0].changed()
            sent += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(setup.service.runCount > runs)
        // The run started because the pause ran out while notifications were still coming, not because the cap ended
        // the loop (a pause that grew with every notification).
        #expect(sent < 400)
        setup.service.stop()
    }

    @Test func aBurstOfNotificationsIsOneRun() async throws {
        // The pause is long next to the time the five notifications take to arrive, also on a slow machine.
        let setup = try await Notified(notifyDelay: .milliseconds(200))
        setup.service.start()
        #expect(await eventually { setup.service.indicator == .synced })
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        let runs = setup.service.runCount
        for _ in 0..<5 { setup.connector.sockets[0].changed() }
        #expect(await eventually { setup.service.runCount > runs })
        try await Task.sleep(for: .milliseconds(500))
        #expect(setup.service.runCount == runs + 1)
        setup.service.stop()
    }

    @Test func aGreetingWithAnotherCursorStartsARunAndTheSameOneDoesNot() async throws {
        let setup = try await Notified(changeToken: true)
        setup.service.start()
        #expect(await eventually { setup.service.indicator == .synced })
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        let runs = setup.service.runCount
        let synced = try #require(setup.service.syncedCursor)
        // Nothing happened between the run and the connection.
        setup.connector.sockets[0].hello(synced)
        try await Task.sleep(for: .milliseconds(300))
        #expect(setup.service.runCount == runs)
        // The server is further than the run saw it: a change slipped in before the connection was open.
        _ = await setup.rig.backend.server.put("Mezi během a spojením.md", "# Nové\n")
        setup.connector.sockets[0].hello("a-newer-cursor")
        #expect(await eventually { setup.exists("Mezi během a spojením.md") })
        #expect(setup.service.runCount == runs + 1)
        setup.service.stop()
    }

    @Test func aConnectionThatCameBackStartsARunEvenWhileTheServiceBacksOff() async throws {
        let setup = try await Notified()
        setup.rig.backend.adapterHooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        setup.service.start()
        #expect(await eventually { setup.service.indicator == .error })
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        // The backoff is five minutes; the network is back, which the new connection says.
        setup.rig.backend.adapterHooks.setFault(nil)
        setup.connector.sockets[0].cut()
        #expect(await eventually { setup.service.indicator == .synced })
        #expect(setup.connector.sockets.count >= 2)
        setup.service.stop()
    }

    @Test func aNotificationDoesNotRunWhileTheUserHasToActFirst() async throws {
        let setup = try await Notified()
        try await setup.rig.stores.removeSecret(for: setup.rig.vault.id)
        setup.service.start()
        #expect(await eventually { setup.service.failure?.kind == .unauthorized })
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        let runs = setup.service.runCount
        setup.connector.sockets[0].changed()
        try await Task.sleep(for: .milliseconds(200))
        #expect(setup.service.runCount == runs)
        setup.service.stop()
    }

    @Test func stoppingTheServiceClosesTheConnection() async throws {
        let setup = try await Notified()
        setup.service.start()
        #expect(await eventually { !setup.connector.sockets.isEmpty })
        setup.service.stop()
        #expect(await eventually { setup.connector.sockets.allSatisfy(\.isClosed) })
    }

    @Test func aVaultWithoutSynchronizationOpensNoConnection() async throws {
        let setup = try await Notified(enabled: false)
        setup.service.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(setup.connector.sockets.isEmpty)
        setup.service.stop()
    }

    @Test func aNewAccountOpensTheConnectionAgain() async throws {
        let setup = try await Notified()
        setup.service.start()
        #expect(await eventually { setup.service.indicator == .synced })
        #expect(await eventually { setup.connector.sockets.count == 1 })
        var changed = setup.service.account
        changed.webDAVURL = "https://example.test/other/"
        changed = try await setup.rig.backend.probe(changed, secret: testSecret)
        changed.isEnabled = true
        try await setup.service.save(changed, secret: nil)
        #expect(await eventually { setup.connector.sockets.count == 2 })
        #expect(setup.connector.sockets[0].isClosed)
        setup.service.stop()
    }
}

@MainActor
@Suite struct SyncReprobeTests {
    private func rig(testedDaysAgo days: Double) async throws -> Rig {
        let rig = try await Rig()
        var account = try #require(rig.stores.load(vault: rig.vault.id))
        account.testedAt = Date(timeIntervalSinceNow: -days * 86400)
        try rig.stores.save(account, vault: rig.vault.id)
        return rig
    }

    @Test func anOldTestIsMeasuredAgain() async throws {
        let rig = try await rig(testedDaysAgo: 10)
        let service = rig.service()
        let before = try #require(service.account.testedAt)
        service.start()
        #expect(await eventually { service.account.testedAt.map { $0 > before.addingTimeInterval(86400) } == true })
        #expect(service.account.isEnabled)
        // The stored account has the new result as well.
        #expect(try #require(rig.stores.load(vault: rig.vault.id)?.testedAt) > before.addingTimeInterval(86400))
        #expect(await eventually { service.indicator == .synced })
        service.stop()
    }

    @Test func aRecentTestIsLeftAlone() async throws {
        let rig = try await rig(testedDaysAgo: 1)
        let service = rig.service()
        let before = try #require(service.account.testedAt)
        service.start()
        #expect(await eventually { service.indicator == .synced })
        #expect(service.account.testedAt == before)
        service.stop()
    }
}

@MainActor
@Suite struct SyncReprobeProtectionTests {
    @Test func aWorseResultIsBelievedOnlyWhenItComesTwice() async throws {
        let rig = try await Rig()
        var account = try #require(rig.stores.load(vault: rig.vault.id))
        account.testedAt = Date(timeIntervalSinceNow: -10 * 86400)
        try rig.stores.save(account, vault: rig.vault.id)
        var backend = rig.backend
        backend.protection = .none  // the server answered a passing error on the conditional PUT
        let service = SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: rig.stores, backend: backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
        let before = try #require(service.account.testedAt)
        service.start()
        #expect(await eventually { service.indicator == .synced })
        // The first time nothing changes.
        #expect(await eventually { service.reprobeDowngradeSeen && !service.reprobing })
        #expect(service.account.protection == .full)
        #expect(service.account.testedAt == before)
        // The second measurement (the next return to the foreground) confirms it.
        service.appDidBecomeActive()
        #expect(await eventually { service.account.protection == SyncProtection.none })
        service.stop()
    }
}
