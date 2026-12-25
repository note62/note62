import Foundation

/// The smallest replacement that turns one text into another: the common start and end are kept. Merging an
/// external change with it leaves the caret and the scroll position where they were.
public struct TextDiff: Sendable, Equatable {
    /// The range of the old text (UTF-16 offsets) that is replaced.
    public var range: NSRange
    public var replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    /// `nil` when the texts are the same code units. `String ==` would also take NFC and NFD for equal (docs/03).
    public static func between(_ old: String, _ new: String) -> TextDiff? {
        if old.utf16.elementsEqual(new.utf16) { return nil }
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        let limit = min(oldUnits.count, newUnits.count)
        var prefix = 0
        while prefix < limit, oldUnits[prefix] == newUnits[prefix] { prefix += 1 }
        // Do not split a surrogate pair.
        if prefix > 0, UTF16.isLeadSurrogate(oldUnits[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < limit - prefix, oldUnits[oldUnits.count - 1 - suffix] == newUnits[newUnits.count - 1 - suffix] {
            suffix += 1
        }
        if suffix > 0, UTF16.isTrailSurrogate(oldUnits[oldUnits.count - suffix]) { suffix -= 1 }
        let replacement = String(decoding: newUnits[prefix..<(newUnits.count - suffix)], as: UTF16.self)
        return TextDiff(
            range: NSRange(location: prefix, length: oldUnits.count - suffix - prefix), replacement: replacement)
    }

    /// Where `position` of the old text is after the replacement.
    public func map(_ position: Int) -> Int {
        let newLength = replacement.utf16.count
        if position <= range.location { return position }
        if position >= range.location + range.length { return position - range.length + newLength }
        return range.location + min(position - range.location, newLength)
    }
}
