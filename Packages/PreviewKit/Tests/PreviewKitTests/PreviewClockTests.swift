import Foundation
import Testing

@testable import PreviewKit

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PreviewClockTests {
    @Test func aPlainTaskTurnsOverdueWhenItsTimeComesWithoutAnEdit() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        var minute = "19:59"
        harness.controller.todayProvider = { "2026-12-11" }
        harness.controller.timeProvider = { minute }
        try await harness.render("- [ ] call @2026-12-11 20:00\n")
        let overdue = "return document.querySelector('.chip-date').classList.contains('overdue')"
        #expect(await harness.js(overdue) as? Bool == false)
        // the same text, a minute later: nothing but the clock changed
        minute = "20:00"
        harness.controller.refreshClock()
        for _ in 0..<40 where await harness.js(overdue) as? Bool != true { await harness.sleep(0.1) }
        #expect(await harness.js(overdue) as? Bool == true)
        // the clock did not move: no new render
        let revision = harness.controller.documentRevision
        harness.controller.refreshClock()
        #expect(harness.controller.documentRevision == revision)
    }
}
