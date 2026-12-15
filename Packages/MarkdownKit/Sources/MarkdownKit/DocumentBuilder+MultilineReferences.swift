// Index arithmetic over unit arrays reads best with short names.
// swiftlint:disable identifier_name

import Foundation

/// The reference links whose label spans lines (`![multi` / `line][pic]`, `![multi` / `line][]`, `![multi` /
/// `line]`). The line tokenizer reports none of them, so the definitions they use would look unused by images.
/// One use of a label by a reference whose label spans lines.
struct MultilineReferenceUse {
    var key: String
    var isImage: Bool
    /// The `[label]` after the text of the reference, which the line tokenizer reads as a reference of its own.
    var claimed: Range<Int>?
}

extension DocumentBuilder {
    func multilineReferenceUses() -> [MultilineReferenceUse] { Self.multilineReferenceUses(in: units) }

    /// The labels (as `LinkReferences.key` reads them) used by a reference whose label has a line break, and whether
    /// the use is an image. Like `inlineDestinations` it is a superset: the opener of a label is found with a stack
    /// of `[`, a blank line ends the paragraph, code and comments are not looked at. A label is read only as
    /// `LinkReferences.labelEnd` reads one (at most 999 characters, no unescaped bracket inside), so nested brackets
    /// make no label each and the work stays linear. The text before an explicit `[label]` is no label: it may hold
    /// brackets and be of any length (`![multi [nested]` / `line][pic]`).
    static func multilineReferenceUses(in units: [UInt16]) -> [MultilineReferenceUse] {
        guard units.contains(10) || units.contains(13) else { return [] }
        let scan = MultilineScan(units)
        let lines = LineTable(units)
        var uses: [MultilineReferenceUse] = []
        var openers: [Int] = []
        var lastBracket = -1  // the last unescaped bracket seen
        var i = 0
        while i < units.count {
            let u = units[i]
            if u == 0x5C {
                i += 2
                continue
            }
            if scan.endsParagraph(at: i) { openers.removeAll() }
            if u == 0x5B {
                openers.append(i)
                lastBracket = i
            } else if u == 0x5D {
                let open = openers.popLast()
                // The label after a text (`][pi` / `c]`) belongs to the use before it, not to a link of its own.
                let isClaimed = open != nil && uses.last?.claimed?.lowerBound == open
                if let open, !isClaimed {
                    let text = ReferenceText(
                        range: (open + 1)..<i, isImage: open > 0 && units[open - 1] == 0x21,
                        isLabel: lastBracket == open && i - open <= 1000)
                    if let use = multilineUse(units, text, lines: lines) { uses.append(use) }
                }
                lastBracket = i
            }
            i += 1
        }
        return uses
    }

    /// The use of the label `label` closed at its end, `nil` when it is not a reference (an inline link, a
    /// definition) or has no line break in the text nor in the label after it (`![image][pi` / `c]`).
    private static func multilineUse(
        _ units: [UInt16], _ text: ReferenceText, lines: LineTable
    ) -> MultilineReferenceUse? {
        func spansLines(_ range: Range<Int>) -> Bool {
            lines.breaks[range.upperBound] > lines.breaks[range.lowerBound]
        }
        let label = text.range
        let end = label.upperBound + 1
        var range = label
        var claimed: Range<Int>?
        if end < units.count, units[end] == 0x28 || units[end] == 0x3A { return nil }
        if end < units.count, units[end] == 0x5B {
            // `[text][label]`, or `[text][]` (the text is the label): the second label is as short as any label.
            guard let close = labelClose(units, after: end) else { return nil }
            if close > end + 1 { range = (end + 1)..<close } else if !text.isLabel { return nil }
            claimed = end..<(close + 1)
        } else if !text.isLabel {
            return nil
        }
        guard spansLines(label) || spansLines(range) else { return nil }
        let decoded = DecodedLine(lines.withoutQuoteMarkers(units, range))
        let key = LinkReferences.key(decoded.scalars[...])
        return MultilineReferenceUse(key: key, isImage: text.isImage, claimed: claimed)
    }
}

