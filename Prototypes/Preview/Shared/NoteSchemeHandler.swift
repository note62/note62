import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves `note62://app/…` (the Web bundle from the app package) and `note62://vault/…`
/// (attachments and notes of the vault). Any path that leaves its root is refused with 403.
final class NoteSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "note62"

    let appRoot: URL
    var vaultRoot: URL
    /// Remote images (https) are off by default; turning it on only widens `img-src`.
    var allowRemoteImages = false

    private(set) var log: [String] = []

    init(appRoot: URL, vaultRoot: URL) {
        self.appRoot = appRoot.resolvingSymlinksInPath()
        self.vaultRoot = vaultRoot.resolvingSymlinksInPath()
    }

    /// Content-Security-Policy for the preview page: only our scheme and data: URIs, no remote code.
    var contentSecurityPolicy: String {
        let img = allowRemoteImages ? "note62: data: https:" : "note62: data:"
        return [
            "default-src 'none'",
            "script-src 'self'",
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

    // MARK: path safety (unit-testable)

    enum Resolution {
        case file(URL)
        case forbidden
        case notFound
    }

    /// Maps a request URL to a file below the matching root, or refuses it.
    static func resolve(url: URL, appRoot: URL, vaultRoot: URL) -> Resolution {
        guard url.scheme == scheme, let host = url.host else { return .notFound }
        let root: URL
        switch host {
        case "app": root = appRoot
        case "vault": root = vaultRoot
        default: return .notFound
        }
        // `url.path` is percent-decoded, so %2e%2e and %2f are already visible here
        let path = url.path
        if path.contains("\u{0}") || path.contains("\\") { return .forbidden }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.contains("..") || parts.contains(".") { return .forbidden }
        var candidate = root
        for p in parts { candidate.appendPathComponent(p) }
        // symlinks inside the vault must not lead out of it either
        let resolved = candidate.resolvingSymlinksInPath()
        let rootPath = root.resolvingSymlinksInPath().path
        guard resolved.path == rootPath || resolved.path.hasPrefix(rootPath + "/") else { return .forbidden }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue else {
            return .notFound
        }
        return .file(resolved)
    }

    static func mimeType(for url: URL) -> String {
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

    /// Vault files are user data: they must never run as a page. Markup types are served as plain text
    /// and every vault response carries a sandboxing CSP, so even a frame pointing at an HTML or SVG
    /// document (forged by raw HTML in a note) cannot execute script or reach the bridge.
    static func vaultResponse(for file: URL) -> (mime: String, headers: [String: String]) {
        var mime = mimeType(for: file)
        switch file.pathExtension.lowercased() {
        case "html", "htm", "xhtml", "xml", "xht": mime = "text/plain; charset=utf-8"
        default: break
        }
        return (mime, ["Content-Security-Policy": "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; sandbox"])
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        respond(to: urlSchemeTask, url: url)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func respond(to task: WKURLSchemeTask, url: URL) {
        if ProcessInfo.processInfo.environment["PREVIEW_VERBOSE"] != nil { NSLog("scheme request %@", url.absoluteString) }
        switch Self.resolve(url: url, appRoot: appRoot, vaultRoot: vaultRoot) {
        case .forbidden:
            log.append("403 \(url.absoluteString)")
            send(task, url: url, status: 403, body: Data("forbidden".utf8), mime: "text/plain")
        case .notFound:
            log.append("404 \(url.absoluteString)")
            send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
        case .file(let file):
            guard let data = try? Data(contentsOf: file) else {
                send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
                return
            }
            var headers: [String: String] = [:]
            var mime = Self.mimeType(for: file)
            if url.host == "vault" {
                (mime, headers) = Self.vaultResponse(for: file)
            }
            if url.host == "app", file.pathExtension == "html" {
                if ProcessInfo.processInfo.environment["PREVIEW_NOCSP"] == nil { headers["Content-Security-Policy"] = contentSecurityPolicy }
            }
            send(task, url: url, status: 200, body: data, mime: mime, extra: headers)
        }
    }

    private func send(_ task: WKURLSchemeTask, url: URL, status: Int, body: Data, mime: String, extra: [String: String] = [:]) {
        var headers = [
            "Content-Type": mime,
            "Content-Length": String(body.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        // the page (origin note62://app) may fetch() vault files, e.g. notes to transclude
        if url.host == "vault" { headers["Access-Control-Allow-Origin"] = "note62://app" }
        for (k, v) in extra { headers[k] = v }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }
}
