// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// Reference links (`[text][label]`, `[label][]`, `[label]`) and their definitions (`[label]: /url "title"`), and
/// footnotes (`[^1]`, `[^1]: text`). A reference is a link only when its label is defined somewhere in the note, so
/// the tokenizer collects the labels of the definitions in one pass and scans the lines that use a label again
/// when the set of labels changes (see `MarkdownTokenizer`). Footnote labels are kept in the same set with a prefix
/// that no link label can have (`footnotePrefix`).
enum LinkReferences {
    /// The key of a link label: case folded, runs of white space turned into one space, trimmed (as the preview does
    /// it), with no Unicode normalization (`é` and `e` + U+0301 are two labels there). Backslash escapes are not
    /// interpreted (`[a\]]` matches `[A\]]`).
    static func key(_ label: ArraySlice<Unicode.Scalar>) -> String {
        if let fast = asciiKey(label) { return fast }
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for c in label {
            if isUnicodeWhitespace(c) {
                pendingSpace = !scalars.isEmpty
            } else {
                if pendingSpace { scalars.append(" ") }
                pendingSpace = false
                scalars.append(c)
            }
        }
        let text = String(scalars)
        // Case folding: `ẞ` and `SS` are the same label.
        return opaque(text.uppercased().lowercased().replacingOccurrences(of: "ß", with: "ss"))
    }

    /// The key of a label of ASCII only (nearly all of them), without the detour through `String` case mapping.
    private static func asciiKey(_ label: ArraySlice<Unicode.Scalar>) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(label.count)
        var pendingSpace = false
        for c in label {
            guard c.value < 128 else { return nil }
            if isUnicodeWhitespace(c) {
                pendingSpace = !bytes.isEmpty
            } else {
                if pendingSpace { bytes.append(0x20) }
                pendingSpace = false
                bytes.append(c.value >= 65 && c.value <= 90 ? UInt8(c.value + 32) : UInt8(c.value))
            }
        }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    /// The UTF-8 bytes of `text` as scalars of U+0000...U+00FF. Swift compares strings by canonical equivalence
    /// (`é` equals `e` + U+0301); the preview compares labels by their code points only, and bytes as Latin-1
    /// letters have no canonical equivalents, so the keys of two labels are equal exactly when the code points are.
    static func opaque(_ text: String) -> String {
        String(String.UnicodeScalarView(text.utf8.map { Unicode.Scalar($0) }))
    }

    /// The key of a footnote: the name as written (the preview, `markdown-it-footnote`, is case sensitive and does
    /// not touch the name), with a `^` in front so it cannot meet the key of a link label.
    /// A scalar that no label key has (they hold U+0000...U+00FF only), so `[^a]` never meets the label `^a`.
    static let footnotePrefix = "\u{10FFFF}"

    static func footnoteKey(_ name: ArraySlice<Unicode.Scalar>) -> String {
        footnotePrefix + opaque(String(String.UnicodeScalarView(name)))
    }

