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
            // the page keeps the resolver, or WebKit fails the call itself once it collects the promise
            let never = "await new Promise((resolve) => { window.never = resolve }); return 1"
            _ = try await harness.controller.callJS(never)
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

    /// A render that began before the resources were discarded (the vault was locked) ends after the page was hidden:
    /// it must not show the page again.
    @Test func aRenderInFlightDoesNotRevealThePageAfterDiscarding() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Title\n", note: "a.md")
        for _ in 0..<500 where !harness.controller.resultWaiters.isEmpty { await harness.sleep(0.01) }
        let render = Task { @MainActor in
            try? await harness.controller.renderNow(text: "# Title\n\nMore\n", notePath: "a.md")
        }
        // the render is on its way to the page
        await Task.yield()
        harness.controller.discardRenderedResources()
        _ = await render.value
        #expect(!harness.controller.isRevealed)
    }

    /// The same for a render of the queue (`setDocument`) that ends in an error, because the page is loaded again.
    @Test func aFailedUpdateInFlightDoesNotRevealThePageAfterDiscarding() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Title\n", note: "a.md")
        for _ in 0..<500 where !harness.controller.resultWaiters.isEmpty { await harness.sleep(0.01) }
        harness.controller.setDocument(text: "# Other\n", notePath: "b.md")
        await Task.yield()
        harness.controller.discardRenderedResources()
        harness.controller.failPendingCalls()
        for _ in 0..<500 where harness.controller.isUpdating { await harness.sleep(0.01) }
        #expect(!harness.controller.isUpdating)
        #expect(!harness.controller.isRevealed)
    }

    @Test func aCallWaitingWhenThePageIsLoadedAgainFails() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        // The calls the page makes by itself when it is ready (the theme) are answered first.
        for _ in 0..<500 where !harness.controller.resultWaiters.isEmpty { await harness.sleep(0.01) }
        #expect(harness.controller.resultWaiters.isEmpty)
        let call = Task { @MainActor () -> Bool in
            // the page keeps the resolver, otherwise WebKit fails the call itself once it collects the promise
            let never = "await new Promise((resolve) => { window.never = resolve }); return 1"
            _ = try await harness.controller.callJS(never)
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

    /// The page that is loaded again keeps the scroll position of the note it showed, but another note shown right
    /// after the reload (a file from outside the vault, issue #820) starts at the top.
    @Test func anotherNoteAfterTheReloadIsNotScrolledToTheLineOfTheOldOne() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let text = (0..<300).map { "Paragraph \($0)\n" }.joined(separator: "\n")
        _ = try await harness.render(text, note: "a.md")
        harness.controller.scroll(toLine: 400)
        await harness.sleep(0.5)
        let before = harness.number(await harness.js("return window.scrollY"))
        #expect(before > 0)
        let loads = harness.controller.pageLoads
        harness.controller.discardRenderedResources()
        harness.controller.setDocument(text: text, notePath: "b.md")
        await harness.wait { harness.controller.pageLoads > loads }
        await harness.controller.waitUntilRendered()
        await harness.sleep(0.5)
        #expect(harness.number(await harness.js("return window.scrollY")) == 0)
    }
}
