import Foundation
import Testing

@testable import AgentKit

/// #1061: `URLSessionWebSocketTask.sendPing` can call its handler more than once; the second call resumed a checked
/// continuation again and crashed the app.
@Suite struct ACPPongWaiterTests {
    private struct Timeout: Error, Equatable {}
    private struct Broken: Error, Equatable {}

    @Test func pongCalledTwiceResumesOnce() async throws {
        try await awaitACPPong(
            timeout: 30, timeoutError: Timeout(),
            sendPing: { handler in
                handler(nil)
                handler(nil)
            },
            cancel: {})
    }

    @Test func errorThenPongResumesOnce() async {
        await #expect(throws: Broken.self) {
            try await awaitACPPong(
                timeout: 30, timeoutError: Timeout(),
                sendPing: { handler in
                    handler(Broken())
                    handler(nil)
                },
                cancel: {})
        }
    }

    // Either the timeout or the error of the cancelled task wins the race; the point is that nothing crashes.
    @Test func handlerCalledAgainByTheTimeoutCancel() async {
        let handlerBox = HandlerBox()
        await #expect(throws: (any Error).self) {
            try await awaitACPPong(
                timeout: 0.05, timeoutError: Timeout(),
                sendPing: { handlerBox.handler = $0 },
                cancel: {
                    // As the real task: cancelling reports the error to the pending ping handler, twice.
                    handlerBox.handler?(Broken())
                    handlerBox.handler?(Broken())
                })
        }
    }
}

private final class HandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (@Sendable ((any Error)?) -> Void)?
    var handler: (@Sendable ((any Error)?) -> Void)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
