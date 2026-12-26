import Foundation
import UniformTypeIdentifiers

/// What the sharing app sent, as far as the window needs it: the address, a title and the selected text.
struct SharedContent: Equatable {
    var url: URL?
    var title = ""
    var selection: String?
    /// The shared text, when there is no address.
    var text: String?

    /// Reads the items of the extension context. The address is the first `http(s)` URL (a URL item, or a text that is
    /// one); the title comes from the item; a text that is not an address (and not the title) is the selection.
    /// Attachments `skipping` takes (the files of the iPhone and the iPad) are left out.
    @MainActor static func load(
        from items: [NSExtensionItem], skipping: (NSItemProvider) -> Bool = { _ in false }
    ) async -> SharedContent {
        var content = SharedContent()
        var texts: [String] = []
        for item in items {
            if content.title.isEmpty, let title = item.attributedTitle?.string.trimmed, !title.isEmpty {
                content.title = title
            }
            if let text = item.attributedContentText?.string.trimmed, !text.isEmpty { texts.append(text) }
            for provider in item.attachments ?? [] where !skipping(provider) {
                if content.url == nil, provider.canLoadObject(ofClass: URL.self) {
                    if let url = await provider.loadURL(), url.isWebAddress { content.url = url }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await provider.loadText()?.trimmed, !text.isEmpty { texts.append(text) }
                }
            }
        }
        if content.url == nil {
            // Only a text that is one address: a longer one that starts like an address stays a text.
            content.url = texts.lazy.filter { !$0.contains(where: \.isWhitespace) }
                .compactMap { URL(string: $0) }.first { $0.isWebAddress }
        }
        let address = content.url?.absoluteString
        content.selection = texts.first {
            $0 != address && $0 != content.title && URL(string: $0)?.isWebAddress != true
        }
        if content.url == nil {
            var seen = Set<String>()
            let unique = texts.filter { seen.insert($0).inserted }
            content.text = unique.isEmpty ? nil : unique.joined(separator: "\n\n")
        }
        return content
    }
}

extension URL {
    /// Only web addresses are taken (the app turns anything else away, too).
    var isWebAddress: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return host?.isEmpty == false
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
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
