import Foundation

/// Something a running recognition can be stopped with (`SFSpeechRecognitionTask` in the app).
public protocol Cancellable: AnyObject {
    func cancel()
}

/// The coordination of one recognition (docs/09, voice note): the answer of the recognizer, an error, a timeout and
/// a cancellation race, and the first one wins. The result is kept until somebody waits for it, so a cancellation
/// that comes before the continuation is installed is not lost, and a recognition that was cancelled meanwhile is
/// never started (``isFinished``) or is stopped as soon as its task is known (``attach(_:)``).
public final class RecognitionLatch<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?
    private var result: Result<Value, any Error>?
    private var task: (any Cancellable)?

    public init() {}

    /// Whether a result is already decided (the recognition must not be started).
    public var isFinished: Bool { lock.withLock { result != nil } }

    /// Installs the continuation that waits; resumes it at once when the result is already decided.
    public func begin(_ continuation: CheckedContinuation<Value, any Error>) {
        let decided: Result<Value, any Error>? = lock.withLock {
            if let result { return result }
            self.continuation = continuation
            return nil
        }
        if let decided { continuation.resume(with: decided) }
    }

    /// Keeps the running task; stops it right away when the result was decided before it was known.
    public func attach(_ task: any Cancellable) {
        let stop = lock.withLock {
            if result == nil { self.task = task }
            return result != nil
        }
        if stop { task.cancel() }
    }

    /// Decides the result (only the first call counts), stops the task and resumes the waiting continuation.
    public func finish(_ outcome: Result<Value, any Error>) {
        let (waiting, running) = lock.withLock {
            guard result == nil else {
                return (nil as CheckedContinuation<Value, any Error>?, nil as (any Cancellable)?)
            }
            result = outcome
            defer {
                continuation = nil
                task = nil
            }
            return (continuation, task)
        }
        running?.cancel()
        waiting?.resume(with: outcome)
    }
}
