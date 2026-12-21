import Foundation

/// Lets the first caller of `claim()` through and nobody after it.
private final class ACPResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

/// Sends one WebSocket ping and waits for its pong, with a timeout (the logic of `ping()` of
/// ``URLSessionACPRemoteSocketConnector``, apart from the task so it can be tested).
///
/// `sendPing` is the `sendPing(pongReceiveHandler:)` of the task. Its handler is not guaranteed to be called once
/// (it can be called again when the task is cancelled), so only the first call counts.
func awaitACPPong(
    timeout: TimeInterval,
    timeoutError: any Error,
    sendPing: @escaping @Sendable (@escaping @Sendable ((any Error)?) -> Void) -> Void,
    cancel: @escaping @Sendable () -> Void
) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let once = ACPResumeOnce()
                sendPing { error in
                    guard once.claim() else { return }
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
        group.addTask {
            try await Task.sleep(for: .seconds(timeout))
            // The ping callback only reacts to the end of the connection, not to the cancellation of the
            // task: without this the group would wait for a pong that never comes.
            cancel()
            throw timeoutError
        }
        defer { group.cancelAll() }
        _ = try await group.next()
    }
}
