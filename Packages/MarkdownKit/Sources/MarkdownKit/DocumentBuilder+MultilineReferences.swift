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
    /// make no label each and the work stays linear.
    static func multilineReferenceUses(in units: [UInt16]) -> [MultilineReferenceUse] {
        guard units.contains(10) || units.contains(13) else { return [] }
        let scan = MultilineScan(units)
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
                if let open, lastBracket == open, i - open <= 1000, !isClaimed {
                    let isImage = open > 0 && units[open - 1] == 0x21
                    if let use = multilineUse(units, label: (open + 1)..<i, isImage: isImage) { uses.append(use) }
                }
                lastBracket = i
            }
            i += 1
        }
        return uses
    }

    /// The use of the label `label` closed at its end, `nil` when it is not a reference (an inline link, a
    /// definition) or has no line break in the text nor in the label after it (`![image][pi` / `c]`).
    private static func multilineUse(_ units: [UInt16], label: Range<Int>, isImage: Bool) -> MultilineReferenceUse? {
        func spansLines(_ range: Range<Int>) -> Bool { units[range].contains(where: { $0 == 10 || $0 == 13 }) }
        let end = label.upperBound + 1
        var range = label
        var claimed: Range<Int>?
        if end < units.count, units[end] == 0x28 || units[end] == 0x3A { return nil }
        if end < units.count, units[end] == 0x5B {
            // `[text][label]`, or `[text][]` (the text is the label): the second label is as short as any label.
            let window = units[(end + 1)..<min(units.count, end + 1001)]
            guard let close = window.firstIndex(where: { $0 == 0x5D || $0 == 0x5B }), units[close] == 0x5D
            else { return nil }
            if close > end + 1 { range = (end + 1)..<close }
            claimed = end..<(close + 1)
        }
        guard spansLines(label) || spansLines(range) else { return nil }
        let decoded = DecodedLine(units[range])
        return MultilineReferenceUse(key: LinkReferences.key(decoded.scalars[...]), isImage: isImage, claimed: claimed)
    }
}

// swiftlint:enable identifier_name
