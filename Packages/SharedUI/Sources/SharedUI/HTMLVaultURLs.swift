import Foundation
import LockKit
import MarkdownKit
import VaultKit

// Index arithmetic over UTF-16 units reads best with short names.
// swiftlint:disable identifier_name

/// The URLs in the scheme of the preview (`note62://…`) that raw HTML in a note writes, found as an HTML parser reads
/// the tags: an attribute value is delimited by its own quotes (`"` or `'`), or by white space and `>` when it has
/// none, never by what ends a Markdown destination or a CSS `url(…)`. What the preview shows from the vault by such an
/// attribute (`src`, `href`, `poster`, `srcset`, `data`, `xlink:href`, a `url(…)` of a `style`) is found, whatever the
/// element is: reading more than the sanitizer lets through only protects more. The text of other attributes (`alt`,
/// `title`) is no URL.
struct HTMLVaultURLs {
    /// A URL as written in the text (character references not decoded) and its UTF-16 range. `cssEscaped`: the URL
    /// is in a style, where a backslash escapes the next character (``cssUnescaped(_:)`` reads it).
    struct Found: Equatable {
        var range: Range<Int>
        var text: String
        var cssEscaped = false
    }

    private let units: [UInt16]
    private let hidden: [Range<Int>]

    /// `hidden`: sorted, disjoint ranges (code, comments) in which no tag is read.
    init(_ text: String, hidden: [Range<Int>]) {
        units = Array(text.utf16)
        self.hidden = hidden
    }

    private static let scheme = Array("note62://".utf16)
    /// A scheme-relative URL, which the page of the preview (`note62://app/…`) reads in its scheme.
    private static let relative = Array("//".utf16)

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

    /// An attribute value as the parser reads it (character references decoded, `note62&#58;//` is `note62://`), and
    /// where each unit of it stands in the text as written.
    private struct Value {
        var units: [UInt16]
        var sources: [Range<Int>]

        /// The range in the text that the decoded `range` was read from.
        func source(_ range: Range<Int>) -> Range<Int> {
            sources[range.lowerBound].lowerBound..<sources[range.upperBound - 1].upperBound
        }
    }

    private func collect(name: String, value range: Range<Int>, into urls: inout [Found]) {
        guard name == "srcset" || name == "style" || Self.urlAttributes.contains(name) else { return }
        let decoded = VaultURL.decodingHTMLReferences(Array(units[range]))
        let value = Value(
            units: decoded.units,
            sources: decoded.sources.map { ($0.lowerBound + range.lowerBound)..<($0.upperBound + range.lowerBound) })
        switch name {
        case "srcset": collectSrcset(value, into: &urls)
        case "style": collectStyle(value, into: &urls)
        default:
            var lower = 0
            var upper = value.units.count
            while lower < upper, isSpace(value.units[lower]) { lower += 1 }
            while lower < upper, isSpace(value.units[upper - 1]) { upper -= 1 }
            add(value, lower..<upper, into: &urls)
        }
    }

    /// Adds the decoded `range` of `value` when it is a URL of the scheme of the preview.
    private func add(_ value: Value, _ range: Range<Int>, into urls: inout [Found]) {
        // Read as the URL parser of the browser reads it: a tab or a line break in it is dropped, the controls and
        // spaces before it go (`note&#10;62://…` is the scheme).
        let read = Array(value.units[range].filter { $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }.drop { $0 <= 0x20 })
        guard read.count > Self.relative.count, matchesScheme(in: read, at: 0) || read.starts(with: Self.relative)
        else { return }
        urls.append(found(value.source(range)))
    }

    // MARK: srcset

    /// The candidates of a `srcset`: a URL ends at white space (commas after it end the candidate), then come the
    /// descriptors up to the next comma outside parentheses.
    private func collectSrcset(_ value: Value, into urls: inout [Found]) {
        let u = value.units
        var p = 0
        while p < u.count {
            while p < u.count, isSpace(u[p]) || u[p] == 0x2C { p += 1 }
            guard p < u.count else { return }
            let start = p
            while p < u.count, !isSpace(u[p]) { p += 1 }
            var end = p
            while end > start, u[end - 1] == 0x2C { end -= 1 }
            add(value, start..<end, into: &urls)
            guard end == p else { continue }  // commas after the URL: no descriptors
            var depth = 0
            while p < u.count {
                if u[p] == 0x28 { depth += 1 } else if u[p] == 0x29, depth > 0 { depth -= 1 }
                if u[p] == 0x2C, depth == 0 { break }
                p += 1
            }
        }
    }

