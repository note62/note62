import Foundation

@testable import SyncKit

/// One simulated device: local files, state, history and an engine connected to a shared in-memory server.
struct TestDevice: Sendable {
    let name: String
    let clock: TestClock
    let local: InMemoryLocalStore
    let storage: InMemoryStateStorage
    let history: InMemorySyncHistory
    /// The real history (retention, index) over memory; the engine feeds it together with `history`.
    let versions: StoredVersionHistory
    let hooks: AdapterHooks
    let engine: SyncEngine

    init(
        _ name: String, server: InMemoryRemoteServer, clock: TestClock,
        capabilities: SyncCapabilities = .full, options: ((inout SyncOptions) -> Void)? = nil,
        lock: SyncLockSupport? = nil, ignoringSuffixes: [String] = [], newNotes: NewNoteRules? = nil
    ) {
        let hooks = AdapterHooks()
        self.init(
            name, clock: clock, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks),
            hooks: hooks, options: options, lock: lock, ignoringSuffixes: ignoringSuffixes, newNotes: newNotes)
    }

    /// A device whose adapter is any adapter; `hooks` must be the ones the adapter was built with.
    init(
        _ name: String, clock: TestClock, adapter: any SyncAdapter, hooks: AdapterHooks,
        options: ((inout SyncOptions) -> Void)? = nil, lock: SyncLockSupport? = nil, ignoringSuffixes: [String] = [],
        versionStorage: any VersionHistoryStorage = InMemoryVersionHistoryStorage(), newNotes: NewNoteRules? = nil
    ) {
        self.name = name
        self.clock = clock
        local = InMemoryLocalStore(clock: clock, ignoringSuffixes: ignoringSuffixes)
        storage = InMemoryStateStorage()
        let history = InMemorySyncHistory()
        self.history = history
        let versions = StoredVersionHistory(
            storage: versionStorage, deviceName: name, calendar: Self.utcCalendar,
            clock: { [clock] in Date(timeIntervalSince1970: clock.now) })
        self.versions = versions
        self.hooks = hooks
        var syncOptions = SyncOptions(deviceName: name, timeZone: TimeZone(identifier: "UTC")!)
        options?(&syncOptions)
        engine = SyncEngine(
            local: local, adapter: adapter, storage: storage, history: CompositeSyncHistory([history, versions]),
            options: syncOptions, lock: lock, newNotes: newNotes,
            clock: { [clock] in clock.now })
    }

    static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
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
