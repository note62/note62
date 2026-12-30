import Foundation

/// What the Share extension makes of what an app sent: the address, a title, the selected text, or a text without an
/// address (docs/10). Pure, so the rules are tested without an extension.
public struct SharedReading: Equatable, Sendable {
    /// One text of the shared items, by where it was.
    public enum Piece: Equatable, Sendable {
        /// The title of an item.
        case title(String)
        /// The content text of an item.
        case content(String)
        /// A text attachment.
        case attachment(String)

        /// A content text that can name the page: one short line that is no address.
        fileprivate var asTitle: String? {
            guard case .content(let value) = self else { return nil }
            let line = value.trimmed
            guard !line.isEmpty, line.count <= 300, !line.contains(where: \.isNewline),
                URL(string: line)?.isWebAddress != true
            else { return nil }
            return line
        }
    }

    public var url: URL?
    public var title = ""
    public var selection: String?
    /// The shared text, when there is no address.
    public var text: String?

    /// - Parameters:
    ///   - url: the address of a URL attachment.
    ///   - pieces: the texts in the order of the items.
    public init(url: URL?, pieces: [Piece]) {
        var texts: [String] = []
        for piece in pieces {
            switch piece {
            case .title(let value):
                if title.isEmpty { title = value.trimmed }
            case .content(let value), .attachment(let value):
                if !value.trimmed.isEmpty { texts.append(value.trimmed) }
            }
        }
        // Only a text that is one address: a longer one that starts like an address stays a text.
        self.url =
            url
            ?? texts.lazy.filter { !$0.contains(where: \.isWhitespace) }
            .compactMap { URL(string: $0) }.first { $0.isWebAddress }
        // Safari and the standard share sheet send the page title as the content text, not as the title (#1558).
        if self.url != nil, title.isEmpty { title = pieces.lazy.compactMap(\.asTitle).first ?? "" }
        let address = self.url?.absoluteString
        selection = texts.first { [title] in
            $0 != address && $0 != title && URL(string: $0)?.isWebAddress != true
        }
        if self.url == nil {
            var seen = Set<String>()
            let unique = texts.filter { seen.insert($0).inserted }
            text = unique.isEmpty ? nil : unique.joined(separator: "\n\n")
        }
    }
}

extension URL {
    /// Only web addresses are taken (the app turns anything else away, too).
    public var isWebAddress: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return host?.isEmpty == false
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
