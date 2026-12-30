import Foundation
import MarkdownKit
import VaultKit

/// Downloads the pictures of a shared article when the app takes its record (docs/10, #1560). They are only held in
/// memory: nothing is written before the folder of the note is checked once more.
public struct ArticlePictures: Sendable {
    /// One page can neither fill the memory nor hold up the records behind it.
    public struct Limits: Sendable {
        public var count: Int
        public var size: Int
        public var totalSize: Int
        public var time: Duration

        public init(
            count: Int = 40, size: Int = 15 * 1024 * 1024, totalSize: Int = 40 * 1024 * 1024,
            time: Duration = .seconds(30)
        ) {
            self.count = count
            self.size = size
            self.totalSize = totalSize
            self.time = time
        }
    }

    let limits: Limits
    let transport: any RemoteImageTransport

    public init(limits: Limits = Limits(), transport: (any RemoteImageTransport)? = nil) {
        self.limits = limits
        self.transport =
            transport
            ?? URLSessionRemoteImageTransport(
                maxSize: limits.size, timeout: 10, isAllowed: { await PublicHost.allows($0) })
    }

    /// The addresses of the pictures of `article`, each once, in their order.
    private func addresses(in article: String) -> [String] {
        var seen = Set<String>()
        return RemoteImages.find(in: article).filter { !$0.isHTML && seen.insert($0.url).inserted }
            .prefix(limits.count).map(\.url)
    }

    /// The pictures of `article` by their address. One that fails or does not fit the limits is missing.
    /// Throws only when the task is cancelled: then the record waits, a cut download must not make a note.
    func download(of article: String) async throws -> [String: RemoteImageResponse] {
        let addresses = addresses(in: article)
        guard !addresses.isEmpty else { return [:] }
        let transport = transport
        let limits = limits
        let found = await withTaskGroup(of: Step.self, returning: [String: RemoteImageResponse].self) { group in
            var waiting = addresses[...]
            var running = 0
            func startNext() {
                guard let address = waiting.popFirst() else { return }
                running += 1
                group.addTask {
                    guard let url = URL(string: address) else { return .picture(address, nil) }
                    return .picture(address, try? await transport.fetch(url))
                }
            }
            group.addTask {
                try? await Task.sleep(for: limits.time)
                return .timeIsUp
            }
            for _ in 0..<3 { startNext() }
            var found: [String: RemoteImageResponse] = [:]
            var total = 0
            while running > 0, case .picture(let address, let response)? = await group.next() {
                running -= 1
                if let response, response.data.count <= limits.size, total + response.data.count <= limits.totalSize {
                    total += response.data.count
                    found[address] = response
                }
                startNext()
            }
            group.cancelAll()
            return found
        }
        try Task.checkCancellation()
        return found
    }

    private enum Step: Sendable {
        case picture(String, RemoteImageResponse?)
        case timeIsUp
    }
}

extension VaultSession {
    /// Stores `pictures` as attachments of `note` and gives `article` with links to them. A picture that is missing
    /// or cannot be stored (no picture, a location that cannot be removed, a full disk) keeps its web address.
    func storeArticlePictures(
        _ pictures: [String: RemoteImageResponse], of article: String, since: Date, note: String
    ) -> String {
        guard !pictures.isEmpty, !isLockedPath(note), !isInLockedFolder(VaultPath.parent(of: note)) else {
            return article
        }
        // Nothing waits for the person: the link says where the picture is.
        let failure = attachmentFailure
        defer { attachmentFailure = failure }
        var stored: [String: String] = [:]
        var used = Set<String>()
        // Also a picture that cannot be stored is tried once, however often the article shows it.
        var tried = Set<String>()
        let images = RemoteImages.find(in: article).filter { !$0.isHTML }
        for image in images where tried.insert(image.url).inserted {
            guard let response = pictures[image.url], let url = URL(string: image.url),
                let fileExtension = RemoteImageFormat.fileExtension(for: response.data, mimeType: response.mimeType)
            else { continue }
            let source = AttachmentSource.named(
                response.data, base: RemoteImageFormat.baseName(of: url), fileExtension: fileExtension)
            // A run that was interrupted before it wrote the note may have stored it already.
            let path =
                earlierCopy(source, note: note, since: since, except: used)
                ?? storeAttachments([source], forNote: note).first
            guard let path else { continue }
            used.insert(path)
            stored[image.url] = path
        }
        let replacements = images.compactMap { image in
            stored[image.url].map { (range: image.range, with: Self.link(to: $0, from: note)) }
        }
        return RemoteImages.rewriting(article, replacements)
    }
}
