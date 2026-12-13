import Foundation
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// A device of the app against a running `note62d`: the engine, the adapter over real HTTP, and the notifier over a
/// real WebSocket. Nothing here runs by the clock: a run starts when the server says something changed (or the
/// connection came back), and the tests wait for what they expect to be true.
private final class Device: @unchecked Sendable {
    let adapter: WebDAVAdapter
    let local: InMemoryLocalStore
    let engine: SyncEngine
    let connector = TestChangeConnector()
    let runs = RunCounter()
    let greetings = GreetingCounter()

    init(port: Int, name: String) async throws {
        let url = try #require(URL(string: "http://localhost:\(port)/dav/"))
        let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
        let profile = try await WebDAVAdapter.probe(baseURL: url, credentials: credentials, sleep: { _ in })
        adapter = WebDAVAdapter(baseURL: url, credentials: credentials, profile: profile)
        let clock = TestClock()
        local = InMemoryLocalStore(clock: clock)
        engine = SyncEngine(
            local: local, adapter: adapter, storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: name, timeZone: .gmt))
    }

    /// Runs a synchronization at every event, like the service of the app does.
    func listen(poll: Bool) -> Task<Void, Never> {
        var options = ChangeNotifier.Options()
        options.backoffBase = 0.02
        options.backoffMax = 0.1
        options.pollInterval = 0
        let adapter = adapter
        let endpoint: @Sendable () async throws -> NotificationEndpoint = {
            guard let endpoint = try await adapter.notificationEndpoint() else { throw SyncAdapterError.server("x") }
            return endpoint
        }
        var pollCursor: (@Sendable () async throws -> String?)?
        if poll { pollCursor = { try await adapter.currentCursor() } }
        let notifier = ChangeNotifier(endpoint: endpoint, connector: connector, poll: pollCursor, options: options)
        let engine = engine
        let runs = runs
        let greetings = greetings
        // The notifier reads with the greetings on: the server sends `hello` only after it has subscribed to its
        // changes, so a greeting is the proof that a change made from now on will be told.
        let (events, notifications) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return Task {
            let watcher = Task {
                await notifier.watch(greetings: true) { event in
                    switch event {
                    case .greeting: greetings.add()
                    case .changed, .reconnected: notifications.yield()
                    }
                }
                notifications.finish()
            }
            defer { watcher.cancel() }
            for await _ in events {
                _ = try? await engine.sync()
                await runs.add()
            }
        }
    }
}

private final class GreetingCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var received: Int { lock.withLock { stored } }
    func add() { lock.withLock { stored += 1 } }
}

private actor RunCounter {
    private(set) var count = 0
    func add() { count += 1 }
}

struct NotifySyncTests {
    @Test func aChangeOnTheServerIsSynchronizedWithoutAnyPeriodicRun() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let mac = try await Device(port: port, name: "Mac")
            let phone = try await Device(port: port, name: "Phone")
            try await mac.engine.sync()
            #expect(await mac.local.text("Ostatní.md") != nil)
            let listening = mac.listen(poll: false)
            defer { listening.cancel() }
            // The notifier is up when the server has greeted it, which it does after it subscribed to the changes.
            // (In the app, a change that slips in before the greeting is caught by comparing the cursor of the
            // greeting with the one of the last run.)
            try await eventually("the notifier was never greeted") { mac.greetings.received > 0 }

            _ = try await phone.adapter.write("Z telefonu.md", data: Data("ahoj".utf8), condition: .createOnly)
            try await eventually("the change did not arrive") { await mac.local.text("Z telefonu.md") == "ahoj" }

