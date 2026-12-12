// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// The parts of `(destination "title")`, see `linkDestination`.
struct LinkDestination {
    var target: Range<Int>
    var title: Range<Int>?
    /// End (exclusive) after the `)`.
    var end: Int
}

/// The `(destination "title")` that starts at `open` (the `(`): the range of the destination without `<>`, the
/// range of the title without its quotes (nil without a title) and the end (exclusive) after the `)`. Parentheses
/// inside `<...>` and in quoted titles do not count, escaped ones and balanced ones in a plain destination do.
func linkDestination(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo? = nil) -> LinkDestination? {
    var j = open + 1
    while j < hi, isSpace(s[j]) { tick(); j += 1 }
    guard let target = j < hi && s[j] == "<" ? angleDestination(s, j, hi, memo) : plainDestination(s, j, hi, memo)
    else {
        return nil
    }
    j = target.end
    let afterTarget = j
    while j < hi, isSpace(s[j]) { tick(); j += 1 }
    var title: Range<Int>?
    if j > afterTarget, j < hi, s[j] == "\"" || s[j] == "'" || s[j] == "(" {
        guard let titleEnd = titleEnd(s, j, hi, memo) else { return nil }
        title = (j + 1)..<(titleEnd - 1)
        j = titleEnd
        while j < hi, isSpace(s[j]) { tick(); j += 1 }
    }
    guard j < hi, s[j] == ")" else { return nil }
    return LinkDestination(target: target.range, title: title, end: j + 1)
}

/// `<destination>` starting at `open`: the range inside the brackets and the index after `>`.
func angleDestination(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo? = nil) -> (range: Range<Int>, end: Int)? {
    guard open < (memo?.angleFrom ?? Int.max) else { return nil }
    var j = open + 1
    while j < hi, s[j] != ">" {
        tick()
        if s[j] == "<" { return nil }
        j += s[j] == "\\" ? 2 : 1
    }
    guard j < hi else {
        // No `>` up to the end of the line: no later `<` has one either.
        if hi == s.count { memo?.angleFrom = open }
        return nil
    }
    return (open + 1..<j, j + 1)
}

typealias PlainDestination = (range: Range<Int>, end: Int)

/// A destination without brackets: no spaces, parentheses balanced or escaped.
func plainDestination(_ s: Scalars, _ start: Int, _ hi: Int, _ memo: LineMemo? = nil) -> PlainDestination? {
    if let index = memo?.linkIndex(s), hi == s.count {
        guard let end = index.plainDestinationEnd(s, start) else { return nil }
        return (start..<end, end)
    }
    var j = start
    var depth = 0
    // No space and no control character (a no-break space is part of the destination).
    while j < hi, s[j].value > 32, s[j].value != 127 {
        tick()
        if s[j] == "\\" {
            j += 2
            continue
        }
        if s[j] == "(" {
            depth += 1
        } else if s[j] == ")" {
            if depth == 0 { break }
            depth -= 1
        }
        j += 1
    }
    guard depth == 0 else { return nil }
    let end = min(j, hi)
    return (start..<end, end)
}

/// End (exclusive) of the title `"..."`, `'...'` or `(...)` starting at `open`.
func titleEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo? = nil) -> Int? {
    let close: Unicode.Scalar = s[open] == "(" ? ")" : s[open]
    if let index = memo?.linkIndex(s), hi == s.count {
        return index.next(s, close, from: open + 1).map { $0 + 1 }
    }
    var j = open + 1
    while j < hi, s[j] != close {
        tick()
        j += s[j] == "\\" ? 2 : 1
    }
    return j < hi ? j + 1 : nil
}

/// What one line has already been asked, so that a line of many openers that are never closed stays linear: when
/// the search for a terminator (`-->`, `?>`, `]]>`, `>`) found none, no later opener has one either, and the
/// brackets of the line are paired in one pass instead of one scan to the end of the line for each `[`.
final class LineMemo {
    /// The first position from which the search for the terminator has failed (up to the end of the line).
    var commentFrom = Int.max
    var instructionFrom = Int.max
    var cdataFrom = Int.max
    var declarationFrom = Int.max
    /// The first position from which no inline math closes.
    var mathFrom = Int.max
    var displayMathFrom = Int.max
    /// The first position from which no `<destination>` finds its `>` before the end of the line.
    var angleFrom = Int.max
    /// The end of the last run of scheme characters that has no `://` after it (a bare link cannot start in it).
    var schemeRunFailedUntil = 0
    private var linkScan: LinkScanIndex?

