// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// Finds the inline elements of the text of one line. Elements never cross a line (a code span or an
/// emphasis that is closed on a later line is plain text here). Tags, dates and priorities are not looked for
/// inside code, links, URLs, math and badges; they must start the text or follow a space.
struct InlineScanner {
    /// Lines longer than this (in scalars) are not scanned for inline elements.
    static let maxLineLength = 10_000

    let s: Scalars
    let isTask: Bool
    let spans: CodeSpans
    let memo = LineMemo()
    /// The keys of the link labels that are defined in the note (see `LinkReferences`).
    let references: Set<String>
    /// The keys of the references that this line tried to resolve, for the lines to scan again when a definition
    /// appears or goes away.
    var candidates: [String] { memo.queried }
    /// What the line has at all, so the scan for bare links and addresses is skipped when it cannot find one.
    let hasAt: Bool
    let hasColon: Bool
    /// Marks scalars where tags, dates and priorities must not be recognized.
    private(set) var mask: [Bool]
    private(set) var tokens: [RawToken] = []
    private var sawDue = false
    private var sawPriority = false

    init(_ s: Scalars, isTask: Bool, spans: CodeSpans, references: Set<String> = []) {
        self.s = s
        self.isTask = isTask
        self.spans = spans
        self.references = references
        hasAt = s.contains("@")
        hasColon = s.contains(":")
        mask = [Bool](repeating: false, count: s.count)
    }

    mutating func run(_ lo: Int, _ hi: Int) {
        guard lo < hi else { return }
        scanSpan(lo, hi, links: true)
        scanWords(lo, hi)
    }

    /// The `^id` at the end of `segment` (before trailing spaces), when it is not inside code or a link.
    func blockID(in segment: Range<Int>) -> Range<Int>? {
        var end = segment.upperBound
        while end > segment.lowerBound, isSpace(s[end - 1]) { tick(); end -= 1 }
        var start = end
        while start > segment.lowerBound, isBlockIDScalar(s[start - 1]) { tick(); start -= 1 }
        guard start > segment.lowerBound, start < end, s[start - 1] == "^" else { return nil }
        let caret = start - 1
        guard caret == segment.lowerBound || isSpace(s[caret - 1]), !mask[caret] else { return nil }
        return caret..<end
    }

    mutating func add(_ kind: TokenKind, _ lo: Int, _ hi: Int) {
        tokens.append(RawToken(kind: kind, lo: lo, hi: hi))
    }

    mutating func protect(_ lo: Int, _ hi: Int) {
        for i in lo..<min(hi, s.count) { mask[i] = true }
    }

    // MARK: Spans, links and emphasis

    private struct Delimiter {
        var char: Unicode.Scalar
        var pos: Int
        var remaining: Int
        var original: Int
        var canOpen: Bool
        var canClose: Bool
    }

    mutating func scanSpan(_ lo: Int, _ hi: Int, links: Bool) {
        var delimiters: [Delimiter] = []
        var i = lo
        while i < hi {
            tick()
            let c = s[i]
            switch c {
            case "\\":
                i += i + 1 < hi && isASCIIPunctuation(s[i + 1]) ? 2 : 1
            case "`":
                if let end = spans.end(s, at: i, hi) {
                    let n = runLength(s, i, hi)
                    add(.inlineCode, i, end)
                    add(.syntaxMarker, i, i + n)
                    add(.syntaxMarker, end - n, end)
                    protect(i, end)
                    i = end
                } else {
                    i += runLength(s, i, hi)
                }
            case "!":
                i = embedOrImage(at: i, hi, insideLink: !links) ?? i + 1
            case "[":
                i = links ? bracket(at: i, hi) ?? i + 1 : i + 1
            case "<":
                i = angleBracket(at: i, hi, links: links)
            case "$":
                i = dollar(at: i, hi)
            case "*", "_", "~", "=":
                let n = runLength(s, i, hi)
                if delimiters.count < 2000, c == "*" || c == "_" || n == 2 {
                    delimiters.append(delimiter(c, at: i, count: n, lo: lo, hi: hi))
                }
                i += n
            default:
                if links, let end = bareLinkEnd(at: i, lo: lo, hi) {
                    add(.url, i, end)
                    protect(i, end)
                    i = end
                } else {
                    i += 1
                }
            }
        }
        processEmphasis(&delimiters)
    }

