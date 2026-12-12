import Foundation

/// Builds the snippet of a hit in a very long note without SQLite's `snippet()`.
///
/// `snippet()` looks at every token of the column and tries every window around every match; on a note of 1 MB with a
/// query that matches thousands of words (one letter as the prefix of the last word) it takes seconds. This builder
/// stops at the first match: it tokenizes like the index does (letters and digits, case and diacritics do not matter),
/// takes a window of `windowTokens` words around it and marks every match inside the window. The result has the same
/// shape as SQLite's (`char(2)` ... `char(3)` around the matches, `…` where the text was cut), so that it goes through
/// `FTSQuery.snippet` like the other one. It decides only what is shown; which notes are found is up to FTS5.
struct SnippetBuilder {
    /// The tokens of the terms of the query, folded.
    private let sequences: [[String]]
    /// Whether the last token of the last term only has to be a prefix.
    private let prefixLast: Bool
    private let lastSequence: Int
    /// Which ASCII letters (lowercased) a token may start with; a token that starts with another ASCII character is
    /// skipped without making a `String` of it.
    private let startsWith: [Bool]

    static let windowTokens = 16
    /// How many words before the first match are shown.
    static let leadTokens = 5

    init?(query: String, prefixLast: Bool) {
        let terms = FTSQuery.terms(query)
        var sequences: [[String]] = []
        var cache: [String: String] = [:]
        for term in terms {
            var tokens: [String] = []
            var scanner = Scanner(term.text)
            while let range = scanner.next() { tokens.append(Self.fold(scanner.string(range), cache: &cache)) }
            if !tokens.isEmpty { sequences.append(tokens) }
        }
        guard !sequences.isEmpty else { return nil }
        self.sequences = sequences
        // Only an unquoted last term is a prefix (see `FTSQuery.match`).
        self.prefixLast = prefixLast && terms.last.map { !$0.phrase } == true
        self.lastSequence = sequences.count - 1
        var starts = [Bool](repeating: false, count: 128)
        for sequence in sequences {
            if let first = sequence[0].unicodeScalars.first, first.isASCII { starts[Int(first.value)] = true }
        }
        self.startsWith = starts
    }

    /// The marked snippet of `text`, or nil when no term is in it.
    func snippet(in text: String) -> String? {
        var scanner = Scanner(text)
        var cache: [String: String] = [:]
        // The starts of the last tokens, to show a few words before the first match.
        var lead: [String.Index] = []
        var cut = false
        while let range = scanner.next() {
            if matchLength(at: range, in: &scanner, cache: &cache) != nil {
                // The start of the text itself is not a cut.
                let start = cut ? (lead.first ?? range.lowerBound) : scanner.scalars.startIndex
                return window(from: start, scanner: &scanner, cache: &cache)
            }
            lead.append(range.lowerBound)
            if lead.count > Self.leadTokens {
                lead.removeFirst()
                cut = true
            }
        }
        return nil
    }

    /// The text after the first words, without marks, for a note where only the title matched.
    static func opening(of text: String) -> String {
        var scanner = Scanner(text)
        var end = scanner.scalars.startIndex
        var count = 0
        while count < windowTokens, let range = scanner.next() {
            end = range.upperBound
            count += 1
        }
        let more = scanner.next() != nil
        return String(scanner.scalars[scanner.scalars.startIndex..<end]) + (more ? "…" : "")
    }

    // MARK: Matching

