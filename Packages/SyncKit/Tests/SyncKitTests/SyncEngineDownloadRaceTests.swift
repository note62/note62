import Foundation
import Testing

@testable import SyncKit

/// Flag shared with the `@Sendable` store hook.
private final class Armed: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func take() -> Bool {
        lock.withLock {
            defer { value = false }; return value
        }
    }
}

@Suite struct SyncEngineDownloadRaceTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    @Test func aSameSizeEditBetweenTheDownloadAndTheBaseIsUploadedLater() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("a.md", "AAAA\n")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("a.md", "CCCC\n")
        try await mac.sync()

        let clock = self.clock
        let armed = Armed()
        await phone.local.setBeforeOperation { store, operation in
            if operation == "write" { armed.set() }
            guard operation == "stat", armed.take() else { return }
            await store.put("a.md", "BBBB\n")  // same length as the download, saved right after it was written
            clock.advance(by: 100)  // old enough for the recorded size and time to be trusted, were they recorded
        }
        try await phone.sync()
        await phone.local.setBeforeOperation(nil)

        let report = try await phone.sync(advance: 100)
        #expect(report.uploaded == ["a.md"])
        #expect(await server.text("a.md") == "BBBB\n")
    }

    @Test func theBaseIsRecordedAtTheTimeOfTheFirstSample() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("a.md", "AAAA\n")
        try await mac.sync()

        let clock = self.clock
        let armed = Armed()
        await phone.local.setBeforeOperation { _, operation in
            if operation == "write" { armed.set() }
            if operation == "read", armed.take() { clock.advance(by: 100) }  // a slow read-back
        }
        _ = try await phone.sync()
        await phone.local.setBeforeOperation(nil)

        let state = await phone.storage.state
        let recordedAt = try #require(state?.entries["a.md"]).recordedAt
        #expect(recordedAt < clock.now - 50)
    }
}