    /// What starts with a `<` at `i`: raw HTML (what is inside the tag, `<a href="*">`, is not Markdown) or an
    /// autolink. Returns the index after it.
    private mutating func angleBracket(at i: Int, _ hi: Int, links: Bool) -> Int {
        if let end = htmlCommentEnd(s, i, hi, memo) ?? htmlTagEnd(s, i, hi, memo) {
            protect(i, end)
            return end
        }
        guard let end = autolinkEnd(s, i, hi) else { return i + 1 }
        if links { add(.url, i, end) }
        protect(i, end)
        return end
    }

    /// Inline math at the `$` at `i`; a `${toc}` inside a sentence is text, not a formula (docs/02).
    private mutating func dollar(at i: Int, _ hi: Int) -> Int {
        if hasTocPlaceholder(at: i, hi) { return i + 6 }
        guard let end = mathEnd(s, i, hi, memo) else { return i + 1 }
        add(.math, i, end)
        protect(i, end)
        return end
    }

    /// `![[file]]` or `![alt](url)` or `![alt][ref]` with the `!` at `i`; returns the index after it. Inside the
    /// text of a link only images are looked for (`[![a](b)](c)`).
    private mutating func embedOrImage(at i: Int, _ hi: Int, insideLink: Bool) -> Int? {
        guard i + 1 < hi, s[i + 1] == "[" else { return nil }
        if !insideLink, i + 2 < hi, s[i + 2] == "[", let end = wikilink(at: i + 1, bang: i, hi) { return end }
        if let end = markdownLink(at: i + 1, bang: i, hi) { return end }
        guard let close = labelEnd(s, i + 1, hi, spans, memo) else { return nil }
        return referenceLink(open: i + 1, close: close, bang: i, hi)
    }

    /// A link, badge or wikilink starting with the `[` at `i`.
    private mutating func bracket(at i: Int, _ hi: Int) -> Int? {
        if i + 1 < hi, s[i + 1] == "[", let end = wikilink(at: i, bang: nil, hi) { return end }
        if let end = footnoteReference(at: i, hi) { return end }
        guard let close = labelEnd(s, i, hi, spans, memo) else { return nil }
        if close + 1 < hi, s[close + 1] == "{", let end = badgeEnd(close + 1, hi) {
            add(.badge, i, end)
            add(.badgeAttributes, close + 1, end)
            protect(i, end)
            return end
        }
        if let end = markdownLink(at: i, bang: nil, hi) { return end }
        return referenceLink(open: i, close: close, bang: nil, hi)
    }

    /// `[[target|text]]` with the first `[` at `open` (`bang` is the `!` of an embed).
    private mutating func wikilink(at open: Int, bang: Int?, _ hi: Int) -> Int? {
        var j = open + 2
        var close: Int?
        while j + 1 < hi {
            tick()
            if s[j] == "\\" {
                j += 2
            } else if s[j] == "]", s[j + 1] == "]" {
                close = j
                break
            } else if s[j] == "[", s[j + 1] == "[" {
                return nil
            } else {
                j += 1
            }
        }
        guard let end = close, end > open + 2 else { return nil }
        let start = bang ?? open
        add(bang == nil ? .wikilink : .embed, start, end + 2)
        add(.syntaxMarker, start, open + 2)
        add(.syntaxMarker, end, end + 2)
        // `|` (also escaped, as `\|` in a table) separates the target from the text.
        var bar = open + 2
        var targetEnd = end
        while bar < end {
            tick()
            if s[bar] == "|" {
                targetEnd = bar
                break
            }
            if s[bar] == "\\", bar + 1 < end {
                if s[bar + 1] == "|" {
                    targetEnd = bar
                    bar += 1
                    break
                }
                bar += 2
            } else {
                bar += 1
            }
        }
        if targetEnd > open + 2 { add(.linkTarget, open + 2, targetEnd) }
        if bar + 1 < end { add(.linkText, bar + 1, end) }
        protect(start, end + 2)
        return end + 2
    }

    /// `[text](url)` or `![alt](url)` with the `[` at `open`.
    private mutating func markdownLink(at open: Int, bang: Int?, _ hi: Int) -> Int? {
        guard let close = labelEnd(s, open, hi, spans, memo), close + 1 < hi, s[close + 1] == "(",
            let destination = linkDestination(s, close + 1, hi, memo)
        else { return nil }
        let start = bang ?? open
        let end = destination.end
        add(bang == nil ? .link : .image, start, end)
        if close > open + 1 {
            add(.linkText, open + 1, close)
            // The text of an image is the alt text: nothing in it is formatted.
            if bang == nil { scanSpan(open + 1, close, links: false) }
        }
        if !destination.target.isEmpty {
            add(.linkTarget, destination.target.lowerBound, destination.target.upperBound)
        }
        protect(start, end)
        return end
    }

