import Foundation
import Testing

@testable import SharedUI

@MainActor
@Suite struct NoteIntentWaitingTests {
    @Test func aValueThatAppearsLaterIsReturnedAfterThePauses() async throws {
        var looks = 0
        var pauses = 0
        let value = try await NoteIntentWaiting.firstValue(
            attempts: 10,
            poll: {
                looks += 1; return looks == 4 ? "ready" : nil
            }, pause: { pauses += 1 })
        #expect(value == "ready")
        #expect(pauses == 3)
    }

    @Test func noValueGivesNilAfterExactlyTheAttempts() async throws {
        var looks = 0
        var pauses = 0
        let value: Int? = try await NoteIntentWaiting.firstValue(
            attempts: 3,
            poll: {
                looks += 1; return nil
            }, pause: { pauses += 1 })
        #expect(value == nil)
        #expect(looks == 3 && pauses == 2)
    }

    @Test func aCancelledPauseStopsTheWaitInsteadOfSpinning() async {
        var looks = 0
        let task = Task { @MainActor in
            try await NoteIntentWaiting.firstValue(
                attempts: 1000,
                poll: {
                    looks += 1; return Int?.none
                },
                pause: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    try await Task.sleep(for: .seconds(60))
                })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(looks == 1)
    }

    @Test func aCancelledTaskDoesNotReturnTheSessionEvenWhenItIsReady() async {
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NoteIntentWaiting.firstValue(attempts: 5, poll: { "ready" }, pause: {})
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func aSessionIsReadyForWritesWhenLoadedAndForNamesWhenTheIndexSettled() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let loaded = try await makeSession(folder)
        defer { loaded.stop() }
        // No index at all: nothing to wait for.
        #expect(await eventually { loaded.isReadyForIntent(needsIndex: true) })
        let indexed = try await makeIndexedSession(try TempFolder())
        defer { indexed.stop() }
        #expect(indexed.isReadyForIntent(needsIndex: true) && indexed.isReadyForIntent(needsIndex: false))
        indexed.stop()
        #expect(!indexed.isReadyForIntent(needsIndex: false))
    }
}
