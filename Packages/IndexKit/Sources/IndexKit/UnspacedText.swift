import Foundation

/// Text of the scripts that put no spaces between words (Han, Hiragana, Katakana; #1518), and of Korean (Hangul; #1571),
/// which joins words to compounds and puts endings after them.
///
/// The tokenizer of SQLite takes a whole run of such characters as one word, so only its beginning could be found.
/// The text is therefore stored in the full text tables with a separator around every such character, which makes each
/// of them a word of its own, and a run in a query becomes a phrase of the same characters (``FTSQuery``). Everything
/// is decided by the ranges below, so that the index is the same on every platform; other scripts are not touched.
enum UnspacedText {
    /// A control character: one byte, a separator for the tokenizer, never shown (``FTSQuery/snippet(_:)`` drops it).
    static let separator: Unicode.Scalar = "\u{1F}"

    /// Whether the character is a word of its own in the index.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        guard value >= 0x3005 else { return false }
        switch value {
        case 0x3005...0x3007, 0x3021...0x3029, 0x3031...0x3035, 0x3038...0x303C,  // iteration marks, numerals
            0x3041...0x3096, 0x309D...0x309F,  // Hiragana
            0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF,  // Katakana
            0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,  // Han
            0xFF66...0xFF9F,  // half-width Katakana
            0x1AFF0...0x1B16F,  // historic Kana
            0x20000...0x3FFFD:  // Han of the supplementary planes
            return true
        default:
            return isHangul(scalar)
        }
    }

    /// The syllables of Korean. Single letters (`ㅋㅋ`) stay words as they are written.
    static func isHangul(_ scalar: Unicode.Scalar) -> Bool { (0xAC00...0xD7A3).contains(scalar.value) }

    /// Told by the first byte in UTF-8 (EA to ED) before the characters are read.
    static func containsHangul(_ text: String) -> Bool {
        text.utf8.contains { $0 >= 0xEA && $0 <= 0xED } && text.unicodeScalars.contains(where: isHangul)
    }

    static func contains(_ text: String) -> Bool {
        mayContain(text) && text.unicodeScalars.contains(where: isUnspaced)
    }

    /// The first character of the ranges, U+3005, starts with the byte E3 in UTF-8; most texts of other scripts are
    /// told apart by their bytes alone.
    private static func mayContain(_ text: String) -> Bool { text.utf8.contains { $0 >= 0xE3 } }

    /// The text as it is stored in the index and used in a query: a separator on both sides of every such character
    /// that touches another letter or digit.
    static func separated(_ text: String) -> String {
        // The separator is ours: one in the text of the user becomes a space, which separates words as well.
        let text =
            text.utf8.contains(UInt8(separator.value))
            ? text.replacingOccurrences(of: String(separator), with: " ") : text
        guard contains(text) else { return text }
        enum Previous { case none, unspaced, word }
        var result = String.UnicodeScalarView()
        var previous = Previous.none
        for scalar in text.unicodeScalars {
            if isUnspaced(scalar) {
                if previous != .none { result.append(separator) }
                previous = .unspaced
            } else if SnippetBuilder.isDiacritic(scalar) {
                // Belongs to the character before it.
            } else if SnippetBuilder.Scanner.isTokenScalar(scalar) {
                if previous == .unspaced { result.append(separator) }
                previous = .word
            } else {
                previous = .none
            }
            result.append(scalar)
        }
        return String(result)
    }
}