    /// End of `{...}` at `open` when it holds the class `.badge`.
    private func badgeEnd(_ open: Int, _ hi: Int) -> Int? {
        guard let close = memo.nextBrace(s, from: open), close < hi else { return nil }
        let words = s[(open + 1)..<close].split(whereSeparator: isSpace)
        return words.contains(where: { $0.elementsEqual(".badge".unicodeScalars) }) ? close + 1 : nil
    }

    func hasTocPlaceholder(at i: Int, _ hi: Int) -> Bool {
        let toc: Scalars = ["$", "{", "t", "o", "c", "}"]
        return i + toc.count <= hi && (0..<toc.count).allSatisfy { s[i + $0] == toc[$0] }
    }

    /// End of a bare URL (`scheme://...` or `www.`) starting at `i`, trailing punctuation excluded.
    func urlEnd(at i: Int, _ hi: Int) -> Int? {
        var j = i
        if hasWWWPrefix(at: i, hi) {
            j = i + 4
        } else {
            guard i >= memo.schemeRunFailedUntil else { return nil }
            while j < hi, isASCIILetter(s[j]) || isASCIIDigit(s[j]) || s[j] == "+" || s[j] == "." || s[j] == "-" {
                tick()
                j += 1
            }
            tick(j - i)
            guard j + 3 < hi, s[j] == ":", s[j + 1] == "/", s[j + 2] == "/" else {
                // No `://` after this run of scheme characters: no start inside the same run has one.
                memo.schemeRunFailedUntil = j
                return nil
            }
            guard isLinkedScheme(s[i..<j]) else { return nil }
            j += 3
        }
        var end = j
        while end < hi, !isUnicodeWhitespace(s[end]), s[end] != "<" { tick(); end += 1 }
        tick(end - j)
        while end > j, ".,;:!?'\"*_~".unicodeScalars.contains(s[end - 1]) { tick(); end -= 1 }
        // A closing parenthesis belongs to the URL only when it has an opening one.
        var opening = 0
        var closing = 0
        for c in s[j..<end] {
            if c == "(" { opening += 1 } else if c == ")" { closing += 1 }
        }
        while end > j, s[end - 1] == ")", opening < closing {
            tick()
            end -= 1
            closing -= 1
        }
        return end > j ? end : nil
    }

    /// The schemes that the preview (linkify) makes a link of: `http`, `https` and `ftp`, in any case.
    private func isLinkedScheme(_ scheme: ArraySlice<Unicode.Scalar>) -> Bool {
        let name = String(String.UnicodeScalarView(scheme.map(lowerASCII)))
        return name == "http" || name == "https" || name == "ftp"
    }

    private func hasWWWPrefix(at i: Int, _ hi: Int) -> Bool {
        let www: Scalars = ["w", "w", "w", "."]
        return i + 5 <= hi && (0..<4).allSatisfy { lowerASCII(s[i + $0]) == www[$0] }
    }

    // MARK: Emphasis

    private func delimiter(_ c: Unicode.Scalar, at i: Int, count n: Int, lo: Int, hi: Int) -> Delimiter {
        let before: Unicode.Scalar = i > lo ? s[i - 1] : " "
        let after: Unicode.Scalar = i + n < hi ? s[i + n] : " "
        let beforeSpace = isUnicodeWhitespace(before)
        let afterSpace = isUnicodeWhitespace(after)
        let beforePunct = isPunctuationOrSymbol(before)
        let afterPunct = isPunctuationOrSymbol(after)
        let left = !afterSpace && (!afterPunct || beforeSpace || beforePunct)
        let right = !beforeSpace && (!beforePunct || afterSpace || afterPunct)
        if c == "_" {
            return Delimiter(
                char: c, pos: i, remaining: n, original: n, canOpen: left && (!right || beforePunct),
                canClose: right && (!left || afterPunct))
        }
        return Delimiter(char: c, pos: i, remaining: n, original: n, canOpen: left, canClose: right)
    }

