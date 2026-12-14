import Foundation
import MarkdownKit

// Index arithmetic over UTF-16 units reads best with short names.
// swiftlint:disable identifier_name

/// The URLs in the scheme of the preview (`note62://…`) that raw HTML in a note writes, found as an HTML parser reads
/// the tags: an attribute value is delimited by its own quotes (`"` or `'`), or by white space and `>` when it has
/// none, never by what ends a Markdown destination or a CSS `url(…)`. What the preview shows from the vault by such an
/// attribute (`src`, `href`, `poster`, `srcset`, `data`, `xlink:href`, a `url(…)` of a `style`) is found, whatever the
/// element is: reading more than the sanitizer lets through only protects more. The text of other attributes (`alt`,
/// `title`) is no URL.
struct HTMLVaultURLs {
    /// A URL as written in the text (character references not decoded) and its UTF-16 range.
    struct Found: Equatable {
        var range: Range<Int>
        var text: String
    }

    private let units: [UInt16]
    private let hidden: [Range<Int>]

    /// `hidden`: sorted, disjoint ranges (code, comments) in which no tag is read.
    init(_ text: String, hidden: [Range<Int>]) {
        units = Array(text.utf16)
        self.hidden = hidden
    }

    private static let scheme = Array("note62://".utf16)

    /// The attributes whose value is a URL the page loads or opens (`alt`, `title` and `data-*` are text).
    private static let urlAttributes: Set<String> = [
        "src", "href", "xlink:href", "poster", "data", "background", "action", "formaction", "cite", "longdesc",
        "usemap", "manifest", "ping",
    ]

    /// The URLs of the tags of the text, and the ranges of the tags (so that the rest can be searched apart).
    func scan() -> (urls: [Found], tags: [Range<Int>]) {
        var urls: [Found] = []
        var tags: [Range<Int>] = []
        var i = 0
        var h = 0
        while i < units.count {
            guard units[i] == 0x3C else {
                i += 1
                continue
            }
            while h < hidden.count, hidden[h].upperBound <= i { h += 1 }
            if h < hidden.count, hidden[h].lowerBound <= i {
                i = hidden[h].upperBound
                continue
            }
            let end = readTag(at: i, into: &urls)
            if end > i {
                tags.append(i..<end)
                i = end
            } else {
                i += 1
            }
        }
        return (urls, tags)
    }

    // MARK: Tags

    /// Reads the tag that starts at `start` (`<`), adds its URLs, returns where it ends (`start` when it is no tag).
    private func readTag(at start: Int, into urls: inout [Found]) -> Int {
        let n = units.count
        guard start + 1 < n else { return start }
        if matchesScheme(at: start + 1) {
            // `<note62://vault/a.png>`: a Markdown autolink.
            var end = start + 1
            while end < n, units[end] != 0x3E, !isSpace(units[end]) { end += 1 }
            urls.append(found(start + 1..<end))
            return end < n && units[end] == 0x3E ? end + 1 : end
        }
        guard isLetter(units[start + 1]) else { return start }
        var j = start + 1
        while j < n, !isSpace(units[j]), units[j] != 0x2F, units[j] != 0x3E { j += 1 }
        while j < n {
            while j < n, isSpace(units[j]) || units[j] == 0x2F { j += 1 }
            guard j < n else { return n }
            if units[j] == 0x3E { return j + 1 }
            guard let attribute = readAttribute(at: &j) else { if j >= n { return n } else { continue } }
            collect(name: attribute.name, value: attribute.value, into: &urls)
        }
        return n
    }

    /// The attribute at `j` (its name starts there): its name and the range of its value, `nil` when it has no value
    /// (or the text ends). `j` moves past what was read.
    private func readAttribute(at j: inout Int) -> (name: String, value: Range<Int>)? {
        let n = units.count
        let nameStart = j
        j += 1
        while j < n, !isSpace(units[j]), units[j] != 0x2F, units[j] != 0x3E, units[j] != 0x3D { j += 1 }
        let name = String(decoding: units[nameStart..<j], as: UTF16.self).lowercased()
        var k = j
        while k < n, isSpace(units[k]) { k += 1 }
        guard k < n, units[k] == 0x3D else { return nil }
        k += 1
        while k < n, isSpace(units[k]) { k += 1 }
        guard k < n else {
            j = n
            return nil
        }
        if units[k] == 0x22 || units[k] == 0x27 {
            guard let close = units[(k + 1)...].firstIndex(of: units[k]) else {
                j = n
                return nil
            }
            j = close + 1
            return (name, (k + 1)..<close)
        }
        var e = k
        while e < n, !isSpace(units[e]), units[e] != 0x3E { e += 1 }
        j = e
        return (name, k..<e)
    }

    private func collect(name: String, value: Range<Int>, into urls: inout [Found]) {
        switch name {
        case "srcset": collectSrcset(value, into: &urls)
        case "style": collectStyle(value, into: &urls)
        case _ where !Self.urlAttributes.contains(name): return
        default:
            var range = value
            while range.lowerBound < range.upperBound, isSpace(units[range.lowerBound]) {
                range = (range.lowerBound + 1)..<range.upperBound
            }
            while range.lowerBound < range.upperBound, isSpace(units[range.upperBound - 1]) {
                range = range.lowerBound..<(range.upperBound - 1)
            }
            if matchesScheme(at: range.lowerBound), range.count > Self.scheme.count { urls.append(found(range)) }
        }
    }

    // MARK: srcset