    /// The `]` that closes the link label that starts with the `[` at `open`: at most 999 characters, no unescaped
    /// brackets inside, not only white space. Nil when it is not a label.
    static func labelEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
        guard open < hi, s[open] == "[" else { return nil }
        var i = open + 1
        var hasContent = false
        while i < hi {
            tick()
            switch s[i] {
            case "\\":
                hasContent = true
                i += i + 1 < hi && isASCIIPunctuation(s[i + 1]) ? 2 : 1
                continue
            case "[": return nil
            case "]": return hasContent && i - open <= 1000 ? i : nil
            default: if !isUnicodeWhitespace(s[i]) { hasContent = true }
            }
            i += 1
        }
        return nil
    }

    /// A definition `[label]: destination "title"` that fills the line `s[from...]` (the title is optional).
    struct Definition {
        var label: Range<Int>
        var destination: Range<Int>
        var key: String
        /// The title without its quotes, nil when there is none.
        var title: Range<Int>?
        /// The end of the definition without the white space after it.
        var end: Int
    }

    static func definition(_ s: Scalars, from: Int) -> Definition? {
        guard let head = definitionHead(s, from: from) else { return nil }
        let j = skipWhite(s, head.afterColon)
        guard let line = destinationLine(s, from: j) else { return nil }
        return Definition(
            label: head.label, destination: line.destination, key: head.key, title: line.title,
            end: line.end)
    }

    /// `[label]:` at `from`: the label (without brackets), its key and the index after the colon.
    private struct Head {
        var label: Range<Int>
        var key: String
        var afterColon: Int
    }

    private static func definitionHead(_ s: Scalars, from: Int) -> Head? {
        guard from < s.count, s[from] == "[", let close = labelEnd(s, from, s.count), close + 1 < s.count,
            s[close + 1] == ":"
        else { return nil }
        return Head(label: (from + 1)..<close, key: key(s[(from + 1)..<close]), afterColon: close + 2)
    }

    private static func skipWhite(_ s: Scalars, _ from: Int) -> Int {
        var j = from
        while j < s.count, isSpace(s[j]) { tick(); j += 1 }
        return j
    }

    /// A definition `[label]:` that has nothing else on its line: the destination is on the next line.
    static func definitionOpening(_ s: Scalars, from: Int) -> (label: Range<Int>, key: String)? {
        guard let head = definitionHead(s, from: from), skipWhite(s, head.afterColon) == s.count else { return nil }
        return (head.label, head.key)
    }

    /// The destination, and the title after it when it is on the same line, of a definition: `/url`,
    /// `<my url> 'title'`. `end` is where the destination or the title ends. Nil when something else follows.
    struct DestinationLine {
        var destination: Range<Int>
        var title: Range<Int>?
        var end: Int
    }

    static func destinationLine(_ s: Scalars, from: Int) -> DestinationLine? {
        guard let target = definitionDestination(s, from: from), let title = titleAfter(s, target.end) else {
            return nil
        }
        return DestinationLine(destination: target.range, title: title.range, end: title.end ?? target.end)
    }

    /// A line that is a title and nothing else (`"title"`, `'title'`, `(title)`), after a destination that ended its
    /// line: the title without its quotes and the end of the title.
    static func titleLine(_ s: Scalars, from: Int) -> (title: Range<Int>, end: Int)? {
        guard from < s.count, s[from] == "\"" || s[from] == "'" || s[from] == "(",
            let end = titleEnd(s, from, s.count), s[end...].allSatisfy(isSpace)
        else { return nil }
        return ((from + 1)..<(end - 1), end)
    }

    /// The destination of a definition at `start`: `<...>` (possibly empty) or a non-empty one without brackets.
    private static func definitionDestination(_ s: Scalars, from start: Int) -> (range: Range<Int>, end: Int)? {
        guard start < s.count else { return nil }
        if s[start] == "<" { return angleDestination(s, start, s.count) }
        guard let plain = plainDestination(s, start, s.count), !plain.range.isEmpty else { return nil }
        return plain
    }

    /// What follows the destination of a definition: only white space, or a title (after a space) and then only
    /// white space. Nil when it is something else; `range` is the title without its quotes and `end` where the
    /// title ends (both nil without a title).
    private static func titleAfter(_ s: Scalars, _ destinationEnd: Int) -> (range: Range<Int>?, end: Int?)? {
        var end = destinationEnd
        while end < s.count, isSpace(s[end]) { tick(); end += 1 }
        if end == s.count { return (nil, nil) }
        guard end > destinationEnd, s[end] == "\"" || s[end] == "'" || s[end] == "(",
            let titleEnd = titleEnd(s, end, s.count), s[titleEnd...].allSatisfy(isSpace)
        else { return nil }
        return ((end + 1)..<(titleEnd - 1), titleEnd)
    }

    /// A footnote definition `[^name]: text` at `from`: the end of `[^name]:` and the key.
    static func footnoteDefinition(_ s: Scalars, from: Int) -> (end: Int, key: String)? {
        guard let close = footnoteEnd(s, from, s.count, nil), close + 1 < s.count, s[close + 1] == ":" else {
            return nil
        }
        return (close + 2, footnoteKey(s[(from + 2)..<close]))
    }

    /// The `]` of a footnote reference `[^name]` at `open`: as in the preview the name is anything up to the first
    /// `]` that has no space (U+0020) in it.
    static func footnoteEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo?) -> Int? {
        guard open + 2 < hi, s[open] == "[", s[open + 1] == "^" else { return nil }
        var i = open + 2
        if let memo {
            // The first `]` and the first space after the name; the nearer one decides.
            guard let close = memo.next("]", in: s, from: i), close < hi, close > i else { return nil }
            let space = memo.next(" ", in: s, from: i)
            return space.map { $0 > close } ?? true ? close : nil
        }
        while i < hi {
            tick()
            if s[i] == "]" { return i > open + 2 ? i : nil }
            if s[i] == " " { return nil }
            i += 1
        }
        return nil
    }
}

