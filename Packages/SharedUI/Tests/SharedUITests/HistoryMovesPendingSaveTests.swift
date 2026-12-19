import Foundation
import Testing

@testable import SharedUI
@testable import SyncKit

@MainActor
@Suite struct HistoryMovesPendingSaveTests {
    @Test func aSaveOnItsWayFollowsTheNoteThatWasRenamedRightAfter() async throws {
        let history = StoredVersionHistory(storage: InMemoryVersionHistoryStorage(), deviceName: "Test")
        // The write of the save has not reached the history yet when the note is renamed.
        var recorder = SaveVersionRecorder(history: history)
        recorder.startDelay = .milliseconds(300)
        recorder.record(path: "A.md", text: "typed\n")
        await HistoryMoves.apply([(from: "A.md", to: "B.md")], to: history)
        try await Task.sleep(for: .milliseconds(600))
        #expect(try await history.versions(of: "A.md").isEmpty)
        #expect(try await history.versions(of: "B.md").count == 1)
    }
}
