import Foundation

/// A value that is set once, by whoever comes first, and awaited by one task.
final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?
    private var continuation: CheckedContinuation<Value, Never>?

    func resolve(_ newValue: Value) {
        lock.lock()
        if value != nil {
            lock.unlock()
            return
        }
        value = newValue
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: newValue)
    }

    func wait() async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            lock.lock()
            if let value {
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}
