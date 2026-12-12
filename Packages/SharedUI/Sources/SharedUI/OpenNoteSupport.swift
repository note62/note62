import Foundation
import VaultKit

struct WriteFailure: Error, Sendable {
    let message: String
    /// The write was refused because the file is not what the editor expected.
    let isConflict: Bool

    init(_ error: any Error) {
        message = NoteFailure(error).message
        if case VaultError.conflict = error { isConflict = true } else { isConflict = false }
    }
}

/// The text the file is expected to have for the next write of a note (the writes of a note are one after another).
final class DiskExpectation: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func set(_ value: String) {
        lock.lock()
        text = value
        lock.unlock()
    }

    func get() -> String {
        lock.lock()
        defer { lock.unlock() }
        return text
    }
}

/// Runs the writes of a note one after another on a thread of its own (started when there is work, gone when
/// there is none). Dispatch queues and Swift tasks share a pool of threads that is as wide as the machine has
/// cores: when other work keeps all of them, a write that waits for one is late, and a save that was asked for
/// must not wait for that.
final class SerialWriter: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [@Sendable () -> Void] = []
    private var isRunning = false

    /// Queues `job`; it runs after the jobs that were queued before.
    func async(_ job: @escaping @Sendable () -> Void) {
        condition.lock()
        jobs.append(job)
        let start = !isRunning
        isRunning = true
        condition.unlock()
        if start { Thread.detachNewThread { [self] in drain() } }
    }

    /// Runs `body` after the queued jobs and returns what it returned; the caller waits.
    func sync<T>(_ body: @escaping @Sendable () throws -> T) throws -> T {
        let box = ResultBox<T>()
        async { box.finish(Result { try body() }) }
        return try box.wait().get()
    }

    private func drain() {
        while true {
            condition.lock()
            guard !jobs.isEmpty else {
                isRunning = false
                condition.unlock()
                return
            }
            let job = jobs.removeFirst()
            condition.unlock()
            job()
        }
    }

    private final class ResultBox<T>: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private var result: Result<T, any Error>?

        func finish(_ value: Result<T, any Error>) {
            result = value
            semaphore.signal()
        }

        func wait() -> Result<T, any Error> {
            semaphore.wait()
            return result ?? .failure(CancellationError())
        }
    }
}