    /// The delimiter-stack algorithm of CommonMark for `*`, `_` and, with exactly two characters, `~~` and `==`.
    /// The live delimiters are a linked list and a closer that found no opener remembers where the next search of
    /// its kind may stop (`openers_bottom`), so a line of `*a*a*a...` is scanned in linear time.
    private mutating func processEmphasis(_ d: inout [Delimiter]) {
        var prev = Array(-1..<(d.count - 1))
        var next = Array(1...(d.count + 1))
        var floors: [Int: Int] = [:]
        func remove(_ i: Int) {
            if prev[i] >= 0 { next[prev[i]] = next[i] }
            if next[i] < d.count { prev[next[i]] = prev[i] }
        }
        var closer = 0
        while closer < d.count {
            tick()
            guard d[closer].canClose, d[closer].remaining > 0 else {
                closer += 1
                continue
            }
            let kind = Int(d[closer].char.value) * 6 + (d[closer].canOpen ? 3 : 0) + d[closer].original % 3
            let floor = floors[kind] ?? 0
            var opener = prev[closer]
            while opener >= floor, !canPair(d[opener], d[closer]) {
                tick()
                opener = prev[opener]
            }
            guard opener >= floor else {
                floors[kind] = closer
                closer += 1
                continue
            }
            let isDouble = d[closer].char == "~" || d[closer].char == "="
            let use = isDouble || (d[opener].remaining >= 2 && d[closer].remaining >= 2) ? 2 : 1
            let openStart = d[opener].pos + d[opener].remaining - use
            let closeEnd = d[closer].pos + use
            let tokenKind: TokenKind =
                switch d[closer].char {
                case "~": .strikethrough
                case "=": .highlight
                default: use == 2 ? .strong : .emphasis
                }
            add(tokenKind, openStart, closeEnd)
            add(.syntaxMarker, openStart, openStart + use)
            add(.syntaxMarker, closeEnd - use, closeEnd)
            d[opener].remaining -= use
            d[closer].remaining -= use
            d[closer].pos += use
            var between = next[opener]
            while between < closer {
                tick()
                d[between].remaining = 0
                let following = next[between]
                remove(between)
                between = following
            }
            if d[opener].remaining == 0 { remove(opener) }
            if d[closer].remaining == 0 {
                remove(closer)
                closer += 1
            }
        }
    }

    private func canPair(_ o: Delimiter, _ c: Delimiter) -> Bool {
        guard o.char == c.char, o.canOpen, o.remaining > 0 else { return false }
        if o.char == "~" || o.char == "=" { return true }
        // "Rule of three": a delimiter that can both open and close only matches when the lengths allow it.
        let eitherBoth = o.canClose || c.canOpen
        let sumMultipleOfThree = (o.original + c.original) % 3 == 0
        let bothMultiplesOfThree = o.original % 3 == 0 && c.original % 3 == 0
        return !(eitherBoth && sumMultipleOfThree && !bothMultiplesOfThree)
    }

    // MARK: Tags, dates, priorities

    private func isBoundary(_ k: Int, _ hi: Int) -> Bool {
        k >= hi || isSpace(s[k]) || s[k] == "," || s[k] == ";" || s[k] == "." || s[k] == ")"
    }

    private func isFree(_ lo: Int, _ hi: Int) -> Bool { !mask[lo..<hi].contains(true) }

    private mutating func scanWords(_ lo: Int, _ hi: Int) {
        var i = lo
        while i < hi {
            tick()
            guard !isSpace(s[i]) else {
                i += 1
                continue
            }
            var tokenEnd: Int?
            if i == lo || isSpace(s[i - 1]), !mask[i] {
                switch s[i] {
                case "@": tokenEnd = scanDate(i, hi)
                case "!": tokenEnd = isTask ? scanPriority(i, hi) : nil
                case "#": tokenEnd = scanTag(i, hi)
                default: break
                }
            }
            if let end = tokenEnd {
                i = end
            } else {
                while i < hi, !isSpace(s[i]) { tick(); i += 1 }
            }
        }
    }

    private func digitsValue(_ index: Int, _ count: Int, _ hi: Int) -> Int? {
        guard index + count <= hi else { return nil }
        var value = 0
        for c in s[index..<(index + count)] {
            guard isASCIIDigit(c) else { return nil }
            value = value * 10 + Int(c.value - 48)
        }
        return value
    }

