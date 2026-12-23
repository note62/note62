import Foundation
import MarkdownKit

/// Where the second version of a drawing is linked in the note that showed the first one (docs/05).
enum DrawingLink {
    /// A destination as it is written. A wiki embed and a Markdown image of the same text can show different files.
    struct Written: Hashable {
        let target: String
        let isWikilink: Bool
    }

    /// The destinations, as written, of the embeds of `text` that `names` takes for the drawing.
    static func targets(in text: String, where names: (_ target: String, _ isWikilink: Bool) -> Bool) -> Set<Written> {
        Set(embeds(in: MarkdownDocument(text)).map(\.written).filter { names($0.target, $0.isWikilink) })
    }

    /// `text` with `link` on its own line right behind the embed number `occurrence` (from 0, as the preview draws
    /// them) of the embeds whose destination is in `targets`; behind the last one when there are fewer now. With no
    /// embed left, or none that is known to be the edited one, the link goes to the end of the note.
    static func inserting(
        _ link: String, into text: String, behind occurrence: Int?, of targets: Set<Written>
    ) -> String {
        let document = MarkdownDocument(text)
        let matching = drawnOrder(embeds(in: document).filter { targets.contains($0.written) }, of: document)
        guard let occurrence, !matching.isEmpty else { return appending(link, to: text) }
        let embed = matching[min(max(occurrence, 0), matching.count - 1)]

        var line = document.line(at: max(embed.range.lowerBound, embed.range.upperBound - 1))
        let prefix: String
        var separator = "\n"
        if let end = tableEnd(of: document, around: line) {
            // A line right under a table would be read as its next row.
            line = end
            prefix = quotePrefix(of: document.lineText(line))
            separator = "\n" + prefix.trimmingCharacters(in: .whitespaces) + "\n"
        } else {
            prefix = continuationPrefix(of: document.lineText(document.line(at: embed.range.lowerBound)))
        }
        let result = NSMutableString(string: text)
        result.insert(separator + prefix + link, at: document.lineContentRange(line).upperBound)
        return result as String
    }

    /// A picture as the preview draws it: where it is written and the destination it shows.
    private struct Embed {
        let target: String
        let isWikilink: Bool
        let range: Range<Int>
        var written: Written { Written(target: target, isWikilink: isWikilink) }
    }

