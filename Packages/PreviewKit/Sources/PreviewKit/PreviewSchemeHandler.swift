import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves `note62://app/…` (the Web bundle from the package) and `note62://vault/…` (attachments of the
/// vault). A path that leaves its root is refused with 403; the vault never provides a document that could
/// run script (HTML and XML go out as plain text, every vault response is sandboxed).
@MainActor
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "note62"
    /// URL of the page; the only document the main frame may load.
    nonisolated static let pageURL = "note62://app/index.html"

    let appRoot: URL
    var vaultRoot: URL? {
        didSet { vaultRoot = vaultRoot?.resolvingSymlinksInPath() }
    }
    /// Remote images (https) are off by default; turning it on only widens `img-src`.
    var allowsRemoteImages = false

    /// Refused and missing requests (for tests and diagnostics).
    private(set) var log: [String] = []

    init(appRoot: URL, vaultRoot: URL?) {
        self.appRoot = appRoot.resolvingSymlinksInPath()
        self.vaultRoot = vaultRoot?.resolvingSymlinksInPath()
    }

    /// Content-Security-Policy of the page: only our scheme and data: URIs, no remote code. `'wasm-unsafe-eval'`
    /// lets the page compile WebAssembly (the Graphviz engine); it does not allow `eval` or `new Function`
    /// (docs/adr/0010-graphviz-markmap.md).
    var contentSecurityPolicy: String {
        Self.contentSecurityPolicy(allowsRemoteImages: allowsRemoteImages)
    }

    nonisolated static func contentSecurityPolicy(allowsRemoteImages: Bool) -> String {
        let img = allowsRemoteImages ? "note62: data: https:" : "note62: data:"
        return [
            "default-src 'none'",
            "script-src 'self' 'wasm-unsafe-eval'",
            // KaTeX and Mermaid emit inline style attributes / <style> inside SVG
            "style-src 'self' 'unsafe-inline'",
            "img-src \(img)",
            "font-src 'self' data:",
            "frame-src note62://vault",
            "connect-src note62:",
            "object-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
        ].joined(separator: "; ")
    }

    // MARK: path safety

    enum Resolution: Equatable {
        case file(URL)
        case forbidden
        case notFound
    }

    /// Maps a request URL to a file below the matching root, or refuses it.
    nonisolated static func resolve(url: URL, appRoot: URL, vaultRoot: URL?) -> Resolution {
        guard url.scheme == scheme, let host = url.host else { return .notFound }
        let root: URL
        switch host {
        case "app": root = appRoot
        case "vault":
            guard let vaultRoot else { return .notFound }
            root = vaultRoot
        default: return .notFound
        }
        // `url.path` is percent-decoded, so %2e%2e and %2f are already visible here
        let path = url.path
        if path.contains("\u{0}") || path.contains("\\") { return .forbidden }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        // hidden files and folders (.note62, .git, .DS_Store) are never served
        if parts.contains(where: { $0.hasPrefix(".") }) { return .forbidden }
        var candidate = root
        for part in parts { candidate.appendPathComponent(part) }
        // symlinks inside the vault must not lead out of it either
        let resolved = candidate.resolvingSymlinksInPath()
        let rootPath = root.resolvingSymlinksInPath().path
        guard resolved.path == rootPath || resolved.path.hasPrefix(rootPath + "/") else { return .forbidden }
        // an alias (symlink) must not reach a hidden file or folder either: check the path it resolves to
        let target = resolved.path.dropFirst(rootPath.count).split(separator: "/")
        if target.contains(where: { $0.hasPrefix(".") }) { return .forbidden }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue
        else {
            return .notFound
        }
        return .file(resolved)
    }

    nonisolated static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "map": return "application/json"
        case "woff2": return "font/woff2"
        case "wasm": return "application/wasm"
        case "svg": return "image/svg+xml"
        case "md": return "text/markdown; charset=utf-8"
        default:
            return UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    /// Vault files are user data: they must never run as a page. Markup types are served as plain text and
    /// every vault response carries a sandboxing CSP, so even a frame pointing at an HTML or SVG document
    /// (forged by raw HTML in a note) cannot execute script or reach the bridge.
    nonisolated static func vaultResponse(for file: URL) -> (mime: String, headers: [String: String]) {
        var mime = mimeType(for: file)
        switch file.pathExtension.lowercased() {
        case "html", "htm", "xhtml", "xml", "xht": mime = "text/plain; charset=utf-8"
        default: break
        }
        return (
            mime,
            ["Content-Security-Policy": "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; sandbox"]
        )
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        respond(to: urlSchemeTask, url: url)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private func respond(to task: any WKURLSchemeTask, url: URL) {
        switch Self.resolve(url: url, appRoot: appRoot, vaultRoot: vaultRoot) {
        case .forbidden:
            note("403 \(url.absoluteString)")
            send(task, url: url, status: 403, body: Data("forbidden".utf8), mime: "text/plain")
        case .notFound:
            note("404 \(url.absoluteString)")
            send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
        case .file(let file):
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
                send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
                return
            }
            var headers: [String: String] = [:]
            var mime = Self.mimeType(for: file)
            if url.host == "vault" {
                (mime, headers) = Self.vaultResponse(for: file)
            }
            if url.host == "app", file.pathExtension == "html" {
                headers["Content-Security-Policy"] = contentSecurityPolicy
            }
            send(task, url: url, status: 200, body: data, mime: mime, extra: headers)
        }
    }

    private func note(_ entry: String) {
        log.append(entry)
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    private func send(
        _ task: any WKURLSchemeTask, url: URL, status: Int, body: Data, mime: String, extra: [String: String] = [:]
    ) {
        var headers = [
            "Content-Type": mime,
            "Content-Length": String(body.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        // the page (origin note62://app) may fetch() vault files, e.g. notes to transclude
        if url.host == "vault" { headers["Access-Control-Allow-Origin"] = "note62://app" }
        for (name, value) in extra { headers[name] = value }
        guard
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }
}
