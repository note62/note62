import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension AtomicFile {
    /// Test hook for `fsync` of the temporary file (simulates a full or failing disk). It only applies to files
    /// below `prefix`, so a test cannot disturb other tests running at the same time.
    final class FsyncHook: @unchecked Sendable {
        private let lock = NSLock()
        private var replacements: [String: @Sendable (Int32) -> Int32] = [:]

        /// One hook per prefix, so tests running in parallel in different folders do not replace each other.
        func set(prefix: String, _ function: (@Sendable (Int32) -> Int32)?) {
            lock.lock()
            replacements[prefix] = function
            lock.unlock()
        }

        func fsync(_ descriptor: Int32, path: String) -> Int32 {
            lock.lock()
            let match = replacements.first { path.hasPrefix($0.key) }?.value
            lock.unlock()
            return match?(descriptor) ?? Foundation.fsync(descriptor)
        }
    }

    static let fsyncHook = FsyncHook()

    /// Test hook for `flock` (simulates a file system without lock support), per path prefix.
    final class FlockHook: @unchecked Sendable {
        private let lock = NSLock()
        private var failures: [String: Int32] = [:]
        private var counted: [String: Int] = [:]

        /// Starts counting the calls of `flock` below `prefix` (tests); `calls(below:)` tells how many.
        func count(prefix: String) {
            lock.lock()
            counted[prefix] = 0
            lock.unlock()
        }

        func calls(below prefix: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return counted[prefix] ?? 0
        }

        /// Makes `flock` below `prefix` fail with `code`; `nil` removes the hook.
        func set(prefix: String, failingWith code: Int32?) {
            lock.lock()
            failures[prefix] = code
            lock.unlock()
        }

        func lockFile(_ descriptor: Int32, _ operation: Int32, path: String) -> Int32 {
            lock.lock()
            let code = failures.first { path.hasPrefix($0.key) }?.value
            for key in counted.keys where path.hasPrefix(key) { counted[key, default: 0] += 1 }
            lock.unlock()
            if let code {
                errno = code
                return -1
            }
            return flock(descriptor, operation)
        }
    }

    static let flockHook = FlockHook()

    /// Test hook for the `link` call (to simulate file systems without hard links).
    final class LinkHook: @unchecked Sendable {
        private let lock = NSLock()
        private var replacement: (@Sendable (String, String) -> Int32)?

        func set(_ function: (@Sendable (String, String) -> Int32)?) {
            lock.lock()
            replacement = function
            lock.unlock()
        }

        func link(_ source: String, _ destination: String) -> Int32 {
            lock.lock()
            let function = replacement
            lock.unlock()
            return function?(source, destination) ?? Foundation.link(source, destination)
        }
    }

    static let linkHook = LinkHook()
}
