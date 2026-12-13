import Foundation
import Testing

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
