import Foundation

extension MarkdownTokenizer {
    /// The tokens of a line as the scanner found them (in scalars of the line) in UTF-16 offsets from the start of
    /// the line, ordered by start, outer before inner; equal ranges keep the order they were found in.
    static func lineTokens(_ raw: [RawToken], decoded: DecodedLine, lineLength: Int) -> [Token] {
        let count = decoded.scalars.count
        var tokens: [Token] = []
        tokens.reserveCapacity(raw.count)
        var inOrder = true
        for token in raw {
            let lo = decoded.offsets[min(max(token.lo, 0), count)]
            let hi = token.hi == toLineEnd ? lineLength : decoded.offsets[min(token.hi, count)]
            guard hi > lo else { continue }
            if let last = tokens.last {
                // Most lines come out in order already: the sort is the exception.
                let after = last.range.lowerBound < lo || (last.range.lowerBound == lo && last.range.upperBound >= hi)
                if !after { inOrder = false }
            }
            tokens.append(Token(kind: token.kind, range: lo..<hi))
        }
        guard !inOrder else { return tokens }
        return tokens.enumerated().sorted {
            let (a, b) = ($0.element.range, $1.element.range)
            if a.lowerBound != b.lowerBound { return a.lowerBound < b.lowerBound }
            if a.upperBound != b.upperBound { return a.upperBound > b.upperBound }
            return $0.offset < $1.offset
        }.map(\.element)
    }
}