    // MARK: style

    /// Every `note62://` of a style value: in quotes up to the same quote, otherwise (`url(…)`) up to a quote, the
    /// closing parenthesis or white space. Commas and semicolons are part of an unquoted CSS URL, not its end, and a
    /// character after a backslash is escaped: `\)` is a parenthesis of the name. A URL may start where the scheme is
    /// written, after an opening parenthesis or after a quote; its scheme is read with the escapes of CSS
    /// (`note62\3a //…`).
    private func collectStyle(_ value: Value, into urls: inout [Found]) {
        let u = value.units
        var p = 0
        while p < u.count {
            guard mayStartStyleURL(u, at: p) else {
                p += 1
                continue
            }
            let quote = p > 0 && (u[p - 1] == 0x22 || u[p - 1] == 0x27) ? u[p - 1] : nil
            // Only the scheme is read before the rest: what starts otherwise is not scanned to its end. A
            // scheme-relative URL (`//vault/…`) only where a URL starts, not inside another one.
            let opening = isURLStart(u, at: p)
            guard
                startsWith(Self.scheme, u, at: p, quote: quote)
                    || (opening && startsWith(Self.relative, u, at: p, quote: quote))
            else {
                p += 1
                continue
            }
            var e = p
            var escaped = false
            while e < u.count, !endsStyleURL(u[e], quote: quote) {
                if u[e] == 0x5C, quote != nil, e + 1 < u.count, isNewline(u[e + 1]) {
                    // A line continuation inside a quoted string: CSS drops the backslash and the line break.
                    escaped = true
                    e += u[e + 1] == 0x0D && e + 2 < u.count && u[e + 2] == 0x0A ? 3 : 2
                } else if u[e] == 0x5C, e + 1 < u.count, !isNewline(u[e + 1]) {
                    escaped = true
                    e = endOfEscape(u, after: e)
                } else {
                    e += 1
                }
            }
            let text = String(decoding: u[p..<e], as: UTF16.self)
            let read = escaped ? Self.cssUnescaped(text) : text
            let readUnits = Array(read.utf16)
            guard
                readUnits.count > Self.relative.count,
                matchesScheme(in: readUnits, at: 0) || (opening && readUnits.starts(with: Self.relative))
            else {
                p += 1
                continue
            }
            var url = found(value.source(p..<e))
            url.cssEscaped = escaped
            urls.append(url)
            p = max(e, p + 1)
        }
    }

    /// A literal scheme, or the first character after an opening parenthesis (and white space) or a quote.
    private func mayStartStyleURL(_ u: [UInt16], at p: Int) -> Bool {
        matchesScheme(in: u, at: p) || isURLStart(u, at: p)
    }

    /// The first character after an opening parenthesis (and white space) or a quote.
    private func isURLStart(_ u: [UInt16], at p: Int) -> Bool {
        guard p > 0, !isSpace(u[p]) else { return false }
        var b = p - 1
        if u[b] == 0x22 || u[b] == 0x27 { return true }
        while b > 0, isSpace(u[b]) { b -= 1 }
        return u[b] == 0x28
    }

    /// Whether the style URL at `p` starts with `prefix`, its escapes read: at most the length of the prefix in
    /// characters (and their escapes) is looked at.
    private func startsWith(_ prefix: [UInt16], _ u: [UInt16], at p: Int, quote: UInt16?) -> Bool {
        var e = p
        for expected in prefix {
            // A line continuation inside a quoted string is dropped before the character is read.
            while quote != nil, e + 1 < u.count, u[e] == 0x5C, isNewline(u[e + 1]) {
                e += u[e + 1] == 0x0D && e + 2 < u.count && u[e + 2] == 0x0A ? 3 : 2
            }
            guard e < u.count, !endsStyleURL(u[e], quote: quote) else { return false }
            var unit = u[e]
            if unit == 0x5C {
                guard e + 1 < u.count, !isNewline(u[e + 1]) else { return false }
                let end = endOfEscape(u, after: e)
                let read = Array(Self.cssUnescaped(String(decoding: u[e..<end], as: UTF16.self)).utf16)
                guard read.count == 1 else { return false }
                unit = read[0]
                e = end
            } else {
                e += 1
            }
            guard lower(unit) == expected else { return false }
        }
        return true
    }

