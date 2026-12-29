import CoreGraphics
import Foundation
import MarkdownKit

/// What the timeline shows of an entry (ADR 0015): the beginning of its text, the place and the pictures.
public struct JournalCard: Sendable {
    /// The beginning of the text without the frontmatter, comments, pictures and the marks of Markdown.
    public let text: String
    /// The property `place` of the entry.
    public let place: String?
    /// The vault paths of the pictures of the entry, each once, in the order of the text.
    public let pictures: [String]
    /// The first pictures, scaled down, by their path; they come one after another.
    public internal(set) var images: [String: CGImage] = [:]
    /// The pictures as the entry names them, and the files that were found for them (`nil`: none is in the vault).
    let sources: [PictureSource]
    let found: [String?]

    /// A picture as the text names it.
    struct PictureSource: Hashable, Sendable {
        var target: String
        var isWikilink: Bool
    }

    static let textLimit = 600

    init(_ source: String, picturePath: (PictureSource) -> String?) {
        let document = MarkdownDocument(source)
        let place = document.frontmatter?["place"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.place = place?.isEmpty == false ? place : nil
        sources = Self.pictures(in: document)
        found = sources.map(picturePath)
        var seen: Set<String> = []
        pictures = found.compactMap { $0 }.filter { seen.insert($0).inserted }
        text = Self.plainText(document)
    }

    /// The pictures in the order in which the entry shows them.
    private static func pictures(in document: MarkdownDocument) -> [PictureSource] {
        // The model lists a reference picture where its label is defined: its place is the first use of the label.
        var uses: [String: Int] = [:]
        for token in document.tokens where token.kind == .imageReference {
            // `![alt][label]`, `![label][]` or `![label]`
            let written = document.substring(token.range).dropFirst(2).dropLast()
            let parts = written.components(separatedBy: "][")
            let label = parts.last.flatMap { $0.isEmpty ? nil : $0 } ?? parts[0]
            let key = comparable(label.hasSuffix("]") ? String(label.dropLast()) : label)
            uses[key] = min(uses[key] ?? .max, token.range.lowerBound)
        }
        let links = document.links.filter {
            ($0.isEmbed || $0.isUsedByImage) && !$0.isExternal && $0.targetKind == .image
        }
        let placed = links.map { link in
            let use = link.isUsedByImage ? link.text.flatMap { uses[comparable($0)] } : nil
            return (at: use ?? link.location.range.lowerBound, link: link)
        }
        return placed.sorted { $0.at < $1.at }.map {
            PictureSource(target: $0.link.target, isWikilink: $0.link.kind == .embed)
        }
    }

    /// A label as Markdown compares it: without case, the white space collapsed.
    private static func comparable(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func plainText(_ document: MarkdownDocument) -> String {
        var units = Array(document.text.utf16)
        // A unit that is not shown becomes 0 and is left out at the end; the ends of lines stay.
        func hide(_ range: Range<Int>) {
            for i in range.clamped(to: units.indices) where units[i] != 0x0A && units[i] != 0x0D { units[i] = 0 }
        }
        for link in document.links where !link.isEmbed {
            let shown = link.textRange ?? link.targetRange ?? link.location.range
            hide(link.location.range.lowerBound..<max(shown.lowerBound, link.location.range.lowerBound))
            hide(min(shown.upperBound, link.location.range.upperBound)..<link.location.range.upperBound)
        }
        for token in document.tokens {
            switch token.kind {
            case .frontmatter, .comment, .embed, .image, .imageReference, .inlineHTML, .badgeAttributes, .blockID, .toc,
                .footnoteReference, .headingMarker, .quoteMarker, .calloutMarker, .syntaxMarker, .thematicBreak,
                .tableDelimiter:
                hide(token.range)
            case .linkReference:
                // `[text][label]`: the text stays.
                let written = Array(document.substring(token.range).utf16)
                let end = written.indices.dropLast().first { written[$0] == 0x5D && written[$0 + 1] == 0x5B }
                let start = token.range.lowerBound
                hide(start..<start + 1)
                hide(start + (end ?? written.count - 1)..<token.range.upperBound)
            case .codeFence, .linkDefinition:
                hide(document.lineRange(document.line(at: token.range.lowerBound)))
            default: break
            }
        }
        let lines = String(decoding: units.filter { $0 != 0 }, as: UTF16.self)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var result = ""
        var isAfterGap = false
        for line in lines {
            if line.isEmpty {
                isAfterGap = true
                continue
            }
            if !result.isEmpty { result += isAfterGap ? "\n\n" : "\n" }
            isAfterGap = false
            result += line
            if result.count >= textLimit { return String(result.prefix(textLimit)) }
        }
        return result
    }
}

/// The state of the card of an entry that is on the screen.
public enum JournalCardState: Sendable {
    case card(JournalCard)
    /// The entry is a locked note and the notes are locked.
    case locked
    /// The entry cannot be read (gone, not a text, too long).
    case failed

    public var card: JournalCard? {
        if case .card(let card) = self { card } else { nil }
    }
}
