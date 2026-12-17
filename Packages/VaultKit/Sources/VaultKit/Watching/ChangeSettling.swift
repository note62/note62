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

extension AsyncStream where Element == [VaultChange] {
    /// The same changes in fewer, bigger batches (see ``ChangeSettlingPolicy``). The order of the first
    /// occurrences is kept; nothing is dropped except duplicates. Ending the result ends the work on the source.
    public func settled(_ policy: ChangeSettlingPolicy = .standard) -> AsyncStream<[VaultChange]> {
        let (result, continuation) = AsyncStream<[VaultChange]>.makeStream(bufferingPolicy: .unbounded)
        let buffer = SettlingBuffer()
        let source = self
        let reader = Task {
            for await batch in source { await buffer.add(batch) }
            await buffer.finish()
        }
        let emitter = Task {
            let clock = ContinuousClock()
            while await buffer.waitForAny() {
                let started = clock.now
                var seen = await buffer.state
                func holding() -> Bool {
                    seen.count >= policy.burstThreshold && !seen.finished && !Task.isCancelled
                        && clock.now - started < policy.maxWait
                }
                while holding() {
                    try? await Task.sleep(for: policy.quiet)
                    let now = await buffer.state
                    if now.arrivals == seen.arrivals { break }
                    seen = now
                }
                let batch = await buffer.take().coalesced(rescanThreshold: policy.rescanThreshold)
                if !batch.isEmpty { continuation.yield(batch) }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            reader.cancel()
            emitter.cancel()
        }
        return result
    }
}
