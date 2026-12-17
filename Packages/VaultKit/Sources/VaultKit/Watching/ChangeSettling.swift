import Foundation

/// How a burst of changes (`git pull`, `checkout`, `rebase`, `stash`: hundreds of files in a moment) is turned into
/// a few batches. Small batches (an editor saving one note) pass at once; a big one waits until the burst is over.
public struct ChangeSettlingPolicy: Sendable, Equatable {
    /// A pending list this long is a burst: it is held back until nothing new arrived for ``quiet``.
    public var burstThreshold: Int
    /// How long nothing new has to arrive before a burst is delivered.
    public var quiet: Duration
    /// A burst that does not calm down is delivered at the latest after this long (the tree must not freeze while
    /// something keeps writing).
    public var maxWait: Duration
    /// More distinct changes than this are delivered as one ``VaultChange/rescan``: one scan of the vault is
    /// cheaper than a stat and a folder scan for every path.
    public var rescanThreshold: Int

    public init(burstThreshold: Int, quiet: Duration, maxWait: Duration, rescanThreshold: Int) {
        self.burstThreshold = burstThreshold
        self.quiet = quiet
        self.maxWait = maxWait
        self.rescanThreshold = rescanThreshold
    }

    public static let standard = ChangeSettlingPolicy(
        burstThreshold: 20, quiet: .milliseconds(300), maxWait: .seconds(2), rescanThreshold: 400)
}

extension Array where Element == VaultChange {
    /// One list for what was reported: duplicates removed, a `.rescan` swallows the rest, and a list longer than
    /// `rescanThreshold` becomes a `.rescan` (events say where to look, so looking at everything is always correct).
    public func coalesced(rescanThreshold: Int = ChangeSettlingPolicy.standard.rescanThreshold) -> [VaultChange] {
        if contains(.rescan) { return [.rescan] }
        let unique = deduplicated()
        return unique.count > rescanThreshold ? [.rescan] : unique
    }
}

/// The batches waiting for the consumer of ``AsyncStream/settled(_:)``.
private actor SettlingBuffer {
    private var pending: [VaultChange] = []
    private var arrivals = 0
    private var finished = false
    private var waiting: CheckedContinuation<Void, Never>?

    func add(_ batch: [VaultChange]) {
        pending += batch
        arrivals += 1
        wake()
    }

    func finish() {
        finished = true
        wake()
    }

    private func wake() {
        waiting?.resume()
        waiting = nil
    }

    /// Blocks until something is pending; `false` when the stream ended with nothing left.
    func waitForAny() async -> Bool {
        while pending.isEmpty {
            if finished || Task.isCancelled { return false }
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiting = $0 }
            } onCancel: {
                Task { await self.finish() }
            }
        }
        return true
    }

    struct State {
        var count: Int
        var arrivals: Int
        var finished: Bool
    }

    var state: State { State(count: pending.count, arrivals: arrivals, finished: finished) }

    func take() -> [VaultChange] {
        let batch = pending
        pending = []
        return batch
    }
}

/// What the consumer of ``AsyncStream/settled(_:)`` pulls one batch at a time (calls never overlap).
private final class Settler: @unchecked Sendable {
    let buffer = SettlingBuffer()
    let policy: ChangeSettlingPolicy
    private let clock = ContinuousClock()
    private var lastDelivery: ContinuousClock.Instant?

    init(policy: ChangeSettlingPolicy) { self.policy = policy }

    /// The next batch; `nil` when the source ended and nothing is left.
    func next() async -> [VaultChange]? {
        guard await buffer.waitForAny() else { return nil }
        let started = clock.now
        var seen = await buffer.state
        // A burst is a long list, or a callback that follows the previous delivery within the quiet time (a bulk
        // operation reaches us as many small callbacks, each smaller than the threshold).
        func holding() -> Bool {
            let following = lastDelivery.map { started - $0 < policy.quiet } ?? false
            return (seen.count >= policy.burstThreshold || following) && !seen.finished && !Task.isCancelled
                && clock.now - started < policy.maxWait
        }
        while holding() {
            try? await Task.sleep(for: policy.quiet)
            let now = await buffer.state
            if now.arrivals == seen.arrivals { break }
            seen = now
        }
        lastDelivery = clock.now
        return await buffer.take().coalesced(rescanThreshold: policy.rescanThreshold)
    }
}

extension AsyncStream where Element == [VaultChange] {
    /// The same changes in fewer, bigger batches (see ``ChangeSettlingPolicy``). The order of the first
    /// occurrences is kept; nothing is dropped except duplicates. The batches are pulled by the consumer: what
    /// arrives while it is busy is merged into the next one, so a slow consumer never builds a queue of batches.
    /// Ending the result ends the work on the source.
    public func settled(_ policy: ChangeSettlingPolicy = .standard) -> AsyncStream<[VaultChange]> {
        let settler = Settler(policy: policy)
        let source = self
        let reader = Task {
            for await batch in source { await settler.buffer.add(batch) }
            await settler.buffer.finish()
        }
        return AsyncStream<[VaultChange]>(
            unfolding: { await settler.next() },
            onCancel: { reader.cancel() })
    }
}