    /// The index of the line for destinations and titles; only a long line gets one (a short line is scanned
    /// directly, which is cheaper than building it).
    func linkIndex(_ s: Scalars) -> LinkScanIndex? {
        guard s.count > 256 else { return nil }
        if linkScan == nil { linkScan = LinkScanIndex(s) }
        return linkScan
    }
    /// The keys of the link labels that were looked up (see `InlineScanner.candidates`).
    private(set) var queried: [String] = []
    private var queriedSet: Set<String> = []

    func record(_ key: String) {
        if queriedSet.insert(key).inserted { queried.append(key) }
    }
    private var pairs: [Int32]?
    private var finders: [Unicode.Scalar: ForwardFind] = [:]

    /// The first `target` at or after `from`, or nil. The scans of a line move forward, so the last answer is kept:
    /// a later question from a position inside the same stretch costs nothing (a line of many `<a x='` finds
    /// that no `'` follows once, not once per tag).
    func next(_ target: Unicode.Scalar, in s: Scalars, from: Int) -> Int? {
        finders[target, default: ForwardFind()].find(target, in: s, from: from)
    }

    /// The first `}` at or after `from`.
    func nextBrace(_ s: Scalars, from: Int) -> Int? { next("}", in: s, from: from) }

    /// The `]` that closes the `[` at `open` (nested brackets, escapes, code spans and tags are skipped), or nil.
    /// A scan from the `[` is short for the lines of a note; when the scans of a line add up to more than a few
    /// passes over it (a line of many `[` that are never closed), all brackets are paired in one pass instead.
    func closingBracket(_ s: Scalars, _ open: Int, _ spans: CodeSpans) -> Int? {
        if let pairs {
            guard open < pairs.count, pairs[open] >= 0 else { return nil }
            return Int(pairs[open])
        }
        var steps = 0
        let close = scanForBracket(s, open, spans, &steps)
        scanned += steps
        if scanned > 4 * s.count + 64 { pairs = pairBrackets(s, spans) }
        return close
    }

    private var scanned = 0

    private func scanForBracket(_ s: Scalars, _ open: Int, _ spans: CodeSpans, _ steps: inout Int) -> Int? {
        var depth = 1
        var i = open + 1
        while i < s.count {
            tick()
            steps += 1
            switch s[i] {
            case "\\":
                i += 2
                continue
            case "`":
                i = spans.end(s, at: i, s.count) ?? i + runLength(s, i, s.count)
                continue
            case "<":
                let n = s.count
                if let end = htmlCommentEnd(s, i, n, self) ?? autolinkEnd(s, i, n) ?? htmlTagEnd(s, i, n, self) {
                    steps += end - i
                    i = end
                    continue
                }
            case "[": depth += 1
            case "]":
                depth -= 1
                if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return nil
    }

    private func pairBrackets(_ s: Scalars, _ spans: CodeSpans) -> [Int32] {
        var result = [Int32](repeating: -1, count: s.count)
        var stack: [Int] = []
        var i = 0
        while i < s.count {
            tick()
            switch s[i] {
            case "\\":
                i += 2
                continue
            case "`":
                i = spans.end(s, at: i, s.count) ?? i + runLength(s, i, s.count)
                continue
            case "<":
                // An autolink or a raw HTML tag binds tighter than a link: its brackets do not count.
                let n = s.count
                if let end = htmlCommentEnd(s, i, n, self) ?? autolinkEnd(s, i, n) ?? htmlTagEnd(s, i, n, self) {
                    i = end
                    continue
                }
            case "[": stack.append(i)
            case "]": if let open = stack.popLast() { result[open] = Int32(i) }
            default: break
            }
            i += 1
        }
        return result
    }
}

/// End (exclusive) of an inline `<!-- ... -->` starting at `open`, or nil.
func htmlCommentEnd(_ s: Scalars, _ open: Int, _ hi: Int, _ memo: LineMemo? = nil) -> Int? {
    let head: Scalars = ["<", "!", "-", "-"]
    guard open + 4 <= hi, open < (memo?.commentFrom ?? Int.max), Array(s[open..<(open + 4)]) == head else { return nil }
    var j = open + 4
    while j + 2 < hi {
        tick()
        if s[j] == "-", s[j + 1] == "-", s[j + 2] == ">" { return j + 3 }
        j += 1
    }
    if hi == s.count { memo?.commentFrom = open }
    return nil
}

/// The answer of the last search for one scalar: valid for every start between the start of that search and the
/// position it found (or, when it found nothing, for every start after it).
struct ForwardFind {
    private var scannedFrom = Int.max
    private var found: Int?

    mutating func find(_ target: Unicode.Scalar, in s: Scalars, from: Int) -> Int? {
        if from >= scannedFrom, found.map({ from <= $0 }) ?? true { return found }
        var i = from
        while i < s.count, s[i] != target {
            tick()
            i += 1
        }
        scannedFrom = from
        found = i < s.count ? i : nil
        return found
    }
}
