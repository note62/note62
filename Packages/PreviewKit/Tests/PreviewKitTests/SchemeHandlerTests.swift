import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// Path resolution, content types and the Content-Security-Policy of the `note62://` scheme.
@Suite(.timeLimit(.minutes(3))) struct SchemeHandlerTests {
    /// A vault with a note, an attachment, a hidden folder and a symlink that leads out of it.
    private struct Fixture {
        let root: URL
        let vault: URL
        let app: URL

        init() throws {
            let fm = FileManager.default
            root = fm.temporaryDirectory.appendingPathComponent("previewkit-\(UUID().uuidString)")
            vault = root.appendingPathComponent("vault")
            app = root.appendingPathComponent("app")
            for dir in [vault.appendingPathComponent("Sub"), vault.appendingPathComponent(".note62"), app] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try "secret".write(to: root.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
            try "note".write(to: vault.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
            try "x".write(
                to: vault.appendingPathComponent("Sub/čeština a mezery.md"), atomically: true, encoding: .utf8)
            try "key".write(to: vault.appendingPathComponent(".note62/key"), atomically: true, encoding: .utf8)
            try "hidden".write(to: vault.appendingPathComponent(".hidden.md"), atomically: true, encoding: .utf8)
            try "<html>".write(to: vault.appendingPathComponent("evil.html"), atomically: true, encoding: .utf8)
            try "page".write(to: app.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(
                at: vault.appendingPathComponent("link.txt"),
                withDestinationURL: root.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(at: vault.appendingPathComponent("linkdir"), withDestinationURL: root)
        }

        func kind(_ url: String) -> String {
            switch PreviewSchemeHandler.resolve(url: URL(string: url)!, appRoot: app, vaultRoot: vault) {
            case .file: return "file"
            case .protected: return "protected"
            case .forbidden: return "forbidden"
            case .notFound: return "notFound"
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func servesFilesOfTheVaultAndOfTheApp() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(fixture.kind("note62://vault/a.md") == "file")
        #expect(fixture.kind("note62://vault/Sub/%C4%8De%C5%A1tina%20a%20mezery.md") == "file")
        #expect(fixture.kind("note62://app/index.html") == "file")
        #expect(fixture.kind("note62://vault/missing.md") == "notFound")
        #expect(fixture.kind("note62://vault/Sub") == "notFound")  // a folder is no document
        #expect(fixture.kind("note62://other/x") == "notFound")
        #expect(
            PreviewSchemeHandler.resolve(
                url: URL(string: "https://example.com/a.md")!, appRoot: fixture.app, vaultRoot: fixture.vault)
                == .notFound)
    }

    @Test func anAttachmentOfAProtectedNoteIsServedFromItsEncryptedTwin() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let fm = FileManager.default
        try fm.createDirectory(
            at: fixture.vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        for name in [
            "attachments/pic.png.n62lock", "Secret.md.n62lock", "attachments/plain.png",
            "attachments/plain.png.n62lock", "attachments/scan.n62lock",
        ] {
            try "x".write(to: fixture.vault.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try fm.createSymbolicLink(
            at: fixture.vault.appendingPathComponent("attachments/evil.png.n62lock"),
            withDestinationURL: fixture.root.appendingPathComponent("secret.txt"))
        #expect(
            PreviewSchemeHandler.resolve(
                url: URL(string: "note62://vault/attachments/pic.png")!, appRoot: fixture.app, vaultRoot: fixture.vault)
                == .protected("attachments/pic.png.n62lock"))
        // The plain file wins when both exist, and the cipher text itself is never served.
        #expect(fixture.kind("note62://vault/attachments/plain.png") == "file")
        #expect(fixture.kind("note62://vault/attachments/pic.png.n62lock") == "forbidden")
        // A protected note is not shown by transclusion, a link that leaves the vault or a link is not followed.
        #expect(fixture.kind("note62://vault/Secret.md") == "notFound")
        // An attachment without an extension has a twin as well.
        #expect(fixture.kind("note62://vault/attachments/scan") == "protected")
        #expect(fixture.kind("note62://vault/attachments/evil.png") == "notFound")
        #expect(fixture.kind("note62://vault/attachments/missing.png") == "notFound")
        #expect(fixture.kind("note62://app/attachments/pic.png") == "notFound")
    }

    @Test func traversalIsForbidden() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for url in [
            "note62://vault/../secret.txt", "note62://vault/Sub/../../secret.txt", "note62://vault/%2e%2e/secret.txt",
            "note62://vault/..%2fsecret.txt", "note62://vault/Sub/%2e%2e/%2e%2e/secret.txt", "note62://vault/./a.md",
            "note62://app/../vault/a.md",
            "note62://vault/a%5C..%5Csecret.txt", "note62://vault/a%00.md",
        ] {
            #expect(fixture.kind(url) == "forbidden", "\(url)")
        }
    }

    @Test func symlinksLeadingOutOfTheVaultAreForbidden() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(fixture.kind("note62://vault/link.txt") == "forbidden")
        #expect(fixture.kind("note62://vault/linkdir/secret.txt") == "forbidden")
    }

    @Test func hiddenFilesAreNeverServed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(fixture.kind("note62://vault/.hidden.md") == "forbidden")
        #expect(fixture.kind("note62://vault/.note62/key") == "forbidden")
        #expect(fixture.kind("note62://vault/Sub/.DS_Store") == "forbidden")
    }

    @Test func withoutAVaultNothingIsServedFromIt() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(
            PreviewSchemeHandler.resolve(url: URL(string: "note62://vault/a.md")!, appRoot: fixture.app, vaultRoot: nil)
                == .notFound)
    }

    @Test func vaultFilesNeverRunAsAPage() {
        let html = PreviewSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/evil.html"))
        let svg = PreviewSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/logo.svg"))
        let xml = PreviewSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/x.XHTML"))
        let png = PreviewSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/a.png"))
        #expect(html.mime.hasPrefix("text/plain") && xml.mime.hasPrefix("text/plain"))
        #expect(svg.mime == "image/svg+xml" && png.mime == "image/png")
        for response in [html, svg, xml, png] {
            #expect(response.headers["Content-Security-Policy"]?.contains("sandbox") == true)
            #expect(response.headers["Content-Security-Policy"]?.contains("default-src 'none'") == true)
        }
    }

    @Test func contentSecurityPolicyAllowsNoRemoteCode() {
        let csp = PreviewSchemeHandler.contentSecurityPolicy(allowsRemoteImages: false)
        for directive in [
            "default-src 'none'", "script-src 'self' 'wasm-unsafe-eval';", "img-src note62: data:;",
            "connect-src note62:",
            "object-src 'none'", "base-uri 'none'",
            "form-action 'none'", "frame-src note62://vault",
        ] {
            #expect(csp.contains(directive), "\(directive)")
        }
        #expect(!csp.contains("'unsafe-eval'") && !csp.contains("https:"))
        #expect(
            PreviewSchemeHandler.contentSecurityPolicy(allowsRemoteImages: true).contains(
                "img-src note62: data: https:"))
    }

    @Test func mimeTypes() {
        func mime(_ name: String) -> String { PreviewSchemeHandler.mimeType(for: URL(fileURLWithPath: "/x/\(name)")) }
        #expect(mime("a.js").hasPrefix("text/javascript") && mime("a.mjs").hasPrefix("text/javascript"))
        #expect(mime("a.css").hasPrefix("text/css") && mime("a.html").hasPrefix("text/html"))
        #expect(mime("a.woff2") == "font/woff2" && mime("a.json") == "application/json")
        #expect(mime("a.pdf") == "application/pdf" && mime("a.unknown-ext") == "application/octet-stream")
    }

    @Test func onlyThePageItselfMayLoadInTheMainFrame() {
        let app = URL(string: "note62://app/index.html")
        #expect(PreviewController.allowsNavigation(to: app, current: nil, isMainFrame: true))
        #expect(
            PreviewController.allowsNavigation(
                to: URL(string: "note62://app/index.html#kapitola"), current: app, isMainFrame: true))
        #expect(
            PreviewController.allowsNavigation(
                to: app, current: URL(string: "note62://app/index.html#x"), isMainFrame: true))
        for url in [
            "note62://vault/evil.html", "note62://app/other.html", "https://example.com/", "file:///etc/hosts",
            "javascript:alert(1)", "note62://app/index.html.evil",
        ] {
            #expect(
                !PreviewController.allowsNavigation(to: URL(string: url), current: app, isMainFrame: true), "\(url)")
        }
        #expect(!PreviewController.allowsNavigation(to: nil, current: app, isMainFrame: true))
        #expect(
            PreviewController.allowsNavigation(
                to: URL(string: "note62://vault/a.pdf"), current: app, isMainFrame: false))  // PDF in a sub-frame
    }
}

