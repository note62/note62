import Testing

@testable import SharedUI

/// Which vault takes the shared items on an iPad with windows of different vaults.
@MainActor @Suite struct ShareDestinationTests {
    @Test func windowBehindDoesNotReplaceTheVaultOfTheActiveOne() async throws {
        let (front, behind) = (try TempFolder(), try TempFolder())
        let active = try await makeSession(front)
        let inactive = try await makeSession(behind)
        defer {
            active.stop()
            inactive.stop()
        }
        let destination = ShareDestination()
        #expect(destination.offer(active, isActive: true))
        // The scan of the window behind ends later.
        #expect(!destination.offer(inactive, isActive: false))
        #expect(destination.session === active)
        // The same vault may write its folders again when its window is left.
        #expect(destination.offer(active, isActive: false))
        // The other window comes to the front.
        #expect(destination.offer(inactive, isActive: true))
        #expect(destination.session === inactive)
    }

    @Test func withoutAnActiveWindowTheFirstVaultIsTaken() async throws {
        let (first, second) = (try TempFolder(), try TempFolder())
        let gone = try await makeSession(first)
        let next = try await makeSession(second)
        defer { next.stop() }
        let destination = ShareDestination()
        #expect(destination.session == nil)
        // The background refresh: no window at all.
        #expect(destination.offer(gone, isActive: false))
        gone.stop()
        #expect(destination.session == nil)
        #expect(!destination.offer(gone, isActive: true))
        #expect(destination.offer(next, isActive: false))
    }
}
