import Foundation
import VaultKit

extension VaultSession {
    /// The batches of changes the watcher reports (the application's own writes are in them too). The stream ends
    /// when the session stops. The agent panel finds what an agent changed in it.
    public func changes() -> AsyncStream<[VaultChange]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<[VaultChange]>.makeStream()
        changeObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.changeObservers[id] = nil }
        }
        return stream
    }

    func broadcast(_ batch: [VaultChange]) {
        for observer in changeObservers.values { observer.yield(batch) }
    }

    func finishChangeObservers() {
        for observer in changeObservers.values { observer.finish() }
        changeObservers = [:]
    }
}
