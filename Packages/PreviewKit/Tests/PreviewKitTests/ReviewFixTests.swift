import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// Fixes from the review of the first version (PR 17).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct ReviewFixTests {
    @Test func changingRemoteImagesReloadsThePageWithTheNewPolicy() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let filler = (0..<200).map { "Odstavec \($0) s dost dlouhým textem, aby poznámka měla výšku.\n" }.joined(
            separator: "\n")
        try await harness.render("# Nahoře\n\n" + filler + "\n# Dole\n", note: "R.md")
        let policy = "return (await fetch('note62://app/index.html')).headers.get('content-security-policy')"
        #expect((await harness.js(policy) as? String)?.contains("https:") == false)
        harness.controller.scroll(toLine: 250)
        await harness.sleep(0.4)
        // The reload starts a moment after the change (the line at the top is read first), and a call made into the
        // page that is replaced ends with `networkConnectionLost`: so the new page is waited for, not a time.
        await harness.afterReload { harness.controller.allowsRemoteImages = true }
        // The document is shown again and the scroll position restored: how long that takes depends on the
        // machine, so the state is waited for, not a fixed time.
        var line = Double.nan
        for _ in 0..<150 {
            let headings = harness.number(await harness.js("return document.querySelectorAll('h1').length"))
            line = await harness.controller.firstVisibleLine() ?? .nan
            if headings == 2, abs(line - 250) <= 3 { break }
            await harness.sleep(0.1)
        }
        #expect((await harness.js(policy) as? String)?.contains("img-src note62: data: https:") == true)
        #expect(harness.number(await harness.js("return document.querySelectorAll('h1').length")) == 2)
        #expect(abs(line - 250) <= 3, "scroll position kept: \(line)")
        await harness.afterReload { harness.controller.allowsRemoteImages = false }
        #expect((await harness.js(policy) as? String)?.contains("https:") == false)
    }

    @Test func todayIsAlwaysAGregorianISODate() {
        // 2026-12-11 22:30 UTC: still the 11th in Lisbon, already the 12th in Prague
        let moment = Date(timeIntervalSince1970: 1_797_028_200)
        #expect(PreviewController.todayString(now: moment, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-11")
        #expect(
            PreviewController.todayString(now: moment, timeZone: TimeZone(identifier: "Europe/Prague")!) == "2026-12-11"
        )
        #expect(
            PreviewController.todayString(now: moment, timeZone: TimeZone(identifier: "Asia/Tokyo")!) == "2026-12-12")
        // the Buddhist calendar of a Thai region would say 2569; the page compares ISO dates
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "UTC")!
        #expect(buddhist.component(.year, from: moment) == 2569)
        #expect(PreviewController.todayString(now: moment, timeZone: TimeZone(identifier: "UTC")!).hasPrefix("2026-"))
    }

    @Test func theContainerShowsTheWebViewOfTheCurrentController() throws {
        let first = PreviewController()
        let second = PreviewController()
        let container = PreviewContainerView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        container.show(first.webView)
        #expect(first.webView.superview === container)
        container.show(second.webView)
        #expect(second.webView.superview === container)
        #expect(first.webView.superview == nil, "the previous web view is taken out")
        container.show(second.webView)  // no change
        #expect(container.subviews.count == 1)
        container.show(first.webView)
        #expect(first.webView.superview === container && second.webView.superview == nil)
    }

    @Test func aliasesToHiddenFilesAreForbidden() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("previewkit-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault")
        try fm.createDirectory(at: vault.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        try "key".write(to: vault.appendingPathComponent(".note62/key"), atomically: true, encoding: .utf8)
        try "ok".write(to: vault.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: vault.appendingPathComponent("alias.txt"),
            withDestinationURL: vault.appendingPathComponent(".note62/key"))
        try fm.createSymbolicLink(
            at: vault.appendingPathComponent("aliasdir"), withDestinationURL: vault.appendingPathComponent(".note62"))
        try fm.createSymbolicLink(
            at: vault.appendingPathComponent("b.md"), withDestinationURL: vault.appendingPathComponent("a.md"))
        func kind(_ path: String) -> PreviewSchemeHandler.Resolution {
            PreviewSchemeHandler.resolve(url: URL(string: "note62://vault/\(path)")!, appRoot: vault, vaultRoot: vault)
        }
        #expect(kind("alias.txt") == .forbidden)
        #expect(kind("aliasdir/key") == .forbidden)
        #expect(kind(".note62/key") == .forbidden)
        if case .file = kind("b.md") {} else { Issue.record("an alias to a visible file in the vault is fine") }
    }
}