/// A scheme task that records what the handler answered.
private final class RecordingTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
    let request: URLRequest
    private(set) var response: HTTPURLResponse?
    private(set) var body = Data()
    private(set) var finished = false
    private(set) var failed = false

    init(url: String) {
        request = URLRequest(url: URL(string: url)!)
    }

    func didReceive(_ response: URLResponse) { self.response = response as? HTTPURLResponse }
    func didReceive(_ data: Data) { body.append(data) }
    func didFinish() { finished = true }
    func didFailWithError(_ error: any Error) { failed = true }
}

/// Answers of the scheme handler for a protected attachment (decrypted in memory, placeholder while locked).
@MainActor
@Suite struct ProtectedAttachmentSchemeTests {
    private func handler(loader: ProtectedResourceLoader?) throws -> (PreviewSchemeHandler, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("previewkit-\(UUID().uuidString)")
        let vault = root.appendingPathComponent("vault")
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try Data("cipher".utf8).write(to: vault.appendingPathComponent("attachments/pic.png.n62lock"))
        let handler = PreviewSchemeHandler(appRoot: root, vaultRoot: vault)
        handler.protectedResourceLoader = loader
        return (handler, root)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func theDecryptedBytesAreSentWithTheTypeOfThePlainFileAndNoCache() async throws {
        let serving: ProtectedResourceLoader = { path in
            path == "attachments/pic.png.n62lock" ? .data(Data("PNG!".utf8)) : .failed
        }
        let (handler, root) = try handler(loader: serving)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = RecordingTask(url: "note62://vault/attachments/pic.png")
        handler.webView(WKWebView(), start: task)
        #expect(await waitUntil { task.finished })
        #expect(task.response?.statusCode == 200 && task.body == Data("PNG!".utf8))
        #expect(task.response?.value(forHTTPHeaderField: "Content-Type") == "image/png")
        #expect(task.response?.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(task.response?.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("sandbox") == true)
    }

    @Test func aLockedSessionGetsAPlaceholderNotAnError() async throws {
        let locked: ProtectedResourceLoader = { _ in .locked }
        let (handler, root) = try handler(loader: locked)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = RecordingTask(url: "note62://vault/attachments/pic.png")
        handler.webView(WKWebView(), start: task)
        #expect(await waitUntil { task.finished })
        #expect(task.response?.statusCode == 200)
        #expect(task.response?.value(forHTTPHeaderField: "Content-Type") == "image/svg+xml")
        #expect(task.body == PreviewSchemeHandler.lockedPlaceholder)
        #expect(String(bytes: task.body, encoding: .utf8)?.contains("cipher") != true)
    }

    /// The placeholder draws the Lucide `lock` icon of IconKit (ADR 0011), not a shape of its own.
    @Test func theLockedPlaceholderIsTheLucideLockIcon() throws {
        let icon = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("IconKit/Sources/IconKitUI/Icons/lock.svg")
        let lines = try String(contentsOf: icon, encoding: .utf8).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let shapes = lines.filter { $0.hasPrefix("<rect") || $0.hasPrefix("<path") }.joined()
        #expect(!shapes.isEmpty)
        #expect(shapes == PreviewSchemeHandler.lucideLockShapes)
        let placeholder = try #require(String(data: PreviewSchemeHandler.lockedPlaceholder, encoding: .utf8))
        #expect(placeholder.contains(shapes))
    }

    @Test func aFailedOrMissingLoaderIsNotFound() async throws {
        let failing: ProtectedResourceLoader = { _ in .failed }
        let loaders: [ProtectedResourceLoader?] = [nil, failing]
        for loader in loaders {
            let (handler, root) = try handler(loader: loader)
            defer { try? FileManager.default.removeItem(at: root) }
            let task = RecordingTask(url: "note62://vault/attachments/pic.png")
            handler.webView(WKWebView(), start: task)
            #expect(await waitUntil { task.finished })
            #expect(task.response?.statusCode == 404)
            #expect(!task.body.starts(with: Data("cipher".utf8)))
        }
    }

    @Test func aRequestWebKitStoppedIsNotAnswered() async throws {
        let gate = Gate()
        let waiting: ProtectedResourceLoader = { _ in
            await gate.wait()
            return .data(Data("PNG!".utf8))
        }
        let (handler, root) = try handler(loader: waiting)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = RecordingTask(url: "note62://vault/attachments/pic.png")
        handler.webView(WKWebView(), start: task)
        handler.webView(WKWebView(), stop: task)
        await gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(task.response == nil && !task.finished && !task.failed)
    }
}

private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
