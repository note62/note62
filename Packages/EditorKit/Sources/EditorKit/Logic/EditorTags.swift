import Foundation
import MarkdownKit

/// A tag in the text of the editor: a click on it shows the notes with it (docs/03).
public struct TextTag: Equatable, Sendable {
    /// Without `#`, in NFC, as the index has it.
    public var name: String
    /// UTF-16 range of `#name`.
    public var range: NSRange
}

public enum EditorTags {
    /// What the index takes for a tag of the text (`MarkdownDocument.tags`: nothing in code, comments or
    /// addresses), except a tag in the label of a link: there the link takes the click. The `tags` of the
    /// frontmatter are YAML text in the editor, not tags, so they are not here.
    public static func tags(in text: String) -> [TextTag] {
        let document = MarkdownDocument(text)
        let links = document.links.map(\.location.nsRange)
        return document.tags.compactMap { tag in
            let range = tag.location.nsRange
            guard !links.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return nil }
            return TextTag(name: tag.name, range: range)
        }
    }

    /// The tag that has the character at `index` (a tap, the pointer).
    public static func tag(under index: Int, in tags: [TextTag]) -> TextTag? {
        tags.first { NSLocationInRange(index, $0.range) }
    }

    /// The tag at the insertion point `index` of a click: the end of the tag counts, as for a link.
    public static func tag(atInsertionPoint index: Int, in tags: [TextTag]) -> TextTag? {
        tags.first { index >= $0.range.location && index <= NSMaxRange($0.range) }
    }
}
