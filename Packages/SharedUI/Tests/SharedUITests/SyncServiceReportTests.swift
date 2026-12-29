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

    @Test func marksOfJournalsThatDidNotTravelAreShownAndAnOldServerIsNamed() async {
        var report = SyncReport()
        #expect(report.journalIssue == nil)
        report.journalFailures = [SyncReport.Failure(path: ".note62/journals/x.json", message: "refused")]
        #expect(report.journalIssue == JournalSyncIssue(count: 1, needsServerUpdate: false))
        #expect(SyncService.shouldShow(report, replacing: previous))
        report.journalsRefused = true
        #expect(report.journalIssue?.needsServerUpdate == true)
    }

    @Test func marksTheFirstDownloadHoldsBackAreNoFaultOfTheServer() async throws {
        let adapter = DownloadOnlyAdapter(
            InMemorySyncAdapter(server: InMemoryRemoteServer()), exists: { _ in false }, report: { _ in })
        var report = SyncReport()
        do {
            _ = try await adapter.write(".note62/journals/x.json", data: .init(), condition: .createOnly)
        } catch {
            report.journalFailures = [SyncReport.Failure(path: ".note62/journals/x.json", message: "\(error)")]
        }
        report.journalsRefused = true
        #expect(report.journalFailures.count == 1 && report.journalIssue == nil)
        #expect(!SyncService.shouldShow(report, replacing: previous))
    }
}
