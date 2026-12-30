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
    /// The same for the characters of `UnspacedText`.
    private let unspacedStarts: Set<Unicode.Scalar>

    /// How many words an excerpt has. In a text without spaces every character is a word (`UnspacedText`), so a query
    /// with such characters gets a longer one (at most 64, the limit of `snippet()`).
    static func windowTokens(for query: String) -> Int { UnspacedText.contains(query) ? 40 : 16 }
    private let windowTokens: Int
    /// How many words before the first match are shown.
    private let leadTokens: Int

    init?(query: String, prefixLast: Bool) {
        let terms = FTSQuery.terms(query)
        var sequences: [[String]] = []
        var cache: [String: String] = [:]
        for term in terms {
            var tokens: [String] = []
            var scanner = Scanner(term.text)
            while let range = scanner.next() {
                let folded = Self.fold(scanner.string(range), cache: &cache)
                if !folded.isEmpty { tokens.append(folded) }
            }
            if !tokens.isEmpty { sequences.append(tokens) }
        }
        guard !sequences.isEmpty else { return nil }
        self.sequences = sequences
        // Only an unquoted last term is a prefix (see `FTSQuery.match`).
        self.prefixLast = prefixLast && terms.last.map { !$0.phrase } == true
        self.lastSequence = sequences.count - 1
        var starts = [Bool](repeating: false, count: 128)
        var unspaced: Set<Unicode.Scalar> = []
        for sequence in sequences {
            guard let first = sequence[0].unicodeScalars.first else { continue }
            if first.isASCII { starts[Int(first.value)] = true }
            if UnspacedText.isUnspaced(first) { unspaced.insert(first) }
        }
        self.startsWith = starts
        self.unspacedStarts = unspaced
        self.windowTokens = Self.windowTokens(for: query)
        self.leadTokens = windowTokens / 3
    }

    /// The marked snippet of `text`, or nil when no term is in it.
    func snippet(in text: String) -> String? {
        sequences.count > 1 ? bestSnippet(in: text) : firstMatchSnippet(in: text)
    }

    /// How many tokens are read to find a window with more terms before the first match is taken as it is.
    static let searchTokens = 10_000

    /// With several terms, the window of `windowTokens` words that holds the most of them (the first such window),
    /// like `snippet()` of SQLite looks for. The reading stops at the first window with all terms, or, once
    /// `searchTokens` words were read, at the first match found by then.
    private func bestSnippet(in text: String) -> String? {
        var scanner = Scanner(text)
        var cache: [String: String] = [:]
        var starts: [String.Index] = []
        var matches: [(token: Int, term: Int)] = []
        // The matches inside the last `windowTokens` words, counted by term; the work is proportional to the
        // number of matches, not to its square.
        var counts = [Int](repeating: 0, count: sequences.count)
        var distinct = 0
        var oldest = 0
        scan: while let range = scanner.next() {
            let number = starts.count
            starts.append(range.lowerBound)
            // Every term that matches at this word counts, so that a word term does not hide a phrase starting there.
            let found = matchAll(at: range, in: &scanner, cache: &cache)
            if !found.isEmpty {
                for match in found {
                    matches.append((number, match.term))
                    if counts[match.term] == 0 { distinct += 1 }
                    counts[match.term] += 1
                }
                while matches[oldest].token <= number - windowTokens {
                    counts[matches[oldest].term] -= 1
                    if counts[matches[oldest].term] == 0 { distinct -= 1 }
                    oldest += 1
                }
                if distinct == sequences.count { break scan }
            }
            if number >= Self.searchTokens, !matches.isEmpty { break scan }
        }
        guard !matches.isEmpty else { return nil }
        let (first, last) = bestWindow(of: matches)
        let lead = max(0, min(leadTokens, windowTokens - (last - first + 1)))
        let startToken = max(0, first - lead)
        let start = startToken == 0 ? scanner.scalars.startIndex : starts[startToken]
        return window(from: start, scanner: &scanner, cache: &cache)
    }

    /// The first window (starting at a match) with the most terms, by two pointers over the matches: the numbers of
    /// the first and of the last word of the matches inside it.
    private func bestWindow(of matches: [(token: Int, term: Int)]) -> (first: Int, last: Int) {
        var best = 0
        var bestCount = 0
        var counts = [Int](repeating: 0, count: sequences.count)
        var distinct = 0
        var end = 0
        for (index, match) in matches.enumerated() {
            while end < matches.count, matches[end].token < match.token + windowTokens {
                if counts[matches[end].term] == 0 { distinct += 1 }
                counts[matches[end].term] += 1
                end += 1
            }
            if distinct > bestCount {
                best = index
                bestCount = distinct
                if bestCount == sequences.count { break }
            }
            counts[match.term] -= 1
            if counts[match.term] == 0 { distinct -= 1 }
        }
        let first = matches[best].token
        var last = first
        for other in matches[best...] {
            if other.token >= first + windowTokens { break }
            last = other.token
        }
        return (first, last)
    }

    private func firstMatchSnippet(in text: String) -> String? {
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
            if lead.count > leadTokens {
                lead.removeFirst()
                cut = true
            }
        }
        return nil
    }

    /// The text after the first words, without marks, for a note where only the title matched.
    func opening(of text: String) -> String {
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

    /// A match of a term: where it ends, which term it is and how many words it spans.
    private struct Match {
        let end: String.Index
        let term: Int
        let words: Int
    }

    /// The longest match of a term that starts with the token `first`, or nil.
    private func matchLength(
        at first: Range<String.Index>, in scanner: inout Scanner, cache: inout [String: String]
    ) -> Match? {
        var best: Match?
        for match in matchAll(at: first, in: &scanner, cache: &cache) where best == nil || match.end > best!.end {
            best = match
        }
        return best
    }

    /// The matches of all terms that start with the token `first`: the end of each, the term and the words it spans.
    /// Reads on from `scanner`'s state, which is put back.
    private func matchAll(
        at first: Range<String.Index>, in scanner: inout Scanner, cache: inout [String: String]
    ) -> [Match] {
        let head = scanner.scalars[first.lowerBound]
        if head.isASCII, !startsWith[Int(head.value | (head.value >= 0x41 && head.value <= 0x5A ? 0x20 : 0))] {
            return []
        }
        if UnspacedText.isUnspaced(head), !unspacedStarts.contains(head) { return [] }
        var found: [Match] = []
        let token = Self.fold(scanner.string(first), cache: &cache)
        for (index, sequence) in sequences.enumerated() {
            let isLastTerm = index == lastSequence
            func accepts(_ text: String, _ expected: String, last: Bool) -> Bool {
                // By scalars: `String` compares characters, and a mark must not join a letter here.
                last && isLastTerm && prefixLast
                    ? text.unicodeScalars.starts(with: expected.unicodeScalars)
                    : text.unicodeScalars.elementsEqual(expected.unicodeScalars)
            }
            if sequence.count == 1 {
                if accepts(token, sequence[0], last: true) {
                    found.append(Match(end: first.upperBound, term: index, words: 1))
                }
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
            if matched { found.append(Match(end: end, term: index, words: sequence.count)) }
        }
        return found
    }

    private func window(
        from start: String.Index, scanner: inout Scanner, cache: inout [String: String]
    ) -> String {
        var out = start > scanner.scalars.startIndex ? "…" : ""
        var cursor = start
        var tokens = 0
        var end = start
        scanner.position = start
        while tokens < windowTokens, let range = scanner.next() {
            tokens += 1
            end = max(end, range.upperBound)
            if let found = matchLength(at: range, in: &scanner, cache: &cache) {
                let matchEnd = found.end
                out += scanner.slice(cursor..<range.lowerBound) + "\u{2}"
                out += scanner.slice(range.lowerBound..<matchEnd) + "\u{3}"
                cursor = matchEnd
                // A phrase may reach beyond the window; the window grows to hold all of it.
                end = max(end, matchEnd)
                // The words of the phrase are part of this highlight, the next match starts after it.
                scanner.position = matchEnd
                // The words the match spans use up the window like any other words.
                tokens += found.words - 1
            }
        }
        out += scanner.slice(cursor..<end)
        scanner.position = end
        if scanner.next() != nil { out += "…" }
        return out
    }

    // MARK: Tokens

    /// Case and diacritics folded like `unicode61 remove_diacritics 2`: letters are lowercased, the marks of SQLite's
    /// set of diacritics (`isDiacritic`) are dropped after any letter, and the accents of precomposed Latin letters
    /// are taken off (`ů` is `u`, `İ` is `i`); `ı` is `i` as in the stored text (`DotlessI`).
    /// Precomposed letters of other scripts stay as they are (`й` is not `и`),
    /// and `ß` is not `ss`. ASCII, the most of any text, is done by hand; the other words are folded once each (the
    /// cache), because a text repeats its words. SQLite has its own table of the Latin letters it takes the accents
    /// off; letters outside it that the system decomposes (rare) can be marked here when FTS5 did not match them.
    private static func fold(_ token: String, cache: inout [String: String]) -> String {
        if token.utf8.allSatisfy({ $0 < 0x80 }) { return token.lowercased() }
        if let known = cache[token] { return known }
        var folded = String.UnicodeScalarView()
        for scalar in token.unicodeScalars {
            if isDiacritic(scalar) { continue }
            let parts: [Unicode.Scalar] =
                isLatin(scalar) ? Array(String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars) : [scalar]
            for part in parts where !isDiacritic(part) {
                if part == DotlessI.letter {
                    folded.append("i")
                    continue
                }
                folded.append(contentsOf: part.properties.lowercaseMapping.unicodeScalars)
            }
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

    /// The marks that SQLite's tokenizer takes off any letter (`sqlite3Fts5UnicodeIsdiacritic`: a part of
    /// U+0300...U+0331). Other marks separate words there.
    static func isDiacritic(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        guard value >= 768, value <= 817 else { return false }
        return value < 800 ? (0x0802_9FDF & (1 << (value - 768))) != 0 : (0x0003_61F8 & (1 << (value - 800))) != 0
    }

    /// Walks over the words of a text: runs of letters, digits and the marks that belong to them, and single characters
    /// of the scripts that put no spaces between words (`UnspacedText`).
    struct Scanner {
        let scalars: String.UnicodeScalarView
        private let bytes: String.UTF8View
        var position: String.Index

        init(_ text: String) {
            scalars = text.unicodeScalars
            bytes = text.utf8
            position = scalars.startIndex
        }

        static func isTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.isASCII {
                switch scalar.value {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
                default: return false
                }
            }
            if SnippetBuilder.isDiacritic(scalar) { return true }
            // Letters, numbers and private use, like the tokenizer of SQLite; other marks separate words.
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                .decimalNumber, .letterNumber, .otherNumber, .privateUse:
                return true
            default: return false
            }
        }

        /// Whether the byte is an ASCII letter or digit (a table is faster than a `switch` in a debug build).
        private static let asciiToken: [Bool] = (0..<128).map {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
        }

        /// The next word as a range of the text. The ASCII part, most of any text, is walked over the UTF-8 bytes
        /// (decoding a scalar for each is about ten times slower, and a long file is read whole when the match is
        /// at its end); other scalars are decoded one by one.
        mutating func next() -> Range<String.Index>? {
            let end = scalars.endIndex
            while position < end {
                let byte = bytes[position]
                if byte < 0x80 {
                    if Self.asciiToken[Int(byte)] { break }
                    position = bytes.index(after: position)
                } else {
                    if Self.isTokenScalar(scalars[position]) { break }
                    position = scalars.index(after: position)
                }
            }
            guard position < end else { return nil }
            let start = position
            if UnspacedText.isUnspaced(scalars[start]) {
                position = scalars.index(after: position)
                while position < end, SnippetBuilder.isDiacritic(scalars[position]) {
                    position = scalars.index(after: position)
                }
                return start..<position
            }
            while position < end {
                let byte = bytes[position]
                if byte < 0x80 {
                    if !Self.asciiToken[Int(byte)] { break }
                    position = bytes.index(after: position)
                } else {
                    let scalar = scalars[position]
                    if !Self.isTokenScalar(scalar) || UnspacedText.isUnspaced(scalar) { break }
                    position = scalars.index(after: position)
                }
            }
            return start..<position
        }

        func slice(_ range: Range<String.Index>) -> String { String(scalars[range]) }
        func string(_ range: Range<String.Index>) -> String { slice(range) }
    }
}
