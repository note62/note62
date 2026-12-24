import Combine
import Foundation
import Testing

@testable import SharedUI

@MainActor
struct DefaultsChangesTests {
    /// What the handler saw: every run and the thread it ran on.
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var threads: [Bool] = []

        func record() { lock.withLock { threads.append(Thread.isMainThread) } }
        var onMain: [Bool] { lock.withLock { threads } }
    }

    private func observe(_ defaults: UserDefaults) -> (Runs, AnyCancellable) {
        let changes = DefaultsChanges(defaults: defaults)
        let runs = Runs()
        let subscription = changes.publisher.sink { @Sendable in
            // Holds `changes` for as long as the subscription lives.
            withExtendedLifetime(changes) { runs.record() }
        }
        return (runs, subscription)
    }

    private func write(_ count: Int, to defaults: UserDefaults) async {
        nonisolated(unsafe) let defaults = defaults
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                for index in 0..<count { defaults.set(index, forKey: "key\(index)") }
                continuation.resume()
            }
        }
    }

    private func waitForRuns(_ runs: Runs) async throws {
        for _ in 0..<200 where runs.onMain.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // Late runs of the same burst are counted too.
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func aWriteOnABackgroundThreadIsHandledOnTheMainThread() async throws {
        let store = TestDefaults()
        let (runs, subscription) = observe(store.defaults)
        defer { subscription.cancel() }

        await write(1, to: store.defaults)
        try await waitForRuns(runs)

        #expect(runs.onMain == [true])
    }

    @Test func aWriteOnTheMainThreadIsHandledAtOnce() {
        let store = TestDefaults()
        let (runs, subscription) = observe(store.defaults)
        defer { subscription.cancel() }

        store.defaults.set(true, forKey: "key")

        #expect(runs.onMain == [true])
    }

    @Test func manyWritesInTheBackgroundAreHandledTogether() async throws {
        let store = TestDefaults()
        let (runs, subscription) = observe(store.defaults)
        defer { subscription.cancel() }

        await write(200, to: store.defaults)
        try await waitForRuns(runs)

        #expect(!runs.onMain.isEmpty)
        #expect(runs.onMain.count <= 3)
        #expect(runs.onMain.allSatisfy { $0 })
    }
}