/// The line breaks of a text, so that whether a range spans lines and where its line starts cost nothing however
/// long the text is.
struct LineTable {
    /// The number of line breaks before each position (`\r\n` counts twice).
    let breaks: [Int]
    /// The start of the line after each line break, by the count of breaks before it (the text starts the first).
    let starts: [Int]

    init(_ units: [UInt16]) {
        var breaks = [0]
        var starts = [0]
        breaks.reserveCapacity(units.count + 1)
        for (index, u) in units.enumerated() {
            let isBreak = u == 10 || u == 13
            breaks.append(breaks[breaks.count - 1] + (isBreak ? 1 : 0))
            if isBreak { starts.append(index + 1) }
        }
        self.breaks = breaks
        self.starts = starts
    }

    /// `units[range]` as the renderer reads a label in a block quote: a line break takes the markers of the quote
    /// with it (as many `>` as the line of the label starts with), so `> ![image][pi` / `> c]` is the label `pi c`.
    func withoutQuoteMarkers(_ units: [UInt16], _ range: Range<Int>) -> ArraySlice<UInt16> {
        let lineStart = starts[breaks[range.lowerBound]]
        let depth = Self.quoteMarkers(units, from: lineStart, end: range.lowerBound, listMarkers: true).count
        guard depth > 0, breaks[range.upperBound] > breaks[range.lowerBound] else { return units[range] }
        var result: [UInt16] = []
        var i = range.lowerBound
        while i < range.upperBound {
            let u = units[i]
            result.append(u)
            i += 1
            guard u == 10 || u == 13 else { continue }
            if u == 13, i < range.upperBound, units[i] == 10 {
                result.append(10)
                i += 1
            }
            i = Self.quoteMarkers(units, from: i, end: range.upperBound, limit: depth).end
        }
        return result[...]
    }

    /// The `>` markers of a block quote at `start` (each after optional white space, with one space after it), at
    /// most `limit`: where they end and how many there are. With `listMarkers`, the markers of list items around or
    /// inside the quotes (`- > `, `1. > `) are passed over: the first line of an item carries them, its later lines
    /// only the indent, which the white space before a `>` takes.
    static func quoteMarkers(
        _ units: [UInt16], from start: Int, end: Int, limit: Int = Int.max, listMarkers: Bool = false
    ) -> (end: Int, count: Int) {
        var i = start
        var count = 0
        var afterMarker = start
        while count < limit {
            while i < end, units[i] == 0x20 || units[i] == 0x09 { i += 1 }
            if listMarkers, let next = listMarkerEnd(units, at: i, end: end) {
                i = next
                continue
            }
            guard i < end, units[i] == 0x3E else { break }
            i += 1
            if i < end, units[i] == 0x20 { i += 1 }
            count += 1
            afterMarker = i
        }
        return (afterMarker, count)
    }

    /// The end of a list marker (`-`, `+`, `*`, or one to nine digits and `.` or `)`) at `i` with the white space
    /// after it, or nil when there is none.
    private static func listMarkerEnd(_ units: [UInt16], at i: Int, end: Int) -> Int? {
        var j = i
        if j < end, units[j] == 0x2D || units[j] == 0x2B || units[j] == 0x2A {
            j += 1
        } else {
            while j < end, j - i < 9, (0x30...0x39).contains(units[j]) { j += 1 }
            guard j > i, j < end, units[j] == 0x2E || units[j] == 0x29 else { return nil }
            j += 1
        }
        guard j < end, units[j] == 0x20 || units[j] == 0x09 else { return nil }
        return j + 1
    }
}

/// The `]` that closes the label opened at `open` as `LinkReferences.labelEnd` finds it: escaped brackets are
/// text, an unescaped `[` ends the search, and the label is at most 999 characters.
private func labelClose(_ units: [UInt16], after open: Int) -> Int? {
    let end = min(units.count, open + 1001)
    var i = open + 1
    while i < end {
        switch units[i] {
        case 0x5C: i += 2
        case 0x5B: return nil
        case 0x5D: return i
        default: i += 1
        }
    }
    return nil
}

/// The bracketed text of a reference: whether it follows `!` and whether it can be a label itself.
private struct ReferenceText {
    var range: Range<Int>
    var isImage: Bool
    var isLabel: Bool
}

// swiftlint:enable identifier_name