            // The run that brought "ahoj" is counted only after it has ended, a moment after the file is there: wait
            // for it, or the count of the next run would be compared with one that is still to be made.
            try await eventually("the run of the first change never ended") { await mac.runs.count >= 1 }
            let before = await mac.runs.count
            let stat = try await phone.adapter.stat("Z telefonu.md")
            let remote = try #require(stat)
            _ = try await phone.adapter.write(
                "Z telefonu.md", data: Data("ahoj znovu".utf8), condition: .matches(version: remote.version))
            try await eventually("the rewrite did not arrive") { await mac.local.text("Z telefonu.md") == "ahoj znovu" }
            // The file is there while its run is still going; the run is counted when it ends.
            try await eventually("the run of the rewrite never ended") { await mac.runs.count > before }
            try await phone.adapter.delete("Z telefonu.md", ifVersion: nil)
            try await eventually("the deletion did not arrive") { await mac.local.text("Z telefonu.md") == nil }
        }
    }

    @Test func changesDuringAnOutageAreCaughtUpThroughTheCursor() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let mac = try await Device(port: port, name: "Mac")
            let phone = try await Device(port: port, name: "Phone")
            try await mac.engine.sync()
            let listening = mac.listen(poll: false)
            defer { listening.cancel() }
            try await eventually("the notifier never connected") { mac.connector.openCount > 0 }

            // The network goes away: no connection, no polling. The phone writes meanwhile.
            mac.connector.blocked = true
            mac.connector.cutAll()
            _ = try await phone.adapter.write("Během výpadku.md", data: Data("1".utf8), condition: .createOnly)
            _ = try await phone.adapter.write("Druhá.md", data: Data("2".utf8), condition: .createOnly)
            try await Task.sleep(for: .milliseconds(300))
            #expect(await mac.local.text("Během výpadku.md") == nil)

            mac.connector.blocked = false
            try await eventually("the changes were not caught up") {
                let first = await mac.local.text("Během výpadku.md")
                let second = await mac.local.text("Druhá.md")
                return first == "1" && second == "2"
            }
        }
    }

    @Test func theCursorIsPolledWhileThereIsNoConnection() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let mac = try await Device(port: port, name: "Mac")
            let phone = try await Device(port: port, name: "Phone")
            try await mac.engine.sync()
            let listening = mac.listen(poll: true)
            defer { listening.cancel() }
            try await eventually("the notifier never connected") { mac.connector.openCount > 0 }

            // The connection is down and stays down: only the polling can tell.
            mac.connector.blocked = true
            mac.connector.cutAll()
            try await Task.sleep(for: .milliseconds(200))
            _ = try await phone.adapter.write("Dotaz.md", data: Data("d".utf8), condition: .createOnly)
            try await eventually("the poll did not notice") { await mac.local.text("Dotaz.md") == "d" }
        }
    }

    @Test func aServerThatForgotItsLogMakesTheDeviceListEverything() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let mac = try await Device(port: port, name: "Mac")
            let phone = try await Device(port: port, name: "Phone")
            try await mac.engine.sync()
            let listening = mac.listen(poll: false)
            defer { listening.cancel() }
            try await eventually("the notifier never connected") { mac.connector.openCount > 0 }

            mac.connector.blocked = true
            mac.connector.cutAll()
            _ = try await phone.adapter.write("Před zapomenutím.md", data: Data("a".utf8), condition: .createOnly)
            // What a restart does to the log (here: the log is cut), so the cursor of the Mac is no good.
            await env.server.services[0].changes.invalidate()
            mac.connector.blocked = false
            try await eventually("the device did not list everything") {
                await mac.local.text("Před zapomenutím.md") == "a"
            }
        }
    }

    @Test func theCursorOfTheFirstRunIsTheOneOfTheServerAtTheTimeOfTheListing() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let mac = try await Device(port: port, name: "Mac")
            let phone = try await Device(port: port, name: "Phone")
            try await mac.engine.sync()
            // Written after the first run and before any notification: the next run finds it by the cursor alone.
            _ = try await phone.adapter.write("Mezi běhy.md", data: Data("m".utf8), condition: .createOnly)
            let report = try await mac.engine.sync()
            #expect(report.downloaded == ["Mezi běhy.md"])
        }
    }
}

#if canImport(Darwin)
/// The socket of the app itself (`URLSessionWebSocketTask`, macOS and iOS) against the server: the login by header,
/// the greeting, a change and the pong the server answers to a ping.
struct NotifyURLSessionTests {
    @Test func theAppSocketTalksToTheServer() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let phone = try await Device(port: port, name: "Phone")
            let endpoint = try #require(try await phone.adapter.notificationEndpoint())
            let socket = try await URLSessionChangeSocketConnector().connect(endpoint)
            defer { socket.close() }
            let hello = try await socket.receive()
            #expect(hello.contains("\"hello\""))
            // URLSession delivers the pong only while a read is pending, as the notifier's read loop keeps one.
            async let next = socket.receive()
            try await socket.ping()
            _ = try await phone.adapter.write("Přes URLSession.md", data: Data("u".utf8), condition: .createOnly)
            #expect(try await next.contains("\"changed\""))
        }
    }

    @Test func aWrongTokenFailsOnTheFirstRead() async throws {
        let env = try await Env()
        try await env.server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let url = try #require(URL(string: "ws://localhost:\(port)/dav/.note62d/notify"))
            let socket = try await URLSessionChangeSocketConnector().connect(
                NotificationEndpoint(url: url, headers: ["Authorization": "Bearer wrong-secret-0123456789abcdef"]))
            defer { socket.close() }
            await #expect(throws: (any Error).self) { _ = try await socket.receive() }
        }
    }
}
#endif
