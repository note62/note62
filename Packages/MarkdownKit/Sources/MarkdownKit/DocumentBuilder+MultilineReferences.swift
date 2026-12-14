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
        // Line breaks before each position, so whether a text spans lines costs nothing however long it is.
        var breaks = [0]
        breaks.reserveCapacity(units.count + 1)
        for u in units { breaks.append(breaks[breaks.count - 1] + (u == 10 || u == 13 ? 1 : 0)) }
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
                    if let use = multilineUse(units, text, breaks: breaks) { uses.append(use) }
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
        _ units: [UInt16], _ text: ReferenceText, breaks: [Int]
    ) -> MultilineReferenceUse? {
        func spansLines(_ range: Range<Int>) -> Bool { breaks[range.upperBound] > breaks[range.lowerBound] }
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
        let decoded = DecodedLine(units[range])
        let key = LinkReferences.key(decoded.scalars[...])
        return MultilineReferenceUse(key: key, isImage: text.isImage, claimed: claimed)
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
