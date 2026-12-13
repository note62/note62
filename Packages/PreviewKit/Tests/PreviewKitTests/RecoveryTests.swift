import Foundation
import Testing

@testable import PreviewKit

/// A call into the page that is never answered, and a page that is loaded again, must end in an error instead of
/// a wait for ever.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct RecoveryTests {
    @Test func aCallThePageNeverAnswersFailsWithATimeout() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.callTimeout = 0.3
        do {
            _ = try await harness.controller.callJS("await new Promise(() => {}); return 1")
            Issue.record("the call was answered")
        } catch {
            #expect((error as? URLError)?.code == .timedOut)
        }
        // the page still works afterwards
        harness.controller.callTimeout = 30
        #expect(harness.number(await harness.js("return 1 + 1")) == 2)
    }

    @Test func discardingTheRenderedResourcesHidesThePageAtOnce() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Title\n", note: "a.md")
        #expect(harness.controller.isRevealed)
        harness.controller.discardRenderedResources()
        // Before anything is awaited: the page that is being reloaded shows nothing.
        #expect(!harness.controller.isRevealed)
    }

    @Test func aCallWaitingWhenThePageIsLoadedAgainFails() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        // The calls the page makes by itself when it is ready (the theme) are answered first.
        for _ in 0..<500 where !harness.controller.resultWaiters.isEmpty { await harness.sleep(0.01) }
        #expect(harness.controller.resultWaiters.isEmpty)
        let call = Task { @MainActor () -> Bool in
            _ = try await harness.controller.callJS("await new Promise(() => {}); return 1")
            return true
        }
        // the call is registered before the page is replaced
        for _ in 0..<200 where harness.controller.resultWaiters.isEmpty { await harness.sleep(0.01) }
        #expect(!harness.controller.resultWaiters.isEmpty)
        harness.controller.pageProcessTerminated()
        do {
            _ = try await call.value
            Issue.record("the call was answered")
        } catch {
            #expect((error as? URLError)?.code == .networkConnectionLost)
        }
        await harness.controller.waitUntilReady()
    }
}
