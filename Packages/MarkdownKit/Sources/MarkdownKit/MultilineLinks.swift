// Index arithmetic over unit arrays reads best with short names.
// swiftlint:disable identifier_name

import Foundation

/// The destination of an inline link or image whose parentheses span lines, `![photo](` / `attachments/photo.png` /
/// `)`, which the renderer shows and the line-based tokenizer does not report.
public struct MultilineDestination: Sendable, Hashable {
    /// The path as the model reports it for a link on one line: unescaped, percent-decoded, without `#fragment`.
    public var target: String
    /// UTF-16 range of the destination as written (with the fragment, without the `<` `>` around it).
    public var range: Range<Int>
}

extension MarkdownDocument {
    /// The destinations of the inline links and images that have a line break between `](` and `)`, read as the
    /// renderer reads them (CommonMark): white space with at most one line break at a time (a blank line ends the
    /// paragraph, so what follows is no link), a destination plain or in `<...>`, an optional title on the same
    /// or the next line. Links on one line are in `links`, not here. What lies in fenced code or in a comment is
    /// left out; an indented block is not recognised, so a link in it is listed (it errs on the side of
    /// protecting, never of missing one).
    public var multilineDestinations: [MultilineDestination] {
        let units = Array(text.utf16)
        guard units.contains(10) || units.contains(13) else { return [] }
        // Sorted and disjoint, so a position is looked up by moving along them once.
        let hidden = (codeBlocks.map(\.location.range) + comments.map(\.location.range)).sorted {
            $0.lowerBound < $1.lowerBound
        }
        let scan = MultilineScan(units)
        var result: [MultilineDestination] = []
        var next = 0
        for i in 0..<max(units.count - 1, 0) where units[i] == 0x5D && units[i + 1] == 0x28 {
            while next < hidden.count, hidden[next].upperBound <= i { next += 1 }
            if next < hidden.count, hidden[next].lowerBound <= i { continue }
            if let found = scan.destination(openingAt: i + 2) {
                result.append(MultilineDestination(target: found.target, range: found.range))
            }
        }
        return result
    }
}

/// Reads the body of an inline link (`(` already passed) over UTF-16 units. Everything it asks about the text is
/// answered from tables built once in linear time, so a text full of `](` that never close is not scanned again
/// for each of them.
struct MultilineScan {
    private let units: [UInt16]
    private let scalars: Scalars
    private let index: LinkScanIndex
    /// First line break at or after `p` that is followed by a blank line, or `-1`.
    private var blankAfter: [Int32]
    /// First line break or unescaped `<` at or after `p` (what ends a `<destination>` early), or `n`.
    private var angleStop: [Int32]

    init(_ units: [UInt16]) {
        self.units = units
        let n = units.count
        // One scalar per UTF-16 unit, so that an index is an offset; half of a surrogate pair is never structural.
        scalars = units.map { Unicode.Scalar($0) ?? "\u{FFFD}" }
        index = LinkScanIndex(scalars)
        blankAfter = [Int32](repeating: -1, count: n + 1)
        angleStop = [Int32](repeating: Int32(n), count: n + 1)
        var escaped = [Bool](repeating: false, count: n + 1)
        var p = 0
        while p < n {
            if units[p] == 0x5C { escaped[p + 1] = true; p += 2 } else { p += 1 }
        }
        for p in stride(from: n - 1, through: 0, by: -1) {
            blankAfter[p] = blankAfter[p + 1]
            let u = units[p]
            if Self.isBreak(u), !(u == 13 && p + 1 < n && units[p + 1] == 10) {
                var q = p + 1
                while q < n, Self.isSpace(units[q]) || units[q] == 0x3E { q += 1 }
                if q >= n || Self.isBreak(units[q]) { blankAfter[p] = Int32(p) }
            }
            angleStop[p] = Self.isBreak(u) || (u == 0x3C && !escaped[p]) ? Int32(p) : angleStop[p + 1]
        }
        tick(4 * n)
    }

    private static func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 }
    private static func isBreak(_ u: UInt16) -> Bool { u == 10 || u == 13 }

    /// Skips spaces, tabs and line breaks; the markers of a quote (`>`) at the start of a line count as white
    /// space. Returns nil when a blank line is crossed (the paragraph ends there). `crossed` is set when a line
    /// break was passed.
    private func skipWhite(_ from: Int, crossed: inout Bool) -> Int? {
        var p = from
        while p < units.count {
            tick()
            if Self.isSpace(units[p]) {
                p += 1
            } else if Self.isBreak(units[p]) {
                crossed = true
                if units[p] == 13, p + 1 < units.count, units[p + 1] == 10 { p += 1 }
                p += 1
                var q = p
                while q < units.count, Self.isSpace(units[q]) || units[q] == 0x3E { q += 1 }
                if q >= units.count || Self.isBreak(units[q]) { return nil }
                p = q
            } else {
                break
            }
        }
        return p
    }

    func destination(openingAt start: Int) -> (target: String, range: Range<Int>)? {
        var crossed = false
        guard let first = skipWhite(start, crossed: &crossed), first < units.count else { return nil }
        let range: Range<Int>
        let afterDestination: Int
        if units[first] == 0x3C {
            guard let close = index.next(scalars, ">", from: first + 1), Int(angleStop[first + 1]) >= close else {
                return nil
            }
            range = (first + 1)..<close
            afterDestination = close + 1
        } else {
            guard let end = index.plainDestinationEnd(scalars, first), end > first else { return nil }
            range = first..<end
            afterDestination = end
        }
        guard let following = skipWhite(afterDestination, crossed: &crossed), following < units.count else {
            return nil
        }
        if units[following] != 0x29 {
            // A title needs white space before it.
            guard following > afterDestination, let end = titleEnd(from: following),
                let beyond = skipWhite(end, crossed: &crossed), beyond < units.count, units[beyond] == 0x29
            else { return nil }
            crossed = crossed || units[following..<end].contains(where: Self.isBreak)
        }
        guard crossed, !range.isEmpty else { return nil }
        let raw = LinkParsing.unescape(Array(String(decoding: units[range], as: UTF16.self).unicodeScalars)[...])
        guard !LinkParsing.isExternal(raw) else { return nil }
        return (LinkParsing.split(destination: raw).path, range)
    }

    /// The position after the title that starts at `start` (`"..."`, `'...'`, `(...)`), nil when it is not closed
    /// before a blank line.
    private func titleEnd(from start: Int) -> Int? {
        let close: Unicode.Scalar
        switch units[start] {
        case 0x22: close = "\""
        case 0x27: close = "'"
        case 0x28: close = ")"
        default: return nil
        }
        guard let end = index.next(scalars, close, from: start + 1) else { return nil }
        if close == ")", let open = index.next(scalars, "(", from: start + 1), open < end { return nil }
        let blank = blankAfter[start]
        if blank >= 0, Int(blank) < end { return nil }
        return end + 1
    }
}

// swiftlint:enable identifier_name
