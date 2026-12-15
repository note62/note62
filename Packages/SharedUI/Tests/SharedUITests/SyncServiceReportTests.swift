import Testing

@testable import SharedUI
@testable import SyncKit

@Suite struct SyncServiceReportTests {
    private let previous = SyncReport()

    @Test func aRunThatFoundNothingKeepsTheEarlierReport() {
        #expect(!SyncService.shouldShow(SyncReport(), replacing: previous))
        #expect(SyncService.shouldShow(SyncReport(), replacing: nil))
    }

    @Test func aWarningOnlyReportIsShown() {
        var journal = SyncReport()
        journal.lockJournalFailures = [SyncReport.Failure(path: ".note62/lock-journal/x.json", message: "refused")]
        #expect(journal.madeNoChanges && journal.failed.isEmpty)
        #expect(SyncService.shouldShow(journal, replacing: previous))

        var deferred = SyncReport()
        deferred.lockDeferred = ["Secret.md"]
        #expect(SyncService.shouldShow(deferred, replacing: previous))
    }
}
