import Foundation

/// Runs blocking work (reading and scanning the vault, SQLite, key derivation) off the main thread on a dispatch
/// queue and not in the Swift task pool. That pool is as wide as the machine has cores and its threads must not
/// block: when file reads wait in it behind other blocking jobs (a big scan, the indexer, other sessions in the
/// same process), a change reported by the watcher reaches the editor late or not at all. A dispatch queue adds
/// threads while the ones it has are blocked.
enum OffMain {
    private static let queue = DispatchQueue(
        label: "note62.sharedui.offmain", qos: .userInitiated, attributes: .concurrent)

    /// The work starts when `value` is awaited (every caller does that at once).
    static func job<T: Sendable>(_ work: @escaping @Sendable () -> T) -> Job<T> { Job(work: work) }

    static func job<T: Sendable>(_ work: @escaping @Sendable () throws -> T) -> ThrowingJob<T> {
        ThrowingJob(work: work)
    }

    struct Job<T: Sendable>: Sendable {
        let work: @Sendable () -> T

        var value: T {
            get async {
                await withCheckedContinuation { continuation in
                    OffMain.queue.async { continuation.resume(returning: work()) }
                }
            }
        }
    }

    struct ThrowingJob<T: Sendable>: Sendable {
        let work: @Sendable () throws -> T

        var value: T {
            get async throws {
                try await withCheckedThrowingContinuation { continuation in
                    OffMain.queue.async { continuation.resume(with: Result { try work() }) }
                }
            }
        }
    }
}
