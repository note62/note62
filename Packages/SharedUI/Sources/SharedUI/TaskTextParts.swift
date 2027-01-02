import EditorKit
import Foundation
import MarkdownKit

/// A piece of the text of a task in a view (docs/07): plain text, or a link shown by its label (`[[Note]]` as
/// `Note`, `[[Note|alias]]` as `alias`, `[text](file.md)` as `text`), never as the syntax.
public struct TaskTextPart: Equatable, Sendable {
    public var text: String
    /// The link of the vault the piece opens; nil for plain text and for a link that points nowhere (its label
    /// only, not clickable).
    public var link: EditorLink?
    /// An address (`https://…`) the piece opens.
    public var url: URL?

    public init(text: String, link: EditorLink? = nil, url: URL? = nil) {
        self.text = text
        self.link = link
        self.url = url
    }

    public var isLink: Bool { link != nil || url != nil }
}

extension [TaskTextPart] {
    /// The text with the labels of its links, as VoiceOver reads it.
    public var spokenText: String { map(\.text).joined() }

    /// The parts that open something.
    public var linkIndices: [Int] { indices.filter { self[$0].isLink } }
}

public enum TaskTextParts {
    /// `text` split into plain text and links; `resolves` says whether a link of the vault points somewhere.
    public static func parts(of text: String, resolves: (EditorLink) -> Bool) -> [TaskTextPart] {
        guard text.contains("[") else { return [TaskTextPart(text: text)] }
        let source = text as NSString
        var parts: [TaskTextPart] = []
        var position = 0
        for link in MarkdownDocument(text).links {
            let range = link.location.nsRange
            guard range.location >= position, NSMaxRange(range) <= source.length else { continue }
            if range.location > position {
                parts.append(
                    TaskTextPart(
                        text: source.substring(with: NSRange(location: position, length: range.location - position))))
            }
            parts.append(part(of: link, range: range, written: source.substring(with: range)))
            position = NSMaxRange(range)
        }
        if position < source.length { parts.append(TaskTextPart(text: source.substring(from: position))) }
        return parts.map { part in
            guard let link = part.link, !resolves(link) else { return part }
            return TaskTextPart(text: part.text)
        }
    }

    private static func part(of link: Link, range: NSRange, written: String) -> TaskTextPart {
        let label = label(of: link, written: written)
        if link.isExternal { return TaskTextPart(text: label, url: URL(string: link.target)) }
        let kind: EditorLink.Kind
        switch link.kind {
        case .wikilink: kind = .wikilink
        case .embed: kind = .embed
        case .markdown: kind = .markdown
        case .image: kind = .image
        }
        guard !link.target.isEmpty || link.heading != nil || link.blockID != nil else {
            return TaskTextPart(text: label)
        }
        let editorLink = EditorLink(
            kind: kind, range: range, target: link.target, heading: link.heading, blockID: link.blockID)
        return TaskTextPart(text: label, link: editorLink)
    }

    /// The text of the link, else its target (`.md` left out) with the heading, else the link as written.
    private static func label(of link: Link, written: String) -> String {
        if let text = link.text, !text.isEmpty { return text }
        var name = link.target
        if name.count > 3, name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        if let heading = link.heading { return name.isEmpty ? heading : "\(name) › \(heading)" }
        return name.isEmpty ? written : name
    }
}
