import Foundation
import Network
import Testing
import WebKit

@testable import PreviewKit

/// A web server on the loopback interface that only records what was asked of it: the proof that a page that was
/// told to load something remote did not (no window, no real network).
private final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var recorded: [String] = []
    private(set) var port: UInt16 = 0

    var requests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                if let data, let text = String(data: data, encoding: .utf8) {
                    let line = text.split(separator: "\r\n").first.map(String.init) ?? text
                    self.record(line)
                }
                let answer = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready where !resumed:
                    resumed = true
                    continuation.resume()
                case .failed(let error) where !resumed:
                    resumed = true
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    private func record(_ line: String) {
        lock.lock()
        recorded.append(line)
        lock.unlock()
    }
}

@MainActor
@Suite(.serialized) struct HTMLRendererTests {
    /// A page that tries everything: script (that sets the title, and calls the server), and a remote image, style
    /// sheet, frame, CSS `url()`, `@import`, font, object, media, `<meta refresh>` and a form that sends itself.
    private func hostilePage(port: UInt16) -> String {
        let base = "http://127.0.0.1:\(port)"
        return """
            <!DOCTYPE html>
            <html><head><title>start</title>
            <script>document.title = 'ran'; window.ranScript = true; new Image().src = '\(base)/script-image';
            fetch('\(base)/script-fetch');</script>
            <link rel="stylesheet" href="\(base)/link.css">
            <style>@import url('\(base)/import.css');
            @font-face { font-family: x; src: url('\(base)/font.woff2'); }
            body { background: url('\(base)/css-url.png'); font-family: x; }</style>
            </head><body onload="document.title='onload'">
            <img src="\(base)/img.png">
            <iframe src="\(base)/frame.html"></iframe>
            <object data="\(base)/object.swf"></object>
            <video src="\(base)/video.mp4" poster="\(base)/poster.png" preload="auto"></video>
            <div style="background-image: url('\(base)/inline-css.png')">text</div>
            <form id="f" action="\(base)/form" method="post"><input name="a" value="1"></form>
            <img src="onerror" onerror="document.title='onerror'">
            <p>rendered</p>
            </body></html>
            """
    }

