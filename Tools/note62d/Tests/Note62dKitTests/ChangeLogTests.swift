import Testing

@testable import Note62dKit

struct ChangeLogMonitoringTests {
    @Test func aStoppedMonitorNeverAnswersIncrementally() async throws {
        let log = ChangeLog()
        await log.record(["a.md"])
        let before = await log.cursor
        await log.stopMonitoring()
        #expect(await log.changes(since: before).reset)
        // A cursor given out after the stop gets a reset too: the files are no longer followed.
        let after = await log.cursor
        await log.record(["b.md"])
        #expect(await log.changes(since: after).reset)
        #expect(await log.changes(since: nil).reset)
    }
}
