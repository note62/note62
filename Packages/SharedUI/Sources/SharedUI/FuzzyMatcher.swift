import Foundation

/// Fuzzy matching for quick open and the command palette: case and diacritics do not matter, every word of the
/// query must match, a word matches as a substring (best) or as a subsequence of letters (`gpl` finds
/// `Garden Plan`). Pure functions, no state.
public enum FuzzyMatcher {
    /// Lower case, without diacritics and in NFC (`Úkol` and `ukol` are the same). The Turkish `ı` is `i` like in the
    /// index (docs/17), so that a hit opens at its line.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "ı", with: "i", options: .literal)
    }

    /// The words of a query, folded.
    public static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Score of `words` (already folded) against `text`; `nil` when a word does not match. Higher is better.
    public static func score(words: [String], in text: String) -> Double? {
        guard !words.isEmpty else { return 0 }
        return score(words: words.map(Array.init), inFolded: Array(fold(text)))
    }

    /// ``score(words:in:)`` for a text folded before, so that a list that is matched again and again folds it once.
    static func score(words: [[Character]], inFolded folded: [Character]) -> Double? {
        guard !words.isEmpty else { return 0 }
        var total = 0.0
        for word in words {
            guard let value = score(word: word, in: folded) else { return nil }
            total += value
        }
        // A shorter text that matches is a better match than a long one.
        return total - Double(folded.count) * 0.05
    }

    private static func isBoundary(_ text: [Character], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = text[index - 1]
        return !(previous.isLetter || previous.isNumber)
    }

    private static func score(word: [Character], in text: [Character]) -> Double? {
        guard !word.isEmpty else { return 0 }
        // Substring: the best place wins (the start of the text, then the start of a word).
        if text.count >= word.count {
            var best: Double?
            var start = 0
            while start + word.count <= text.count {
                if Array(text[start..<start + word.count]) == word {
                    var value = 600.0 - Double(start)
                    if start == 0 {
                        value += 400
                    } else if isBoundary(text, at: start) {
                        value += 200
                    }
                    if start + word.count == text.count || isBoundary(text, at: start + word.count) {
                        value += 50
                    }
                    if best == nil || value > best! { best = value }
                }
                start += 1
            }
            if let best { return best }
        }
        return subsequenceScore(word: word, in: text)
    }

    /// Letters in order, with a bonus for letters next to each other and at the start of words.
    private static func subsequenceScore(word: [Character], in text: [Character]) -> Double? {
        var position = 0
        var value = 0.0
        var previous = -2
        for letter in word {
            while position < text.count, text[position] != letter { position += 1 }
            guard position < text.count else { return nil }
            if position == previous + 1 {
                value += 12
            } else if isBoundary(text, at: position) {
                value += 10
            } else {
                value += 3
                value -= min(Double(position - previous - 1), 10) * 0.5
            }
            previous = position
            position += 1
        }
        // Stays below the worst substring match.
        return min(value, 250)
    }
}
