import EditorKit
import Foundation
import MarkdownKit
import VaultKit

/// What the network gave for one address.
public struct RemoteImageResponse: Sendable {
    public var data: Data
    /// The `Content-Type` of the answer, if it had one.
    public var mimeType: String?

    public init(data: Data, mimeType: String?) {
        self.data = data
        self.mimeType = mimeType
    }
}

/// The network of "Download to Vault" (#967). The app uses ``URLSessionRemoteImageTransport``; tests give a fake one.
public protocol RemoteImageTransport: Sendable {
    /// Loads `url`. Throws on any error, a status other than 2xx, a timeout, or an answer over `maxSize` bytes.
    func fetch(_ url: URL) async throws -> RemoteImageResponse
}

/// Loads an image with `URLSession`: no cookies and no cache, a timeout, and a limit of the size that is checked
/// while the bytes arrive (a huge answer is never held in memory).
public struct URLSessionRemoteImageTransport: RemoteImageTransport {
    public let maxSize: Int
    public let timeout: TimeInterval
    /// Asked before the request and before every redirect; `nil`: every address is allowed.
    let isAllowed: (@Sendable (URL) async -> Bool)?

    public init(
        maxSize: Int = VaultSession.maxRemoteImageSize, timeout: TimeInterval = 20,
        isAllowed: (@Sendable (URL) async -> Bool)? = nil
    ) {
        self.maxSize = maxSize
        self.timeout = timeout
        self.isAllowed = isAllowed
    }

    public func fetch(_ url: URL) async throws -> RemoteImageResponse {
        if let isAllowed, await !isAllowed(url) { throw URLError(.unsupportedURL) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 3
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(from: url, delegate: isAllowed.map(RedirectGuard.init))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        if http.expectedContentLength > Int64(maxSize) { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxSize { throw URLError(.dataLengthExceedsMaximum) }
        }
        return RemoteImageResponse(data: data, mimeType: http.mimeType)
    }
}

/// Follows a redirect only to an allowed address; otherwise the answer is the redirect itself, which is no image.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    private let isAllowed: @Sendable (URL) async -> Bool

    init(isAllowed: @escaping @Sendable (URL) async -> Bool) { self.isAllowed = isAllowed }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, await isAllowed(url) else { return nil }
        return request
    }
}

/// How many of the remote images of a note became attachments.
public struct RemoteImageDownloadResult: Equatable, Sendable {
    /// The different addresses the note had.
    public let total: Int
    public let downloaded: Int

    public init(total: Int, downloaded: Int) {
        self.total = total
        self.downloaded = downloaded
    }
}

/// The type and the name of a downloaded image.
enum RemoteImageFormat {
    /// The extension of the real type of `data`: the first bytes decide (Medium serves WebP for a `.png` address),
    /// the `Content-Type` only when they say nothing. `nil` when it is not an image.
    static func fileExtension(for data: Data, mimeType: String?) -> String? {
        let head = [UInt8](data.prefix(16))
        let signatures = [
            Signature(bytes: [0x89, 0x50, 0x4E, 0x47], offset: 0, fileExtension: "png"),
            Signature(bytes: [0xFF, 0xD8, 0xFF], offset: 0, fileExtension: "jpg"),
            Signature(bytes: Array("GIF8".utf8), offset: 0, fileExtension: "gif"),
            Signature(bytes: Array("WEBP".utf8), offset: 8, fileExtension: "webp"),
            Signature(bytes: Array("BM".utf8), offset: 0, fileExtension: "bmp"),
        ]
        for signature in signatures where head.count >= signature.offset + signature.bytes.count {
            let found = Array(head[signature.offset..<(signature.offset + signature.bytes.count)])
            // WebP is a RIFF container: the first four bytes say so too.
            if found == signature.bytes, signature.offset == 0 || head.starts(with: Array("RIFF".utf8)) {
                return signature.fileExtension
            }
        }
        if let text = String(bytes: data.prefix(512), encoding: .utf8)?.lowercased(), text.contains("<svg") {
            return "svg"
        }
        let type = (mimeType ?? "").split(separator: ";").first.map { String($0).trimmingCharacters(in: .whitespaces) }
        return type.flatMap { mimeExtensions[$0.lowercased()] }
    }

    private struct Signature {
        let bytes: [UInt8]
        let offset: Int
        let fileExtension: String
    }

    private static let mimeExtensions = [
        "image/png": "png", "image/jpeg": "jpg", "image/jpg": "jpg", "image/gif": "gif", "image/webp": "webp",
        "image/avif": "avif", "image/heic": "heic", "image/heif": "heif", "image/svg+xml": "svg",
        "image/bmp": "bmp", "image/tiff": "tiff",
    ]

