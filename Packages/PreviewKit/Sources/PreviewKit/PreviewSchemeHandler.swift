import Foundation
import IconKit
import IconKitUI
import UniformTypeIdentifiers
import WebKit

/// The bytes of a protected attachment (`photo.jpg.n62lock`, docs/16) as the host decrypts them, or why there are none.
public enum ProtectedResource: Sendable, Equatable {
    case data(Data)
    /// The session is locked: the page gets a placeholder instead.
    case locked
    case failed
}

/// Decrypts the protected attachment at a vault path (`attachments/photo.jpg.n62lock`) in memory. Nothing is written
/// to disk, and the preview never caches the answer (`Cache-Control: no-store`).
public typealias ProtectedResourceLoader = @Sendable (_ vaultPath: String) async -> ProtectedResource

/// The name suffix of a protected (encrypted) file. PreviewKit does not depend on LockKit, so it spells the suffix
/// itself; a test in SharedUI checks it against the format.
public let protectedAttachmentSuffix = ".n62lock"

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
    /// Opens a protected attachment for a request whose plain file is not there (`photo.jpg` is stored as
    /// `photo.jpg.n62lock`). Without it such a request is "not found".
    var protectedResourceLoader: ProtectedResourceLoader?
    /// Pictures of the vault wider than this many pixels are served as smaller copies (exports of many photos).
    var maxPictureWidth: Int?
    private let shrinker = PictureShrinker()
    /// Requests that wait for the loader; WebKit must not be answered after it stopped a task.
    private var waiting: Set<ObjectIdentifier> = []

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
        /// The plain file does not exist but its encrypted twin does: the vault path of the twin.
        case protected(String)
        case forbidden
        case notFound
    }

    /// The suffix of an encrypted file (`LockedFile.pathExtension` in LockKit; a test in SharedUI keeps them equal).
    nonisolated static let protectedSuffix = protectedAttachmentSuffix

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
        // The ciphertext itself is never served.
        if host == "vault", let last = parts.last, last.lowercased().hasSuffix(protectedSuffix) { return .forbidden }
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
            return protectedTwin(of: resolved, host: host, rootPath: rootPath) ?? .notFound
        }
        return .file(resolved)
    }

    /// `photo.jpg` that is stored as `photo.jpg.n62lock` (an attachment of a protected note). Notes are never served
    /// this way: a protected note is not shown by transclusion (docs/16).
    private nonisolated static func protectedTwin(of plain: URL, host: String, rootPath: String) -> Resolution? {
        guard host == "vault" else { return nil }
        // An attachment may have no extension (`scan`); a note (`X.md`) is protected as `X.md.n62lock` and never here.
        let kind = plain.pathExtension.lowercased()
        guard kind != "md", kind != "markdown" else { return nil }
        let twin = plain.deletingLastPathComponent()
            .appendingPathComponent(plain.lastPathComponent + protectedSuffix)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: twin.path, isDirectory: &isDirectory), !isDirectory.boolValue,
            (try? FileManager.default.destinationOfSymbolicLink(atPath: twin.path)) == nil
        else { return nil }
        let resolved = twin.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(rootPath + "/") else { return nil }
        return .protected(String(resolved.dropFirst(rootPath.count + 1)))
    }

    /// The lock icon of the app (Lucide, `AppIcon.lock`), without text (nothing to translate), for an attachment that
    /// cannot be shown while the session is locked.
    nonisolated static let lockedPlaceholder = AppIcon.lock.svgData(side: 120, color: "#888888") ?? Data()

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
        // A PDF is drawn by the system viewer, which a sandboxed document (the `sandbox` CSP, like the iframe
        // attribute) or `object-src 'none'` (inherited from `default-src`) switches off: the frame stayed empty (#831).
        // The viewer runs no page script and the response comes from another origin than the page, so only scripts
        // and forms are forbidden.
        if file.pathExtension.lowercased() == "pdf" {
            return (mime, ["Content-Security-Policy": "script-src 'none'; form-action 'none'"])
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

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        waiting.remove(ObjectIdentifier(urlSchemeTask as AnyObject))
    }

    private func respond(to task: any WKURLSchemeTask, url: URL) {
        switch Self.resolve(url: url, appRoot: appRoot, vaultRoot: vaultRoot) {
        case .forbidden:
            note("403 \(url.absoluteString)")
            send(task, url: url, status: 403, body: Data("forbidden".utf8), mime: "text/plain")
        case .notFound:
            note("404 \(url.absoluteString)")
            send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
        case .protected(let path):
            respondProtected(to: task, url: url, path: path)
        case .file(let file):
            if let maxPictureWidth, url.host == "vault", PictureShrinker.handles(file) {
                respondShrunk(to: task, url: url, file: file, maxWidth: maxPictureWidth)
            } else {
                respond(to: task, url: url, file: file)
            }
        }
    }

    private func respond(to task: any WKURLSchemeTask, url: URL, file: URL) {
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

    private func respondShrunk(to task: any WKURLSchemeTask, url: URL, file: URL, maxWidth: Int) {
        let key = ObjectIdentifier(task as AnyObject)
        waiting.insert(key)
        Task { @MainActor [weak self, shrinker] in
            let picture = await shrinker.shrunk(file, maxWidth: maxWidth)
            guard let self, self.waiting.remove(key) != nil else { return }
            if let picture {
                let headers = Self.vaultResponse(for: file).headers
                self.send(task, url: url, status: 200, body: picture.data, mime: picture.mime, extra: headers)
            } else {
                self.respond(to: task, url: url, file: file)
            }
        }
    }

    /// The decryption runs off the main thread (in the loader); the answer is sent here when it comes, unless WebKit
    /// has stopped the request meanwhile.
    private func respondProtected(to task: any WKURLSchemeTask, url: URL, path: String) {
        guard let loader = protectedResourceLoader else {
            note("404 \(url.absoluteString)")
            send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
            return
        }
        let key = ObjectIdentifier(task as AnyObject)
        waiting.insert(key)
        Task { @MainActor [weak self, shrinker, maxPictureWidth] in
            let resource = await loader(path)
            let plainFile = URL(fileURLWithPath: "/" + String(path.dropLast(Self.protectedSuffix.count)))
            var picture: (data: Data, mime: String)?
            if case .data(let data) = resource, let maxPictureWidth, PictureShrinker.handles(plainFile) {
                picture = await shrinker.shrunk(data, maxWidth: maxPictureWidth)
            }
            guard let self, self.waiting.remove(key) != nil else { return }
            let (mime, headers) = Self.vaultResponse(for: plainFile)
            switch resource {
            case .data(let data):
                self.send(
                    task, url: url, status: 200, body: picture?.data ?? data, mime: picture?.mime ?? mime,
                    extra: headers)
            case .locked:
                self.send(
                    task, url: url, status: 200, body: Self.lockedPlaceholder, mime: "image/svg+xml", extra: headers)
            case .failed:
                self.note("404 \(url.absoluteString)")
                self.send(task, url: url, status: 404, body: Data("not found".utf8), mime: "text/plain")
            }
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