    /// The vault: a page, an image and a style sheet next to it.
    private func makeVault() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("html-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("site"), withIntermediateDirectories: true)
        try PageHarness.png.write(to: root.appendingPathComponent("site/pic.png"))
        try "p { color: rgb(1, 2, 3); }".write(
            to: root.appendingPathComponent("site/style.css"), atomically: true, encoding: .utf8)
        try "secret".write(
            to: root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).txt"),
            atomically: true, encoding: .utf8)
        return root
    }

    private func settled(_ renderer: HTMLRenderer, html: String, path: String = "site/page.html") async {
        renderer.render(html: html, path: path, immediately: true)
        await renderer.waitUntilLoaded()
        // late loads (images, frames) are asked for after the load event
        try? await Task.sleep(for: .milliseconds(700))
    }

    private func string(_ renderer: HTMLRenderer, _ script: String) async -> String? {
        let result = try? await renderer.webView.evaluateJavaScript(script)
        return result.map { "\($0)" }
    }

    @Test func anEncryptedStyleSheetBesideThePageIsServedByTheLoader() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let site = vault.appendingPathComponent("site")
        try FileManager.default.removeItem(at: site.appendingPathComponent("style.css"))
        try Data("encrypted".utf8).write(to: site.appendingPathComponent("style.css" + protectedAttachmentSuffix))
        let renderer = HTMLRenderer(vaultRoot: vault)
        renderer.protectedResourceLoader = { _ in .data(Data("p { color: rgb(1, 2, 3); }".utf8)) }
        await settled(renderer, html: "<link rel=\"stylesheet\" href=\"style.css\"><p>styled</p>")
        #expect(await string(renderer, "getComputedStyle(document.querySelector('p')).color") == "rgb(1, 2, 3)")
    }

    @Test func whatWasDecryptedForThePageGoesWhenItIsNotAvailableAnyMore() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let site = vault.appendingPathComponent("site")
        try FileManager.default.removeItem(at: site.appendingPathComponent("style.css"))
        try Data("encrypted".utf8).write(to: site.appendingPathComponent("style.css" + protectedAttachmentSuffix))
        let renderer = HTMLRenderer(vaultRoot: vault)
        renderer.protectedResourceLoader = { _ in .data(Data("p { color: rgb(1, 2, 3); }".utf8)) }
        let page = "<link rel=\"stylesheet\" href=\"style.css\"><p>styled</p>"
        let color = "getComputedStyle(document.querySelector('p')).color"
        await settled(renderer, html: page)
        #expect(await string(renderer, color) == "rgb(1, 2, 3)")

        renderer.protectedResourceLoader = { _ in .locked }
        renderer.discardProtectedResources()
        // The text and the path are the same: the page is drawn again all the same.
        await settled(renderer, html: page)
        #expect(await string(renderer, color) != "rgb(1, 2, 3)")
    }

    @Test func scriptDoesNotRunAndNothingRemoteIsLoaded() async throws {
        let server = try LoopbackServer()
        try await server.start()
        defer { server.stop() }
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let renderer = HTMLRenderer(vaultRoot: vault)
        await settled(renderer, html: hostilePage(port: server.port))

        // the page is drawn, but the script did not run
        #expect(await string(renderer, "document.body.innerText.indexOf('rendered') >= 0") == "1")
        #expect(await string(renderer, "document.title") == "start")
        #expect(await string(renderer, "String(window.ranScript)") == "undefined")
        // and the server was never asked for anything
        #expect(server.requests.isEmpty, "the page asked for: \(server.requests)")
    }

    @Test func theTestSeesAPageThatIsNotProtected() async throws {
        let server = try LoopbackServer()
        try await server.start()
        defer { server.stop() }
        let renderer = HTMLRenderer(vaultRoot: nil, protections: [])
        await settled(renderer, html: hostilePage(port: server.port))
        // the control: with no protection the same page runs its script and the server is asked
        #expect(await string(renderer, "String(window.ranScript)") == "true")
        #expect(!server.requests.isEmpty)
        #expect(server.requests.contains { $0.contains("/img.png") })
    }

    @Test func contentRuleListAloneBlocksTheNetwork() async throws {
        let server = try LoopbackServer()
        try await server.start()
        defer { server.stop() }
        // no script switch, no policy, no navigation rule: the rules are the only guard against the network
        let renderer = HTMLRenderer(vaultRoot: nil, protections: [.ruleList])
        await settled(renderer, html: hostilePage(port: server.port))
        #expect(server.requests.isEmpty, "the page asked for: \(server.requests)")
    }

    @Test func policyAloneBlocksTheNetwork() async throws {
        let server = try LoopbackServer()
        try await server.start()
        defer { server.stop() }
        let renderer = HTMLRenderer(vaultRoot: nil, protections: [.policy])
        await settled(renderer, html: hostilePage(port: server.port))
        #expect(server.requests.isEmpty, "the page asked for: \(server.requests)")
        #expect(await string(renderer, "String(window.ranScript)") == "undefined")
    }

    @Test func scriptSwitchAloneStopsTheScript() async throws {
        let renderer = HTMLRenderer(vaultRoot: nil, protections: [.noScript])
        await settled(
            renderer, html: "<title>start</title><script>window.ranScript = true; document.title = 'ran'</script>")
        #expect(await string(renderer, "String(window.ranScript)") == "undefined")
        #expect(await string(renderer, "document.title") == "start")
    }

    @Test func filesOfTheVaultAreShownAndOthersAreNot() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let renderer = HTMLRenderer(vaultRoot: vault)
        let page = """
            <link rel="stylesheet" href="style.css">
            <img id="a" src="pic.png"><img id="b" src="../../../../etc/hosts"><img id="c" src="missing.png">
            <img id="d" src="data:image/png;base64,\(PageHarness.png.base64EncodedString())">
            <p id="p">text</p>
            """
        await settled(renderer, html: page)
        #expect(await string(renderer, "document.getElementById('a').naturalWidth") == "1")
        #expect(await string(renderer, "document.getElementById('b').naturalWidth") == "0")
        #expect(await string(renderer, "document.getElementById('c').naturalWidth") == "0")
        #expect(await string(renderer, "document.getElementById('d').naturalWidth") == "1")
        #expect(
            await string(renderer, "getComputedStyle(document.getElementById('p')).color") == "rgb(1, 2, 3)")
    }

    @Test func theTextOfTheEditorIsShownAndFollowsChanges() async throws {
        let renderer = HTMLRenderer(vaultRoot: nil)
        await settled(renderer, html: "<p id=\"p\">one</p>")
        #expect(await string(renderer, "document.getElementById('p').textContent") == "one")
        await settled(renderer, html: "<p id=\"p\">two</p>")
        #expect(await string(renderer, "document.getElementById('p').textContent") == "two")
    }

    @Test func anEditThatIsUndoneWithinTheDebounceLeavesThePageAsItWas() async throws {
        let renderer = HTMLRenderer(vaultRoot: nil)
        await settled(renderer, html: "<p id=\"p\">A</p>")
        renderer.render(html: "<p id=\"p\">B</p>", path: "site/page.html")
        renderer.render(html: "<p id=\"p\">A</p>", path: "site/page.html")
        try? await Task.sleep(for: HTMLRenderer.debounce * 3)
        await renderer.waitUntilLoaded()
        #expect(await string(renderer, "document.getElementById('p').textContent") == "A")
    }

    // MARK: navigation

    private let document = URL(string: "note62://vault/site/page.html") ?? URL(fileURLWithPath: "/")

    @Test func linkToTheWebOpensTheBrowser() throws {
        let url = try #require(URL(string: "https://example.com/a"))
        #expect(
            HTMLRenderer.decide(
                url: url, isLinkClick: true, isMainFrame: true, documentURL: document, isExpectedLoad: false)
                == .openExternally(url))
        let plain = try #require(URL(string: "http://example.com/"))
        #expect(
            HTMLRenderer.decide(
                url: plain, isLinkClick: true, isMainFrame: false, documentURL: document, isExpectedLoad: false)
                == .openExternally(plain))
    }

    @Test func otherNavigationIsRefused() throws {
        let cases = ["file:///etc/hosts", "mailto:a@b.cz", "javascript:alert(1)", "note62://vault/site/other.html"]
        for text in cases {
            let url = try #require(URL(string: text))
            #expect(
                HTMLRenderer.decide(
                    url: url, isLinkClick: true, isMainFrame: true, documentURL: document, isExpectedLoad: false)
                    == .cancel, "\(text)")
        }
        // a form, a redirect or a script is not a click: even a link to the web is not followed then
        let web = try #require(URL(string: "https://example.com/"))
        #expect(
            HTMLRenderer.decide(
                url: web, isLinkClick: false, isMainFrame: true, documentURL: document, isExpectedLoad: false)
                == .cancel)
        // a second load of the document that nobody asked for (`<meta refresh>`) is refused
        #expect(
            HTMLRenderer.decide(
                url: document, isLinkClick: false, isMainFrame: true, documentURL: document,
                isExpectedLoad: false) == .cancel)
        #expect(
            HTMLRenderer.decide(
                url: nil, isLinkClick: true, isMainFrame: true, documentURL: document, isExpectedLoad: true) == .cancel)
    }

    @Test func theLoadOfTheDocumentAndItsAnchorsPass() throws {
        let page = document
        #expect(
            HTMLRenderer.decide(
                url: page, isLinkClick: false, isMainFrame: true, documentURL: document, isExpectedLoad: true)
                == .allow)
        let anchor = try #require(URL(string: "note62://vault/site/page.html#part"))
        #expect(
            HTMLRenderer.decide(
                url: anchor, isLinkClick: true, isMainFrame: true, documentURL: document, isExpectedLoad: false)
                == .allow)
    }

    @Test func formIsNotSentAndLinkOpensTheBrowserInAPage() async throws {
        let server = try LoopbackServer()
        try await server.start()
        defer { server.stop() }
        let renderer = HTMLRenderer(vaultRoot: nil)
        var opened: [URL] = []
        renderer.openExternally = { opened.append($0) }
        let base = "http://127.0.0.1:\(server.port)"
        let page = """
            <form id="f" action="\(base)/form" method="post"><input name="a" value="1"></form>
            <a id="l" href="\(base)/link">link</a><a id="m" href="mailto:a@b.cz">mail</a>
            """
        await settled(renderer, html: page)
        // JavaScript is off in the page, so the form and the links are driven the way a click would
        let evaluated = try? await renderer.webView.evaluateJavaScript(
            "document.getElementById('f').requestSubmit(); document.getElementById('l').click(); document.getElementById('m').click(); 1"
        )
        try? await Task.sleep(for: .milliseconds(500))
        #expect(server.requests.isEmpty, "the page sent: \(server.requests)")
        #expect(evaluated as? Int == 1, "the script of the app ran in the page")
        #expect(opened.map(\.path) == ["/link"])
    }
}
