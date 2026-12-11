import Foundation

/// The difference between the text the page holds and the new text, as one replaced range (UTF-16 offsets,
/// like JavaScript strings). Typing changes a few characters of a note that may be a megabyte long: sending
/// only the change saves the transfer of the whole text on every keystroke.
struct TextPatch: Equatable {
    /// Replaced range of the old text.
    var from: Int
    var to: Int
    var insert: String
    /// Length of the old text; the page refuses a patch that was made against another text.
    var baseLength: Int

    /// Nil when the texts are equal.
    static func between(old: [UInt16], new: [UInt16]) -> TextPatch? {
        let shorter = min(old.count, new.count)
        var prefix = 0
        while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
        if prefix == old.count, prefix == new.count { return nil }
        var suffix = 0
        while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        // never cut a surrogate pair: the inserted text must be valid UTF-16 on its own
        if prefix > 0, UTF16.isLeadSurrogate(new[prefix - 1]) { prefix -= 1; suffix = min(suffix, shorter - prefix) }
        if suffix > 0, UTF16.isTrailSurrogate(new[new.count - suffix]) { suffix -= 1 }
        let insert = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        return TextPatch(from: prefix, to: old.count - suffix, insert: insert, baseLength: old.count)
    }

    func json(baseRevision: Int) -> [String: Any] {
        ["from": from, "to": to, "insert": insert, "baseLength": baseLength, "baseRev": baseRevision]
    }
}
