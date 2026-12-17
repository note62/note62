import Foundation

/// A light scanner of the formula of KaTeX inside `$…$` and `$$…$$` (docs/03). Per line and without state, so an
/// edit never changes more than its line. It is not a parser: what it does not know keeps the color of the
/// math token of Markdown. The tokens use the kinds of the diagram sources: a command is a keyword, a brace, `^`,
/// `_` and `&` are operators.
public enum MathLineScanner {
    /// The tokens of the part of a line `units`, which starts at `base` in the note. The `$` signs that open the
    /// formula are skipped; the ones that close it stay with the color of the math token.
    public static func scan(_ units: [UInt16], base: Int = 0) -> [DiagramToken] {
        var tokens: [DiagramToken] = []
        var index = 0
        while index < units.count, units[index] == Self.dollar { index += 1 }
        while index < units.count {
            let unit = units[index]
            switch unit {
            case Self.backslash:
                var end = index + 1
                if end < units.count, isLetter(units[end]) {
                    while end < units.count, isLetter(units[end]) { end += 1 }
                } else if end < units.count, units[end] != 0x0A, units[end] != 0x0D {
                    end += 1
                }
                tokens.append(DiagramToken(kind: .keyword, range: (base + index)..<(base + end)))
                index = end
            case Self.percent:
                var end = units.count
                while end > index + 1, units[end - 1] == 0x0A || units[end - 1] == 0x0D { end -= 1 }
                // A `$` that closes the formula is not part of the comment.
                while end > index + 1, units[end - 1] == Self.dollar { end -= 1 }
                tokens.append(DiagramToken(kind: .comment, range: (base + index)..<(base + end)))
                index = units.count
            case Self.openBrace, Self.closeBrace, Self.caret, Self.underscore, Self.ampersand:
                tokens.append(DiagramToken(kind: .operator, range: (base + index)..<(base + index + 1)))
                index += 1
            case _ where isDigit(unit):
                var end = index + 1
                while end < units.count, isDigit(units[end]) { end += 1 }
                if end + 1 < units.count, units[end] == Self.dot, isDigit(units[end + 1]) {
                    end += 1
                    while end < units.count, isDigit(units[end]) { end += 1 }
                }
                tokens.append(DiagramToken(kind: .number, range: (base + index)..<(base + end)))
                index = end
            default:
                index += 1
            }
        }
        return tokens
    }

    private static let dollar: UInt16 = 0x24
    private static let backslash: UInt16 = 0x5C
    private static let percent: UInt16 = 0x25
    private static let openBrace: UInt16 = 0x7B
    private static let closeBrace: UInt16 = 0x7D
    private static let caret: UInt16 = 0x5E
    private static let underscore: UInt16 = 0x5F
    private static let ampersand: UInt16 = 0x26
    private static let dot: UInt16 = 0x2E

    private static func isLetter(_ unit: UInt16) -> Bool {
        (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
    }

    private static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }
}
