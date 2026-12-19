import Foundation

/// The answer of one extraction, given once by whoever comes first: the extractor, the hard limit or a cancellation.
/// The answer is kept until the continuation is registered, so one that comes before it is not lost.
final class ExtractionOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ExtractedText?, Error>?
    /// The answer that is waiting for a continuation; gone once it is delivered (the text of a file is not kept).
    private var answer: Result<ExtractedText?, Error>?
    private var done = false
    private var control: ExtractionControl?
    private var gaveUp = false

    /// True when the file could not be read (the extractor threw, or did not come back in time).
    var failed: Bool { lock.withLock { gaveUp } }

    /// Whether an answer (the text of a file) is still kept; false once it was delivered.
    var holdsAnswer: Bool { lock.withLock { answer != nil } }

    /// Whether a continuation waits for the answer.
    var isWaiting: Bool { lock.withLock { continuation != nil } }

    func begin(_ continuation: CheckedContinuation<ExtractedText?, Error>) {
        let ready = lock.withLock { () -> Result<ExtractedText?, Error>? in
            guard let ready = answer else {
                self.continuation = continuation
                return nil
            }
            answer = nil
            return ready
        }
        if let ready { continuation.resume(with: ready) }
    }

    /// Called by the thread of the extraction when it starts. False when the answer is already given (the job was
    /// cancelled before the thread ran): the extractor is not called then.
    func start(_ control: ExtractionControl) -> Bool {
        lock.withLock {
            guard !done else { return false }
            self.control = control
            return true
        }
    }

    func finish(returning value: ExtractedText?, failed: Bool = false) {
        settle(.success(value), failed: failed)
    }

    func finish(throwing error: Error) {
        settle(.failure(error), failed: false)
    }

    /// The job was cancelled: the answer is given first and only then is the extractor told to stop, so what it
    /// does on being told (it throws `CancellationError`) cannot change the answer.
    func cancel() {
        finish(throwing: CancellationError())
        lock.withLock { control }?.cancel()
    }

    /// The hard limit passed: the answer is "failed" first, then the extractor is told to stop (see ``cancel()``).
    func giveUp() {
        finish(returning: nil, failed: true)
        lock.withLock { control }?.cancel()
    }

    private func settle(_ new: Result<ExtractedText?, Error>, failed: Bool) {
        let waiting = lock.withLock { () -> CheckedContinuation<ExtractedText?, Error>? in
            guard !done else { return nil }
            done = true
            gaveUp = failed
            guard let waiting = continuation else {
                answer = new  // delivered by `begin`
                return nil
            }
            continuation = nil
            return waiting
        }
        waiting?.resume(with: new)
    }
}

extension QualityOfService {
    /// The priority of a thread that matches the one of a queue.
    init(_ qos: DispatchQoS.QoSClass) {
        switch qos {
        case .userInteractive: self = .userInteractive
        case .userInitiated: self = .userInitiated
        case .utility: self = .utility
        case .background: self = .background
        default: self = .default
        }
    }
}