    private func isNewline(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0C || unit == 0x0D }

    /// The end of the CSS escape at the backslash `start`: one character, or up to six hexadecimal digits and one
    /// white space after them.
    private func endOfEscape(_ u: [UInt16], after start: Int) -> Int {
        var e = start + 1
        while e < u.count, e - start <= 6, isHexDigit(u[e]) { e += 1 }
        guard e > start + 1 else { return start + 2 }
        return e < u.count && isSpace(u[e]) ? e + 1 : e
    }

    private func isHexDigit(_ unit: UInt16) -> Bool {
        (unit >= 0x30 && unit <= 0x39) || ((unit | 0x20) >= 0x61 && (unit | 0x20) <= 0x66)
    }

    private func endsStyleURL(_ unit: UInt16, quote: UInt16?) -> Bool {
        if let quote { return unit == quote }
        return isSpace(unit) || [0x22, 0x27, 0x29].contains(unit)
    }

    // MARK: Helpers

    private func found(_ range: Range<Int>) -> Found {
        Found(range: range, text: String(decoding: units[range], as: UTF16.self))
    }

    private func matchesScheme(at p: Int) -> Bool { matchesScheme(in: units, at: p) }

    private func matchesScheme(in text: [UInt16], at p: Int) -> Bool {
        guard p >= 0, p + Self.scheme.count <= text.count else { return false }
        for (offset, unit) in Self.scheme.enumerated() where lower(text[p + offset]) != unit { return false }
        return true
    }

    private func lower(_ unit: UInt16) -> UInt16 { unit >= 0x41 && unit <= 0x5A ? unit + 32 : unit }
    private func isLetter(_ unit: UInt16) -> Bool { (unit | 0x20) >= 0x61 && (unit | 0x20) <= 0x7A }
    private func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0C || unit == 0x0D
    }
}

extension HTMLVaultURLs {
    /// The text of a CSS URL with its escapes read: `\` and up to six hexadecimal digits (and one white space after
    /// them) is that code point (U+FFFD when it is none), `\` and another character is that character.
    static func cssUnescaped(_ text: String) -> String {
        var result = ""
        var scalars = Array(text.unicodeScalars)[...]
        while let scalar = scalars.popFirst() {
            guard scalar == "\\", let next = scalars.first else {
                result.unicodeScalars.append(scalar)
                continue
            }
            if ["\n", "\r", "\u{0C}"].contains(next) {
                // A line continuation (in a quoted string): the backslash and the line break are dropped.
                scalars.removeFirst()
                if next == "\r", scalars.first == "\n" { scalars.removeFirst() }
                continue
            }
            var hex = ""
            while hex.count < 6, let digit = scalars.first, digit.properties.isASCIIHexDigit {
                hex.unicodeScalars.append(digit)
                scalars.removeFirst()
            }
            guard !hex.isEmpty else {
                result.unicodeScalars.append(next)
                scalars.removeFirst()
                continue
            }
            if let space = scalars.first, [" ", "\t", "\n", "\r", "\u{0C}"].contains(space) { scalars.removeFirst() }
            let value = UInt32(hex, radix: 16) ?? 0
            result.unicodeScalars.append(value == 0 ? "\u{FFFD}" : Unicode.Scalar(value) ?? "\u{FFFD}")
        }
        return result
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
        // A character reference or an escape of CSS may spell any character of the scheme: a text with none of
        // them and no `//` (of the scheme or of a scheme-relative URL) has no such URL.
        guard text.contains("//") || text.contains("&") || text.contains("\\")
        else { return [] }
        let hidden = (document.codeBlocks.map(\.location.range) + document.comments.map(\.location.range))
            .sorted { $0.lowerBound < $1.lowerBound }
        let scanned = HTMLVaultURLs(text, hidden: hidden).scan()
        let knownRanges = CoveringRanges(known)
        let hiddenRanges = CoveringRanges(hidden)
        let tagRanges = CoveringRanges(scanned.tags)
        func isKnown(_ range: Range<Int>) -> Bool { knownRanges.covers(range) }
        func isHidden(_ position: Int) -> Bool { hiddenRanges.covers(position..<(position + 1)) }
        var result: [FileLink] = []
        for url in scanned.urls where !isKnown(url.range) {
            let decoded = VaultURL.decodingHTMLReferences(url.text)
            let target = url.cssEscaped ? HTMLVaultURLs.cssUnescaped(decoded) : decoded
            if let found = link(target: target, range: url.range) {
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
                !tagRanges.covers(range.lowerBound..<(range.lowerBound + 1)),
                let found = link(
                    target: VaultURL.decodingHTMLReferences(source.substring(with: match.range)), range: range)
            else { continue }
            result.append(found)
        }
        return result
    }
}

/// Ranges asked whether one of them covers a range, in logarithmic time: many URLs of one long note are checked
/// against many ranges (the tags, the code, the destinations read already).
struct CoveringRanges {
    private let lowerBounds: [Int]
    /// The largest upper bound of the ranges up to each one (sorted by their lower bound).
    private let reach: [Int]

