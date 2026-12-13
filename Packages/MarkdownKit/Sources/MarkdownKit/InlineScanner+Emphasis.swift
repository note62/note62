// Index arithmetic over scalar arrays reads best with short names.
// swiftlint:disable identifier_name

import Foundation

extension InlineScanner {
    // MARK: Emphasis

    func delimiter(_ c: Unicode.Scalar, at i: Int, count n: Int, lo: Int, hi: Int) -> Delimiter {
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
    mutating func processEmphasis(_ d: inout [Delimiter]) {
        // A pair needs an opener and a closer: most lines have fewer than two delimiters.
        guard d.count >= 2 else { return }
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

    func canPair(_ o: Delimiter, _ c: Delimiter) -> Bool {
        guard o.char == c.char, o.canOpen, o.remaining > 0 else { return false }
        if o.char == "~" || o.char == "=" { return true }
        // "Rule of three": a delimiter that can both open and close only matches when the lengths allow it.
        let eitherBoth = o.canClose || c.canOpen
        let sumMultipleOfThree = (o.original + c.original) % 3 == 0
        let bothMultiplesOfThree = o.original % 3 == 0 && c.original % 3 == 0
        return !(eitherBoth && sumMultipleOfThree && !bothMultiplesOfThree)
    }
}

// swiftlint:enable identifier_name