    /// The base of the file name: the last part of the path of the address without its extension; the host when the
    /// path is empty. ``AttachmentNaming`` removes what does not belong in a name and adds the date.
    static func baseName(of url: URL) -> String {
        let last = url.path.split(separator: "/").last.map(String.init) ?? ""
        let stem = (last.removingPercentEncoding ?? last) as NSString
        let name = AttachmentNaming.sanitized(stem.deletingPathExtension, fallback: "")
        return name.isEmpty ? AttachmentNaming.sanitized(url.host ?? "", fallback: "image") : name
    }
}

extension VaultSession {
    /// The biggest remote image that is downloaded (bytes).
    public nonisolated static let maxRemoteImageSize = 25 * 1024 * 1024

    /// Downloads the remote images of the note `path` once, stores each as an attachment the way an inserted file is
    /// stored (docs/05) and rewrites the links of the note to the files (#967). The change goes through the editor:
    /// one step that can be undone, saved as usual. An image that cannot be loaded (error, timeout, over `maxSize`,
    /// not an image) keeps its remote link and stores nothing. A protected note is never touched.
    public func downloadRemoteImages(
        inNote path: String, transport: any RemoteImageTransport = URLSessionRemoteImageTransport(),
        maxSize: Int = VaultSession.maxRemoteImageSize
    ) async -> RemoteImageDownloadResult {
        guard !isLockedPath(path), let text = currentText(ofNote: path) else {
            return RemoteImageDownloadResult(total: 0, downloaded: 0)
        }
        // Only Markdown images become files: the preview does not resolve the vault files of an HTML `<img src>`.
        var addresses: [String] = []
        var downloadable: [String] = []
        for image in RemoteImages.find(in: text) {
            if !addresses.contains(image.url) { addresses.append(image.url) }
            if !image.isHTML, !downloadable.contains(image.url) { downloadable.append(image.url) }
        }
        var stored: [String: String] = [:]
        for address in downloadable {
            guard let url = URL(string: address) else { continue }
            guard let file = await fetchAndStore(url, forNote: path, using: transport, maxSize: maxSize) else {
                continue
            }
            stored[address] = file
        }
        guard !stored.isEmpty else { return RemoteImageDownloadResult(total: addresses.count, downloaded: 0) }
        // The note may have changed while the images were on their way: the links are found again in its text now.
        guard let current = currentText(ofNote: path) else {
            return RemoteImageDownloadResult(total: addresses.count, downloaded: 0)
        }
        let replacements = RemoteImages.find(in: current).filter { !$0.isHTML }.compactMap { image in
            stored[image.url].map { (range: image.range, with: Self.link(to: $0, from: path)) }
        }
        let updated = RemoteImages.rewriting(current, replacements)
        guard applyDownloadedImages(updated, toNote: path) else {
            return RemoteImageDownloadResult(total: addresses.count, downloaded: 0)
        }
        return RemoteImageDownloadResult(total: addresses.count, downloaded: stored.count)
    }

    /// The address of the file as a note at `note` writes it: relative, percent-encoded by segment.
    static func link(to file: String, from note: String) -> String {
        AttachmentLink.relativePath(from: note, to: file)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { AttachmentLink.encodedSegment(String($0)) }
            .joined(separator: "/")
    }

    private func fetchAndStore(
        _ url: URL, forNote note: String, using transport: any RemoteImageTransport, maxSize: Int
    ) async -> String? {
        guard let response = try? await transport.fetch(url), response.data.count <= maxSize,
            // The note may have been protected, moved or removed while the image was on its way: nothing is stored then.
            currentText(ofNote: note) != nil, !isHeldByMove(note), !isLockedPath(note),
            let fileExtension = RemoteImageFormat.fileExtension(for: response.data, mimeType: response.mimeType)
        else { return nil }
        let source = AttachmentSource.named(
            response.data, base: RemoteImageFormat.baseName(of: url), fileExtension: fileExtension)
        return storeAttachments([source], forNote: note).first
    }

    /// Puts `text` into the editor of the note (an open one, or one kept after a failed write); else writes the file.
    private func applyDownloadedImages(_ text: String, toNote path: String) -> Bool {
        let key = VaultPath.normalized(path)
        let editors = ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
            .filter { VaultPath.normalized($0.path) == key }
        if let open = editors.first { return open.editor.applyAppTextChange(to: text) }
        return (try? vault.writeNote(text, to: path)) != nil
    }
}