    init(_ ranges: [Range<Int>]) {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        lowerBounds = sorted.map(\.lowerBound)
        var reach: [Int] = []
        reach.reserveCapacity(sorted.count)
        for range in sorted { reach.append(max(reach.last ?? Int.min, range.upperBound)) }
        self.reach = reach
    }

    /// Whether a range contains all of `range`.
    func covers(_ range: Range<Int>) -> Bool {
        // the number of ranges that start at or before the start of `range`
        var low = 0
        var high = lowerBounds.count
        while low < high {
            let middle = (low + high) / 2
            if lowerBounds[middle] <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        return low > 0 && reach[low - 1] >= range.upperBound
    }
}

extension AttachmentProtection {
    /// `note62://vault/attachments/photo.jpg?x#page=2` (written) with `photo-2.jpg` for the file stored at `stored` gives
    /// `note62://vault/attachments/photo-2.jpg?x#page=2`: the folder of the file the URL names, the new name, and the
    /// query and the fragment as written. `nil` when the text is not a URL of the vault (it was read through
    /// escapes this rewrite does not repeat): the caller keeps the link and reports it.
    static func redirectedVaultURL(_ written: String, to name: String, from stored: String) -> String? {
        // Read as the parser reads it: `&#38;` is not the `#` of a fragment. The query and the fragment are written
        // back with `&` as `&amp;`, which HTML and a Markdown destination both read as `&`.
        guard
            let parts = VaultURL.parts(of: VaultURL.decodingHTMLReferences(written))
                ?? VaultURL.parts(of: VaultURL.unescapingMarkdown(written))
        else { return nil }
        let suffix = safeSuffix(parts.suffix)
        let folder = VaultPath.parent(of: LockedAttachment.plainPath(of: stored) ?? stored)
        let segments = (folder.isEmpty ? [] : folder.split(separator: "/").map(String.init)) + [name]
        return parts.prefix + "/" + segments.map { AttachmentLink.encodedSegment($0) }.joined(separator: "/")
            + suffix
    }

    /// The query and the fragment as they are written into any context (an attribute in either quote or none, `srcset`,
    /// `url(…)` with or without quotes, a Markdown destination with or without `<…>`): what ends one of them is
    /// percent-encoded, `&` is written as `&amp;`.
    private static func safeSuffix(_ suffix: String) -> String {
        var result = ""
        for character in suffix {
            switch character {
            case "&": result += "&amp;"
            case "'", "\"", "`", "<", ">", "(", ")", "\\", ",", ";":
                result += character.unicodeScalars.map { String(format: "%%%02X", $0.value) }.joined()
            case _ where character.isWhitespace: result += character.utf8.map { String(format: "%%%02X", $0) }.joined()
            default: result.append(character)
            }
        }
        return result
    }
}
