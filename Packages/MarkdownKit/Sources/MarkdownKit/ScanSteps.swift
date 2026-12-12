import Foundation

/// A counter of the steps that the inline scanners take, for the tests that check that a line of unclosed openers
/// is scanned in linear time. It exists only in debug builds (`swift test`); in release `tick` is empty.
enum ScanSteps {
    #if DEBUG
        private static let lock = NSLock()
        private static let measuring = NSLock()
        nonisolated(unsafe) private static var counting: pthread_t?
        nonisolated(unsafe) private static var total = 0

        /// Runs `body` and returns the steps taken on this thread meanwhile.
        static func measure(_ body: () -> Void) -> Int {
            measuring.lock()
            defer { measuring.unlock() }
            lock.lock()
            counting = pthread_self()
            total = 0
            lock.unlock()
            body()
            lock.lock()
            defer { lock.unlock() }
            counting = nil
            return total
        }

        /// Called by every scanner step. It reads `counting` without the lock: the tests that measure run one
        /// at a time on their own thread, and a stale read at the very start or end only loses a step.
        static func add(_ n: Int) {
            guard let thread = counting, pthread_equal(thread, pthread_self()) != 0 else { return }
            total += n
        }
    #endif
}

@inline(__always) func tick(_ n: Int = 1) {
    #if DEBUG
        ScanSteps.add(n)
    #endif
}