// MARK: Raw HTML, autolinks and e-mail addresses

/// End (exclusive) of an inline HTML tag (open tag with attributes, closing tag, processing instruction,
/// declaration, CDATA) starting at `open`, or nil. Comments are `htmlCommentEnd`. A tag stays on one line.
func htmlTagEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo? = nil) -> Int? {
    guard open + 2 < hi, s[open] == "<" else { return nil }
    let first = s[open + 1]
    if first == "/" { return closingTagEnd(s, open, hi) }
    if first == "?" {
        guard open < (memo?.instructionFrom ?? Int.max) else { return nil }
        var j = open + 2
        while j + 1 < hi {
            tick()
            if s[j] == "?", s[j + 1] == ">" { return j + 2 }
            j += 1
        }
        if hi == s.count { memo?.instructionFrom = open }
        return nil
    }
    if first == "!" { return declarationEnd(s, open, hi, memo) }
    return openTagEnd(s, open, hi, memo)
}

/// `<![CDATA[ ... ]]>` or `<!NAME ... >`.
private func declarationEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo?) -> Int? {
    let cdata: Scalars = ["[", "C", "D", "A", "T", "A", "["]
    if open + 2 + cdata.count <= hi, Array(s[(open + 2)..<(open + 2 + cdata.count)]) == cdata {
        guard open < (memo?.cdataFrom ?? Int.max) else { return nil }
        var j = open + 2 + cdata.count
        while j + 2 < hi {
            tick()
            if s[j] == "]", s[j + 1] == "]", s[j + 2] == ">" { return j + 3 }
            j += 1
        }
        if hi == s.count { memo?.cdataFrom = open }
        return nil
    }
    guard s[open + 2].value >= 65, s[open + 2].value <= 90, open < (memo?.declarationFrom ?? Int.max) else {
        return nil
    }
    var j = open + 3
    while j < hi, s[j] != ">" { tick(); j += 1 }
    if j < hi { return j + 1 }
    if hi == s.count { memo?.declarationFrom = open }
    return nil
}

private func isTagNameStart(_ c: Unicode.Scalar) -> Bool { isASCIILetter(c) }

private func isTagNameScalar(_ c: Unicode.Scalar) -> Bool { isASCIILetter(c) || isASCIIDigit(c) || c == "-" }

private func closingTagEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    var j = open + 2
    guard j < hi, isTagNameStart(s[j]) else { return nil }
    while j < hi, isTagNameScalar(s[j]) { tick(); j += 1 }
    while j < hi, isSpace(s[j]) { tick(); j += 1 }
    return j < hi && s[j] == ">" ? j + 1 : nil
}

private func openTagEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo?) -> Int? {
    var j = open + 1
    guard isTagNameStart(s[j]) else { return nil }
    while j < hi, isTagNameScalar(s[j]) { tick(); j += 1 }
    while true {
        tick()
        let beforeSpace = j
        while j < hi, isSpace(s[j]) { tick(); j += 1 }
        guard j < hi else { return nil }
        if s[j] == ">" { return j + 1 }
        if s[j] == "/" { return j + 1 < hi && s[j + 1] == ">" ? j + 2 : nil }
        // An attribute needs white space in front of it.
        guard j > beforeSpace, isAttributeNameStart(s[j]) else { return nil }
        while j < hi, isAttributeNameScalar(s[j]) { tick(); j += 1 }
        var k = j
        while k < hi, isSpace(s[k]) { tick(); k += 1 }
        guard k < hi, s[k] == "=" else { continue }
        k += 1
        while k < hi, isSpace(s[k]) { tick(); k += 1 }
        guard k < hi, let end = attributeValueEnd(s, k, hi, memo) else { return nil }
        j = end
    }
}

