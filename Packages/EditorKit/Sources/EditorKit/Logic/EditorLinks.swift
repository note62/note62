import Foundation
import MarkdownKit

/// A link in the text of the editor, for ⌘-click and for the underline of links that point nowhere.
public struct EditorLink: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case wikilink
        case embed
        case markdown
        case image
    }

    public var kind: Kind
    /// UTF-16 range of the whole link.
    public var range: NSRange
    /// The note or file name or path as written (a Markdown link: the destination without `#fragment`).
    public var target: String
    public var heading: String?
    public var blockID: String?

    public init(kind: Kind, range: NSRange, target: String, heading: String? = nil, blockID: String? = nil) {
        self.kind = kind
        self.range = range
        self.target = target
        self.heading = heading
        self.blockID = blockID
    }

    /// `[[…]]` and `![[…]]`: resolved by name (docs/02).
    public var isWikiStyle: Bool { kind == .wikilink || kind == .embed }
}

/// How a link resolves, for its underline: a link that points nowhere is dashed, an ambiguous one is orange.
public enum EditorLinkState: Equatable, Sendable {
    case resolved
    case unresolved
    case ambiguous
}

public enum EditorLinks {
    /// The links to the vault in `text`: wikilinks, embeds and Markdown links to local files (no URLs; links in
    /// code and comments are not found, as `MarkdownKit` has it).
    public static func links(in text: String) -> [EditorLink] {
        MarkdownDocument(text).links.compactMap { link -> EditorLink? in
            guard !link.isExternal, !link.target.isEmpty || link.heading != nil || link.blockID != nil else {
                return nil
            }
            let kind: EditorLink.Kind
            switch link.kind {
            case .wikilink: kind = .wikilink
            case .embed: kind = .embed
            case .markdown: kind = .markdown
            case .image: kind = .image
            }
            // A definition over lines (`[label]:` and the destination on the next one) is underlined and clicked
            // at its destination, not across the line break.
            let multiline = link.location.lines.count > 1
            let place = multiline ? link.targetRange.map { NSRange(location: $0.lowerBound, length: $0.count) } : nil
            return EditorLink(
                kind: kind, range: place ?? link.location.nsRange, target: link.target, heading: link.heading,
                blockID: link.blockID)
        }
    }

    /// The link under the insertion point `index` (the end of the link counts, a click on its last character
    /// gives that index).
    public static func link(at index: Int, in links: [EditorLink]) -> EditorLink? {
        links.first { index >= $0.range.location && index <= NSMaxRange($0.range) }
    }
}