    /// The end of the match of a term that starts with the token `first`, or nil. Reads on from `scanner`'s state,
    /// which is put back.
    private func matchLength(
        at first: Range<String.Index>, in scanner: inout Scanner, cache: inout [String: String]
    ) -> String.Index? {
        let head = scanner.scalars[first.lowerBound]
        if head.isASCII, !startsWith[Int(head.value | (head.value >= 0x41 && head.value <= 0x5A ? 0x20 : 0))] {
            return nil
        }
        let token = Self.fold(scanner.string(first), cache: &cache)
        for (index, sequence) in sequences.enumerated() {
            let isLastTerm = index == lastSequence
            func accepts(_ text: String, _ expected: String, last: Bool) -> Bool {
                last && isLastTerm && prefixLast ? text.hasPrefix(expected) : text == expected
            }
            if sequence.count == 1 {
                if accepts(token, sequence[0], last: true) { return first.upperBound }
                continue
            }
            guard accepts(token, sequence[0], last: false) else { continue }
            var probe = scanner
            probe.position = first.upperBound
            var end = first.upperBound
            var matched = true
            for position in 1..<sequence.count {
                guard let range = probe.next() else {
                    matched = false
                    break
                }
                let text = Self.fold(probe.string(range), cache: &cache)
                guard accepts(text, sequence[position], last: position == sequence.count - 1) else {
                    matched = false
                    break
                }
                end = range.upperBound
            }
            if matched { return end }
        }
        return nil
    }

    private func window(
        from start: String.Index, scanner: inout Scanner, cache: inout [String: String]
    ) -> String {
        var out = start > scanner.scalars.startIndex ? "…" : ""
        var cursor = start
        var tokens = 0
        var end = start
        scanner.position = start
        while tokens < Self.windowTokens, let range = scanner.next() {
            tokens += 1
            end = max(end, range.upperBound)
            if let matchEnd = matchLength(at: range, in: &scanner, cache: &cache) {
                out += scanner.slice(cursor..<range.lowerBound) + "\u{2}"
                out += scanner.slice(range.lowerBound..<matchEnd) + "\u{3}"
                cursor = matchEnd
                // A phrase may reach beyond the window; the window grows to hold all of it.
                end = max(end, matchEnd)
                // The words of the phrase are part of this highlight, the next match starts after it.
                scanner.position = matchEnd
            }
        }
        out += scanner.slice(cursor..<end)
        scanner.position = end
        if scanner.next() != nil { out += "…" }
        return out
    }

    // MARK: Tokens

    /// Case and diacritics folded like `unicode61 remove_diacritics 2`: letters are lowercased and the accents are
    /// taken off Latin letters only (`ů` is `u`, `İ` is `i`), those of other scripts stay (`й` is not `и`), and `ß` is
    /// not `ss`. ASCII, the most of any text, is done by hand; the other words are folded once each (the cache),
    /// because a text repeats its words. SQLite limits the accents it removes to its own table of Latin ranges;
    /// letters outside it that the system decomposes (rare) can be marked here when FTS5 did not match them.
    private static func fold(_ token: String, cache: inout [String: String]) -> String {
        if token.utf8.allSatisfy({ $0 < 0x80 }) { return token.lowercased() }
        if let known = cache[token] { return known }
        var folded = String.UnicodeScalarView()
        var latinBase = false
        for scalar in token.decomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark, latinBase { continue }
            latinBase = isLatin(scalar) || (latinBase && scalar.properties.generalCategory == .nonspacingMark)
            folded.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
        }
        let result = String(folded)
        cache[token] = result
        return result
    }

    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: return true
        default: return false
        }
    }

    /// Walks over the words of a text: runs of letters, digits and the marks that belong to them.
    struct Scanner {
        let scalars: String.UnicodeScalarView
        var position: String.Index

        init(_ text: String) {
            scalars = text.unicodeScalars
            position = scalars.startIndex
        }

        private static func isTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.isASCII {
                switch scalar.value {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
                default: return false
                }
            }
            let properties = scalar.properties
            if properties.isAlphabetic || properties.numericType != nil { return true }
            switch properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark, .privateUse: return true
            default: return false
            }
        }

        /// The next word as a range of the text.
        mutating func next() -> Range<String.Index>? {
            while position < scalars.endIndex, !Self.isTokenScalar(scalars[position]) {
                position = scalars.index(after: position)
            }
            guard position < scalars.endIndex else { return nil }
            let start = position
            while position < scalars.endIndex, Self.isTokenScalar(scalars[position]) {
                position = scalars.index(after: position)
            }
            return start..<position
        }

        func slice(_ range: Range<String.Index>) -> String { String(scalars[range]) }
        func string(_ range: Range<String.Index>) -> String { slice(range) }
    }
}
