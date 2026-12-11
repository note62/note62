import Foundation

@testable import SyncKit

/// One simulated device: local files, state, history and an engine connected to a shared in-memory server.
struct TestDevice: Sendable {
    let name: String
    let clock: TestClock
    let local: InMemoryLocalStore
    let storage: InMemoryStateStorage
    let history: InMemorySyncHistory
    let hooks: AdapterHooks
    let engine: SyncEngine

    init(
        _ name: String, server: InMemoryRemoteServer, clock: TestClock,
        capabilities: SyncCapabilities = .full, options: ((inout SyncOptions) -> Void)? = nil
    ) {
        let hooks = AdapterHooks()
        self.init(
            name, clock: clock, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks),
            hooks: hooks, options: options)
    }

    /// A device whose adapter is any adapter; `hooks` must be the ones the adapter was built with.
    init(
        _ name: String, clock: TestClock, adapter: any SyncAdapter, hooks: AdapterHooks,
        options: ((inout SyncOptions) -> Void)? = nil
    ) {
        self.name = name
        self.clock = clock
        local = InMemoryLocalStore(clock: clock)
        storage = InMemoryStateStorage()
        history = InMemorySyncHistory()
        self.hooks = hooks
        var syncOptions = SyncOptions(deviceName: name, timeZone: TimeZone(identifier: "UTC")!)
        options?(&syncOptions)
        engine = SyncEngine(
            local: local, adapter: adapter, storage: storage, history: history, options: syncOptions,
            clock: { [clock] in clock.now })
    }

    /// Lets time pass (so that edits get new modification times), then runs a synchronization.
    @discardableResult
    func sync(advance seconds: Double = 10) async throws -> SyncReport {
        clock.advance(by: seconds)
        return try await engine.sync()
    }

    /// Edits as the user: the clock moves first, so the file gets a new modification time.
    func edit(_ path: String, _ text: String) async {
        clock.advance(by: 10)
        await local.put(path, text)
    }
}
