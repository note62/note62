import Foundation

/// The form of a text in the full text tables and in their queries. The tokenizer of SQLite cannot be changed on every
/// platform, so the text is prepared for it, and what is shown is given back as it was written.
enum IndexText {
    static func stored(_ text: String) -> String { DotlessI.stored(UnspacedText.separated(text)) }

    /// The text as it was written.
    static func original(_ stored: String) -> String {
        DotlessI.restored(stored).replacingOccurrences(of: String(UnspacedText.separator), with: "", options: .literal)
    }
}

/// The Turkish letter `ı` (#1571).
///
/// The tokenizer of SQLite makes `i` of `I`, `İ` and `i`, but keeps `ı`, so `kapı` and `KAPI` would be two words. `ı` is
/// therefore stored as `i` with two marks that the tokenizer drops, and shown as `ı` again. No language writes the two
/// marks on an `i`. Texts without `ı` are not touched.
enum DotlessI {
    static let letter: Unicode.Scalar = "\u{131}"
    private static let form = "i\u{32E}\u{32E}"

    /// `ı` is C4 B1 in UTF-8.
    static func isIn(_ text: String) -> Bool {
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 0xB1, previous == 0xC4 { return true }
            previous = byte
        }
        return false
    }

    static func stored(_ text: String) -> String {
        guard isIn(text) else { return text }
        return text.replacingOccurrences(of: String(letter), with: form, options: .literal)
    }

    static func restored(_ text: String) -> String {
        text.replacingOccurrences(of: form, with: String(letter), options: .literal)
    }
}