/// End (exclusive) of a quoted or unquoted attribute value starting at `k`.
private func attributeValueEnd(_ s: Scalars, _ start: Int, _ hi: Int, _ memo: LineMemo?) -> Int? {
    var k = start
    if s[k] == "\"" || s[k] == "'" {
        let quote = s[k]
        k += 1
        if let memo {
            guard let end = memo.next(quote, in: s, from: k), end < hi else { return nil }
            return end + 1
        }
        while k < hi, s[k] != quote { tick(); k += 1 }
        return k < hi ? k + 1 : nil
    }
    while k < hi, !isSpace(s[k]), !"\"'=<>`".unicodeScalars.contains(s[k]) { tick(); k += 1 }
    return k > start ? k : nil
}

private func isAttributeNameStart(_ c: Unicode.Scalar) -> Bool { isASCIILetter(c) || c == "_" || c == ":" }

private func isAttributeNameScalar(_ c: Unicode.Scalar) -> Bool {
    isAttributeNameStart(c) || isASCIIDigit(c) || c == "." || c == "-"
}

/// End (exclusive) of `<scheme:...>` or `<user@host>` starting at `open`, or nil. A scheme has 2 to 32 characters.
func autolinkEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    var j = open + 1
    guard j < hi, isASCIILetter(s[j]) else { return nil }
    while j < hi, isASCIILetter(s[j]) || isASCIIDigit(s[j]) || s[j] == "+" || s[j] == "." || s[j] == "-" {
        tick(); j += 1
    }
    if j < hi, s[j] == ":", (2...32).contains(j - open - 1) {
        j += 1
        while j < hi, s[j].value > 32, s[j].value != 127, s[j] != "<", s[j] != ">" { tick(); j += 1 }
        return j < hi && s[j] == ">" ? j + 1 : nil
    }
    // `<foo@bar.example.com>`
    guard let end = emailEnd(s, open + 1, hi, strictDomain: true), end < hi, s[end] == ">" else { return nil }
    return end + 1
}

private func isEmailLocalScalar(_ c: Unicode.Scalar) -> Bool {
    isASCIILetter(c) || isASCIIDigit(c) || ".!#$%&'*+/=?^_`{|}~-".unicodeScalars.contains(c)
}

/// True when `c` may be part of the name in front of the `@` of a bare address (GFM extended autolink).
func isBareEmailScalar(_ c: Unicode.Scalar) -> Bool {
    isASCIILetter(c) || isASCIIDigit(c) || c == "." || c == "-" || c == "_" || c == "+"
}

/// End (exclusive) of an e-mail address starting at `start`, or nil. With `strictDomain` it is the address of a
/// `<...>` autolink (labels of letters, digits and `-`, at most 63 characters each); without, the GFM extended
/// autolink (letters, digits, `-` and `_`, at least one dot, no `-` or `_` at the end, a final `.` is not part of
/// the address).
func emailEnd(_ s: Scalars, _ start: Int, _ hi: Int, strictDomain: Bool) -> Int? {
    var j = start
    while j < hi, strictDomain ? isEmailLocalScalar(s[j]) : isBareEmailScalar(s[j]) { tick(); j += 1 }
    guard j > start, j < hi, s[j] == "@" else { return nil }
    j += 1
    let domainStart = j
    if strictDomain {
        var labelLength = 0
        var lastDash = false
        while j < hi {
            tick()
            let c = s[j]
            if isASCIILetter(c) || isASCIIDigit(c) || c == "-" {
                if labelLength == 0 && c == "-" { return nil }
                labelLength += 1
                lastDash = c == "-"
                if labelLength > 63 { return nil }
            } else if c == ".", labelLength > 0, !lastDash {
                labelLength = 0
            } else {
                break
            }
            j += 1
        }
        return j > domainStart && labelLength > 0 && !lastDash ? j : nil
    }
    while j < hi, isASCIILetter(s[j]) || isASCIIDigit(s[j]) || s[j] == "-" || s[j] == "_" || s[j] == "." {
        tick(); j += 1
    }
    while j > domainStart, s[j - 1] == "." { tick(); j -= 1 }
    guard j > domainStart, s[j - 1] != "-", s[j - 1] != "_" else { return nil }
    guard s[domainStart..<j].contains(".") else { return nil }
    return j
}

// swiftlint:enable identifier_name