    private func daysInMonth(_ year: Int, _ month: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// `@YYYY-MM-DD` with a real date, optionally ` H:MM` (exactly one space), ending at a boundary.
    private mutating func scanDate(_ i: Int, _ hi: Int) -> Int? {
        guard i + 11 <= hi, s[i + 5] == "-", s[i + 8] == "-",
            let year = digitsValue(i + 1, 4, hi), let month = digitsValue(i + 6, 2, hi),
            let day = digitsValue(i + 9, 2, hi),
            (1...9999).contains(year), (1...12).contains(month), day >= 1, day <= daysInMonth(year, month)
        else { return nil }
        var stop = i + 11
        if stop + 1 < hi, s[stop] == " ", let end = timeEnd(stop + 1, hi), isBoundary(end, hi) { stop = end }
        guard isBoundary(stop, hi), isFree(i, stop) else { return nil }
        // Of several dates in a task the first counts; the others are plain text (docs/07).
        if isTask {
            guard !sawDue else { return stop }
            sawDue = true
        }
        add(.date, i, stop)
        return stop
    }

    private func timeEnd(_ p: Int, _ hi: Int) -> Int? {
        var q = p
        while q < hi, q - p < 2, isASCIIDigit(s[q]) { tick(); q += 1 }
        guard q > p, q < hi, s[q] == ":", q + 3 <= hi, let hour = digitsValue(p, q - p, hi),
            let minute = digitsValue(q + 1, 2, hi), hour <= 23, minute <= 59
        else { return nil }
        return q + 3
    }

    private mutating func scanPriority(_ i: Int, _ hi: Int) -> Int? {
        var stop = i
        while stop < hi, s[stop] == "!" { tick(); stop += 1 }
        // A standalone word only: `Hurá!`, `!!!!` and `a!b` are not priorities.
        guard stop - i <= 3, stop >= hi || isSpace(s[stop]), isFree(i, stop), !sawPriority else { return nil }
        sawPriority = true
        add(.priority(level: stop - i), i, stop)
        return stop
    }

    private mutating func scanTag(_ i: Int, _ hi: Int) -> Int? {
        var stop = i + 1
        guard stop < hi, s[stop].properties.isAlphabetic else { return nil }
        while stop < hi, isTagScalar(s[stop]) { tick(); stop += 1 }
        guard isBoundary(stop, hi), isFree(i, stop), !isHexColor(s[(i + 1)..<stop]) else { return nil }
        add(.tag, i, stop)
        return stop
    }
}

// MARK: Scalar-level helpers

func lowerASCII(_ c: Unicode.Scalar) -> Unicode.Scalar {
    c.value >= 65 && c.value <= 90 ? Unicode.Scalar(c.value + 32) ?? c : c
}

private func isBlockIDScalar(_ c: Unicode.Scalar) -> Bool {
    isASCIILetter(c) || isASCIIDigit(c) || c == "-"
}

/// Letters, decimal digits, combining marks (decomposed accents) and `- _ /` may continue a tag.
private func isTagScalar(_ c: Unicode.Scalar) -> Bool {
    switch c.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber: return true
    default: return c.properties.isAlphabetic || c == "-" || c == "_" || c == "/"
    }
}

/// `#` + 3, 4, 6 or 8 hex characters with at least one digit is a color, not a tag (docs/02); `#face` is a tag.
private func isHexColor(_ name: ArraySlice<Unicode.Scalar>) -> Bool {
    guard [3, 4, 6, 8].contains(name.count) else { return false }
    var hasDigit = false
    for scalar in name {
        switch scalar.value {
        case 48...57: hasDigit = true
        case 65...70, 97...102: break
        default: return false
        }
    }
    return hasDigit
}

/// End (exclusive) of the `]` that closes the `[` at `open`: nested brackets, escapes, code spans and tags are
/// skipped. The brackets of the line are paired once (`LineMemo`), so asking for each `[` is not a scan of the line.
func labelEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ spans: CodeSpans, _ memo: LineMemo) -> Int? {
    guard let close = memo.closingBracket(s, open, spans), close < hi else { return nil }
    return close
}

/// End (exclusive) of inline math `$...$` starting at `open`, or nil. The opening `$` is followed and the
/// closing one preceded by a non-space, and the closing one is not followed by a digit (so `$5 and $6` is text).
func mathEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo? = nil) -> Int? {
    // `$$ x $$` in the text of a paragraph is display math too.
    if open + 3 < hi, s[open + 1] == "$" {
        guard open < (memo?.displayMathFrom ?? Int.max) else { return nil }
        var k = open + 2
        while k + 1 < hi {
            tick()
            if s[k] == "\\" {
                k += 2
            } else if s[k] == "$", s[k + 1] == "$" {
                return k > open + 2 ? k + 2 : nil
            } else {
                k += 1
            }
        }
        if hi == s.count { memo?.displayMathFrom = open }
        return nil
    }
    guard open + 1 < hi, !isSpace(s[open + 1]), s[open + 1] != "$", open < (memo?.mathFrom ?? Int.max) else {
        return nil
    }
    var j = open + 2
    while j < hi {
        tick()
        if s[j] == "\\" {
            j += 2
            continue
        }
        if s[j] == "$", !isSpace(s[j - 1]), j + 1 >= hi || !isASCIIDigit(s[j + 1]) { return j + 1 }
        j += 1
    }
    if hi == s.count { memo?.mathFrom = open }
    return nil
}

// swiftlint:enable identifier_name
