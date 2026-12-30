import Foundation
import UniformTypeIdentifiers
import VaultKit

/// What the sharing app sent, as far as the window needs it: the address, a title and the selected text.
struct SharedContent: Equatable {
    var url: URL?
    var title = ""
    var selection: String?
    /// The shared text, when there is no address.
    var text: String?

    /// Reads the items of the extension context and lets ``SharedReading`` decide what is what. Attachments
    /// `skipping` takes (the files of the iPhone and the iPad) are left out.
    @MainActor static func load(
        from items: [NSExtensionItem], skipping: (NSItemProvider) -> Bool = { _ in false }
    ) async -> SharedContent {
        var address: URL?
        var pieces: [SharedReading.Piece] = []
        for item in items {
            if let title = item.attributedTitle?.string { pieces.append(.title(title)) }
            if let text = item.attributedContentText?.string { pieces.append(.content(text)) }
            for provider in item.attachments ?? [] where !skipping(provider) {
                if address == nil, provider.canLoadObject(ofClass: URL.self) {
                    if let url = await provider.loadURL(), url.isWebAddress { address = url }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await provider.loadText() { pieces.append(.attachment(text)) }
                }
            }
        }
        let read = SharedReading(url: address, pieces: pieces)
        return SharedContent(url: read.url, title: read.title, selection: read.selection, text: read.text)
    }
}

extension NSItemProvider {
    @MainActor fileprivate func loadURL() async -> URL? {
        await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    @MainActor fileprivate func loadText() async -> String? {
        await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
    }
}