    /// The candidates of a `srcset`: a URL ends at white space (commas after it end the candidate), then come the
    /// descriptors up to the next comma outside parentheses.
    private func collectSrcset(_ value: Range<Int>, into urls: inout [Found]) {
        var p = value.lowerBound
        while p < value.upperBound {
            while p < value.upperBound, isSpace(units[p]) || units[p] == 0x2C { p += 1 }
            guard p < value.upperBound else { return }
            let start = p
            while p < value.upperBound, !isSpace(units[p]) { p += 1 }
            var end = p
            while end > start, units[end - 1] == 0x2C { end -= 1 }
            if matchesScheme(at: start), end - start > Self.scheme.count { urls.append(found(start..<end)) }
            guard end == p else { continue }  // commas after the URL: no descriptors
            var depth = 0
            while p < value.upperBound {
                if units[p] == 0x28 { depth += 1 } else if units[p] == 0x29, depth > 0 { depth -= 1 }
                if units[p] == 0x2C, depth == 0 { break }
                p += 1
            }
        }
    }

    // MARK: style

    private static let doubleQuotes = ["\"", "&quot;", "&#34;", "&#x22;"].map { Array($0.utf16) }
    private static let singleQuotes = ["'", "&#39;", "&apos;", "&#x27;"].map { Array($0.utf16) }

    /// Every `note62://` of a style value: in quotes (as a character, or as a reference to one) up to the same
    /// quote, otherwise (`url(…)`) up to a quote, a parenthesis, `;`, a comma or white space.
    private func collectStyle(_ value: Range<Int>, into urls: inout [Found]) {
        var p = value.lowerBound
        while p < value.upperBound {
            guard matchesScheme(at: p) else {
                p += 1
                continue
            }
            let quote = [Self.doubleQuotes, Self.singleQuotes].first { quotes in
                quotes.contains(where: { endsWith($0, before: p, from: value.lowerBound) })
            }
            var e = p
            while e < value.upperBound, !endsStyleURL(at: e, quote: quote) { e += 1 }
            if e - p > Self.scheme.count { urls.append(found(p..<e)) }
            p = max(e, p + 1)
        }
    }

    /// Where the URL of a style ends: at the closing quote it was opened with, or, without one, at a quote, a
    /// parenthesis, `;`, a comma or white space.
    private func endsStyleURL(at e: Int, quote: [[UInt16]]?) -> Bool {
        if let quote { return quote.contains(where: { starts($0, at: e) }) }
        if isSpace(units[e]) || [0x22, 0x27, 0x29, 0x3B, 0x2C].contains(units[e]) { return true }
        return starts(Array("&quot;".utf16), at: e)
    }

    // MARK: Helpers

    private func found(_ range: Range<Int>) -> Found {
        Found(range: range, text: String(decoding: units[range], as: UTF16.self))
    }

    private func matchesScheme(at p: Int) -> Bool {
        guard p >= 0, p + Self.scheme.count <= units.count else { return false }
        for (offset, unit) in Self.scheme.enumerated() where lower(units[p + offset]) != unit { return false }
        return true
    }

    private func starts(_ token: [UInt16], at p: Int) -> Bool {
        p + token.count <= units.count && units[p..<(p + token.count)].elementsEqual(token)
    }

    private func endsWith(_ token: [UInt16], before p: Int, from lowerBound: Int) -> Bool {
        p - token.count >= lowerBound && units[(p - token.count)..<p].elementsEqual(token)
    }

    private func lower(_ unit: UInt16) -> UInt16 { unit >= 0x41 && unit <= 0x5A ? unit + 32 : unit }
    private func isLetter(_ unit: UInt16) -> Bool { (unit | 0x20) >= 0x61 && (unit | 0x20) <= 0x7A }
    private func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0C || unit == 0x0D
    }
}

// swiftlint:enable identifier_name

extension AttachmentProtection {
    /// Every URL in the scheme of the preview that is written anywhere else in the text (an attribute of raw HTML:
    /// `<img src="note62://vault/…">`, `srcset`, `poster`, the `url(…)` of a style; an autolink): the preview serves
    /// the file whatever shows it. The tags are read as HTML reads them (``HTMLVaultURLs``), the rest of the text by
    /// what ends a destination in Markdown. Code and comments are left out, a destination that was read already is not
    /// listed twice.
    static func vaultURLs(in document: MarkdownDocument, besides known: [Range<Int>]) -> [FileLink] {
        let text = document.text
        guard text.localizedCaseInsensitiveContains("note62://") else { return [] }
        let hidden = (document.codeBlocks.map(\.location.range) + document.comments.map(\.location.range))
            .sorted { $0.lowerBound < $1.lowerBound }
        let scanned = HTMLVaultURLs(text, hidden: hidden).scan()
        func isKnown(_ range: Range<Int>) -> Bool {
            known.contains { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound }
        }
        func isHidden(_ position: Int) -> Bool {
            hidden.contains { $0.lowerBound <= position && position < $0.upperBound }
        }
        var result: [FileLink] = []
        for url in scanned.urls where !isKnown(url.range) {
            if let found = link(target: VaultURL.decodingHTMLReferences(url.text), range: url.range) {
                result.append(found)
            }
        }
        // Outside the tags a URL ends where a Markdown destination does.
        guard let pattern = try? NSRegularExpression(pattern: "note62://[^\\s\"'<>)\\]]+", options: .caseInsensitive)
        else { return result }
        let source = text as NSString
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let range = match.range.location..<(match.range.location + match.range.length)
            guard !isKnown(range), !isHidden(range.lowerBound),
                !scanned.tags.contains(where: { $0.lowerBound <= range.lowerBound && range.lowerBound < $0.upperBound }
                ),
                let found = link(
                    target: VaultURL.decodingHTMLReferences(source.substring(with: match.range)), range: range)
            else { continue }
            result.append(found)
        }
        return result
    }
}
