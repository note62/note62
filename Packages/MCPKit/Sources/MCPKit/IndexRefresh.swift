import Foundation
import IndexKit

/// Keeps the index of a long-running server up to date: a standalone server has no app that indexes the vault, so
/// without this its search and task views would stay at the state of the start. Runs `sync()` every `interval`
/// until the returned task is cancelled. A failed round is reported to `onError` and tried again later.
public func keepIndexFresh(
    _ indexer: VaultIndexer, every interval: Duration = .seconds(5),
    onError: @escaping @Sendable (Error) -> Void = { _ in }
) -> Task<Void, Never> {
    Task {
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { break }
            do {
                _ = try await indexer.sync()
            } catch is CancellationError {
                break
            } catch {
                onError(error)
            }
        }
    }
}
