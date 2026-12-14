import Foundation
import Testing

@testable import SharedUI

private final class FakeTask: Cancellable, @unchecked Sendable {
    private(set) var cancelled = 0
    func cancel() { cancelled += 1 }
}

private struct Stop: Error {}

@Suite struct RecognitionLatchTests {
    @Test func aCancellationBeforeTheContinuationIsInstalledIsNotLost() async throws {
        let latch = RecognitionLatch<String>()
        latch.finish(.failure(Stop()))
        #expect(latch.isFinished)
        await #expect(throws: Stop.self) {
            try await withCheckedThrowingContinuation { latch.begin($0) }
        }
    }

    @Test func aResultBeforeTheContinuationIsInstalledIsDelivered() async throws {
        let latch = RecognitionLatch<String>()
        latch.finish(.success("Hello"))
        let text = try await withCheckedThrowingContinuation { latch.begin($0) }
        #expect(text == "Hello")
    }

    @Test func theFirstResultWins() async throws {
        let latch = RecognitionLatch<String>()
        latch.finish(.success("First"))
        latch.finish(.failure(Stop()))
        latch.finish(.success("Third"))
        let text = try await withCheckedThrowingContinuation { latch.begin($0) }
        #expect(text == "First")
    }

    @Test func aWaitingContinuationIsResumedOnce() async throws {
        let latch = RecognitionLatch<String>()
        let text = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            latch.begin(continuation)
            latch.finish(.success("Answer"))
            latch.finish(.success("Again"))
        }
        #expect(text == "Answer")
    }

    @Test func aTaskAttachedAfterTheResultIsStoppedAtOnce() {
        let latch = RecognitionLatch<String>()
        latch.finish(.success("x"))
        let task = FakeTask()
        latch.attach(task)
        #expect(task.cancelled == 1)
    }

    @Test func aRunningTaskIsStoppedByTheResultOnce() {
        let latch = RecognitionLatch<String>()
        let task = FakeTask()
        latch.attach(task)
        #expect(task.cancelled == 0)
        latch.finish(.failure(Stop()))
        latch.finish(.failure(Stop()))
        #expect(task.cancelled == 1)
    }
}
