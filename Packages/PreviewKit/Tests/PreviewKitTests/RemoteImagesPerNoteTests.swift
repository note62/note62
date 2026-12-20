import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// "Show" of the remote images applies to one note only (#967): another note is blocked again.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct RemoteImagesPerNoteTests {
    private let policy = "return (await fetch('note62://app/index.html')).headers.get('content-security-policy')"

    @Test func anotherNoteIsBlockedAgainAndTheSameNoteStaysAllowed() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("# A\n", note: "A.md")
        await harness.afterReload { harness.controller.allowsRemoteImages = true }
        await harness.controller.waitUntilReady()
        #expect((await harness.js(policy) as? String)?.contains("https:") == true)

        // the same note edited: no reload, still allowed
        let loads = harness.controller.pageLoads
        harness.controller.setDocument(text: "# A edited\n", notePath: "A.md")
        await harness.sleep(0.5)
        #expect(harness.controller.allowsRemoteImages)
        #expect(harness.controller.pageLoads == loads)

        // another note: blocked again, the page is loaded with the strict policy and shows the new note
        await harness.afterReload { harness.controller.setDocument(text: "# B\n", notePath: "B.md") }
        #expect(!harness.controller.allowsRemoteImages)
        await harness.controller.waitUntilReady()
        var headings = 0.0
        for _ in 0..<100 {
            headings = harness.number(await harness.js("return document.querySelectorAll('h1').length"))
            if headings == 1 { break }
            await harness.sleep(0.1)
        }
        #expect(headings == 1)
        #expect((await harness.js(policy) as? String)?.contains("https:") == false)
    }

    @Test func anotherResourceRootBlocksThemAgainEvenForTheSamePath() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("# A\n", note: "A.md")
        await harness.afterReload { harness.controller.allowsRemoteImages = true }
        // an external file with the same bare name from another folder
        await harness.afterReload { harness.controller.vaultRoot = FileManager.default.temporaryDirectory }
        #expect(!harness.controller.allowsRemoteImages)
    }
}
