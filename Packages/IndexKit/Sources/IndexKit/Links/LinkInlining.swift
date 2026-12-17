import Foundation
import MarkdownKit

extension LinkRefactor {
    /// The part `range` of the note `source`, as the text of another note: a reference link in it (`[x][p]`,
    /// `[x][]`, `[x]`; also an image `![x][p]`) whose definition (`[p]: path "title"`) is not inside `range`
    /// becomes an inline link with the destination of that definition, so the text still has the destination
    /// where it goes. Definitions inside `range` stay as they are and so do references without a definition,
    /// code and escaped brackets. The destinations are written as in `source`; ``rebasingRelativeLinks(in:from:to:)``
    /// then spells them for the new note.
    public static func inliningReferences(in selection: String, range: NSRange, of source: String) -> String {
        let units = Array(source.utf16)
        var definitions: [String: (destination: String, title: String?)] = [:]
        for link in MarkdownDocument(source).links {
            let span = link.location.range
            guard span.lowerBound >= 0, span.upperBound <= units.count, let target = link.targetRange,
                target.upperBound <= units.count
            else { continue }
            let written = String(decoding: units[span], as: UTF16.self)
            guard let label = definitionLabel(of: written) else { continue }
            let inside = span.lowerBound >= range.location && span.upperBound <= NSMaxRange(range)
            let key = normalized(label)
            guard !inside, definitions[key] == nil else { continue }
            definitions[key] = (String(decoding: units[target], as: UTF16.self), link.title)
        }
        guard !definitions.isEmpty else { return selection }

        // `![text][label]`, `[text][label]`, `[text][]`; a bare `[text]` (not followed by `(`, `[` or `:`).
        let pattern = #"(!?)\[([^\[\]\n]+)\](?:\[([^\[\]\n]*)\]|(?![(\[:]))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return selection }
        let text = selection as NSString
        let code = codeRanges(in: selection)
        var result = ""
        var last = 0
        for match in regex.matches(in: selection, range: NSRange(location: 0, length: text.length)) {
            let at = match.range.location
            let escaped = at > 0 && text.character(at: at - 1) == 0x5C
            // `[[wikilink]]`: the bracket before or after belongs to a wikilink.
            let wiki =
                (at > 0 && text.character(at: at - 1) == 0x5B)
                || (NSMaxRange(match.range) < text.length && text.character(at: NSMaxRange(match.range)) == 0x5D)
            if escaped || wiki || code.contains(where: { NSLocationInRange(at, $0) }) { continue }
            let label = text.substring(with: match.range(at: 2))
            let reference = match.range(at: 3).location == NSNotFound ? "" : text.substring(with: match.range(at: 3))
            guard let definition = definitions[normalized(reference.isEmpty ? label : reference)] else { continue }
            var destination = definition.destination
            if destination.contains(" ") || destination.contains("(") || destination.contains(")") {
                destination = "<" + destination + ">"
            }
            let title = definition.title.map { " \"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\"" } ?? ""
            result += text.substring(with: NSRange(location: last, length: at - last))
            result += text.substring(with: match.range(at: 1)) + "[" + label + "](" + destination + title + ")"
            last = NSMaxRange(match.range)
        }
        result += text.substring(from: last)
        return result
    }

    /// `p` of a definition written `[p]: path`; nil for any other text.
    private static func definitionLabel(of written: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^\s{0,3}\[((?:[^\]\\]|\\.)+)\]:"#),
            let match = regex.firstMatch(in: written, range: NSRange(location: 0, length: (written as NSString).length))
        else { return nil }
        return (written as NSString).substring(with: match.range(at: 1))
    }

    /// Labels match without regard to the letter case and to the white space inside them.
    private static func normalized(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The ranges of fenced code blocks and inline code spans of `text`.
    private static func codeRanges(in text: String) -> [NSRange] {
        let patterns = [
            #"(?ms)^ {0,3}(```|~~~).*?(?:^ {0,3}\1[^\n]*$|\z)"#,
            #"(?s)(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)"#,
        ]
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }.flatMap {
            $0.matches(in: text, range: whole).map(\.range)
        }
    }
}
