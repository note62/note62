import Foundation
import MarkdownKit

extension LinkRefactor {
    /// The part `range` of the note `source`, as the text of another note: a reference link in it (`[x][p]`,
    /// `[x][]`, `[x]`; also an image `![x][p]`) whose definition (`[p]: path "title"`) is not inside `range`
    /// becomes an inline link with the destination of that definition, so the text still has the destination
    /// where it goes. The references are the tokens of the whole note (`MarkdownTokenizer`), so code, escapes and
    /// destinations of other links are never mistaken for them. Definitions inside `range` stay as they are and so
    /// do references without a definition. The destinations are written as in `source`;
    /// ``rebasingRelativeLinks(in:from:to:)`` then spells them for the new note.
    public static func inliningReferences(in selection: String, range: NSRange, of source: String) -> String {
        let units = Array(source.utf16)
        let tokens = MarkdownTokenizer(source).tokens
        let selected = range.location..<(range.location + range.length)
        guard selected.upperBound <= units.count else { return selection }

        // The definitions outside the selection: the first one of a label wins.
        let links = MarkdownDocument(source).links
        var definitions: [String: (destination: String, title: String?)] = [:]
        for token in tokens where token.kind == .linkDefinition {
            guard !(selected.contains(token.range.lowerBound)),
                let label = bracketed(units, token.range),
                let link = links.first(where: { $0.location.range.lowerBound == token.range.lowerBound }),
                let target = link.targetRange, target.upperBound <= units.count
            else { continue }
            let key = normalized(label)
            if definitions[key] == nil { definitions[key] = (string(units, target), link.title) }
        }
        guard !definitions.isEmpty else { return selection }

        var edits: [(range: Range<Int>, replacement: String)] = []
        for (position, token) in tokens.enumerated()
        where token.kind == .linkReference || token.kind == .imageReference {
            guard token.range.lowerBound >= selected.lowerBound, token.range.upperBound <= selected.upperBound else {
                continue
            }
            // The text of the reference and its second label, when it has one: `[text][label]`.
            var text: Range<Int>?
            var label: Range<Int>?
            var next = position + 1
            while next < tokens.count, tokens[next].range.lowerBound < token.range.upperBound {
                if tokens[next].kind == .linkText, text == nil { text = tokens[next].range }
                if tokens[next].kind == .linkTarget { label = tokens[next].range }
                next += 1
            }
            let key = label.map { string(units, $0) } ?? text.map { string(units, $0) } ?? ""
            guard let text, let definition = definitions[normalized(key)] else { continue }
            var destination = definition.destination
            if destination.contains(" ") || destination.contains("(") || destination.contains(")") {
                destination = "<" + destination + ">"
            }
            let title = definition.title.map { " \"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\"" } ?? ""
            let bang = token.kind == .imageReference ? "!" : ""
            edits.append((token.range, bang + "[" + string(units, text) + "](" + destination + title + ")"))
        }
        guard !edits.isEmpty else { return selection }
        var result = Array(selection.utf16)
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            let local = (edit.range.lowerBound - selected.lowerBound)..<(edit.range.upperBound - selected.lowerBound)
            result.replaceSubrange(local, with: Array(edit.replacement.utf16))
        }
        return String(decoding: result, as: UTF16.self)
    }

    private static func string(_ units: [UInt16], _ range: Range<Int>) -> String {
        String(decoding: units[range], as: UTF16.self)
    }

    /// `p` of the `[p]:` of a definition.
    private static func bracketed(_ units: [UInt16], _ range: Range<Int>) -> String? {
        let written = string(units, range)
        guard written.hasPrefix("["), let close = written.lastIndex(of: "]") else { return nil }
        return String(written[written.index(after: written.startIndex)..<close])
    }

    /// Labels match without regard to the letter case and to the white space inside them.
    private static func normalized(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