    /// The pictures of `document` in the order of the text. A reference image (`![a][label]`) is where it is used,
    /// not at its definition.
    private static func embeds(in document: MarkdownDocument) -> [Embed] {
        var definitions: [String: String] = [:]
        var result: [Embed] = []
        for link in document.links {
            let written = document.substring(link.location.range)
            if !written.hasPrefix("!") {
                if let end = written.range(of: "]:") {
                    definitions[labelKey(written[..<end.lowerBound].dropFirst())] = link.target
                }
            } else if link.kind == .embed || link.kind == .image {
                result.append(Embed(target: link.target, isWikilink: link.kind == .embed, range: link.location.range))
            }
        }
        guard !definitions.isEmpty else { return result }
        for token in document.tokens where token.kind == .imageReference {
            // `![text][label]`, `![label][]` or `![label]`: the last brackets that hold something name the label.
            var written = Substring(document.substring(token.range)).dropFirst()
            if written.hasSuffix("[]") { written = written.dropLast(2) }
            guard let open = written.lastIndex(of: "["), written.hasSuffix("]") else { continue }
            let label = written[written.index(after: open)...].dropLast()
            guard let target = definitions[labelKey(label)] else { continue }
            result.append(Embed(target: target, isWikilink: false, range: token.range))
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Labels match without regard to case and to the amount of white space.
    private static func labelKey(_ label: Substring) -> String {
        let words = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.folding(options: .caseInsensitive, locale: nil)
    }

    /// `text` with `link` as its own paragraph at the end. A code block or an HTML comment that is not closed would
    /// swallow it, so then it goes in front of that.
    private static func appending(_ link: String, to text: String) -> String {
        if let offset = unclosedBlock(in: text) {
            let result = NSMutableString(string: text)
            result.insert(link + "\n\n", at: offset)
            return result as String
        }
        var body = text
        while body.last?.isNewline == true { body.removeLast() }
        return body.isEmpty ? link + "\n" : body + "\n\n" + link + "\n"
    }

    /// The start of the line where a block opens that runs to the end of `text`.
    private static func unclosedBlock(in text: String) -> Int? {
        let document = MarkdownDocument(text)
        var lines = document.codeBlocks.filter { !$0.isClosed }.map(\.location.line)
        let source = text as NSString
        let comment = source.range(of: "<!--", options: .backwards)
        let from = min(comment.location, source.length)
        let tail = NSRange(location: from, length: source.length - from)
        if comment.location != NSNotFound, source.range(of: "-->", range: tail).location == NSNotFound {
            let line = document.line(at: comment.location)
            if document.lineText(line).drop(while: \.isWhitespace).hasPrefix("<!--") { lines.append(line) }
        }
        return lines.min().map { document.lineRange($0).lowerBound }
    }

    private static var footnoteDefinition: Regex<(Substring, Substring)> { /\[\^([^\]\s]+)\]:[ \t]*/ }

    /// `embeds` in the order the preview draws them: a footnote goes to the bottom of the page, the footnotes in the
    /// order of their first reference, and one that nothing refers to is not drawn at all.
    private static func drawnOrder(_ embeds: [Embed], of document: MarkdownDocument) -> [Embed] {
        var body: [Embed] = []
        var notes: [(reference: Int, embed: Embed)] = []
        for embed in embeds {
            guard let label = footnote(around: document.line(at: embed.range.lowerBound), of: document) else {
                body.append(embed)
                continue
            }
            // A reference is the label without the colon of its definition.
            let reference = document.text.ranges(of: "[^\(label)]").first { found in
                !document.text[found.upperBound...].hasPrefix(":")
            }
            if let reference {
                notes.append((reference.lowerBound.utf16Offset(in: document.text), embed))
            }
        }
        notes.sort { ($0.reference, $0.embed.range.lowerBound) < ($1.reference, $1.embed.range.lowerBound) }
        return body + notes.map(\.embed)
    }

    /// The label of the footnote whose definition holds `line`, or `nil`.
    private static func footnote(around line: Int, of document: MarkdownDocument) -> String? {
        var number = line
        while number >= 0 {
            let text = document.lineText(number)
            if let definition = text.prefixMatch(of: footnoteDefinition) { return String(definition.1) }
            // Further lines of a definition are indented, with blank lines between its paragraphs.
            guard text.hasPrefix("    ") || text.hasPrefix("\t") || text.allSatisfy(\.isWhitespace) else { break }
            number -= 1
        }
        return nil
    }

    private static func quotePrefix(of line: String) -> String {
        String(line.prefix { $0 == ">" || $0 == " " || $0 == "\t" })
    }

    /// What keeps the next line inside the quote or the list item of `line`.
    private static func continuationPrefix(of line: String) -> String {
        let quote = quotePrefix(of: line)
        let rest = line.dropFirst(quote.count)
        if rest.prefixMatch(of: footnoteDefinition) != nil { return quote + "    " }
        guard let marker = rest.prefixMatch(of: /(?:[-*+]|[0-9]{1,9}[.)])[ \t]+/) else { return quote }
        return quote + String(repeating: " ", count: marker.output.count)
    }

    /// The last row of the table that `line` is a row of, or `nil` when it is not in a table.
    private static func tableEnd(of document: MarkdownDocument, around line: Int) -> Int? {
        let count = document.line(at: (document.text as NSString).length) + 1
        func row(_ number: Int) -> Substring? {
            let text = document.lineText(number)
            let content = text.dropFirst(quotePrefix(of: text).count)
            return content.contains("|") ? content : nil
        }
        guard row(line) != nil else { return nil }
        var first = line
        var last = line
        while first > 0, row(first - 1) != nil { first -= 1 }
        while last + 1 < count, row(last + 1) != nil { last += 1 }
        let isTable = (first...last).contains { number in
            guard let content = row(number) else { return false }
            return content.contains("-") && content.allSatisfy { "|-: \t".contains($0) }
        }
        return isTable ? last : nil
    }
}
