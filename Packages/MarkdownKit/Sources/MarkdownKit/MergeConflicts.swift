import Foundation

/// One unresolved conflict that Git left in a note after a merge that did not go through (docs/03).
///
/// All ranges are UTF-16 offsets in the text, like the ranges of ``Token``. A marker range is the whole marker
/// line without its line terminator; a side is the lines between two markers (empty when the side has no lines).
public struct MergeConflict: Sendable, Equatable {
    /// The line `<<<<<<< label`.
    public var openMarker: Range<Int>
    /// The line `|||||||` that starts the common ancestor of a `diff3` conflict, if there is one.
    public var baseMarker: Range<Int>?
    /// The line `=======`.
    public var separator: Range<Int>
    /// The line `>>>>>>> label`.
    public var closeMarker: Range<Int>
    /// Our side: between the open marker and the next marker.
    public var ours: Range<Int>
    /// The common ancestor (`diff3` style only).
    public var base: Range<Int>?
    /// Their side: between the separator and the close marker.
    public var theirs: Range<Int>
    /// The 0-based number of the line of the open marker.
    public var line: Int

    /// The whole conflict, from the start of the open marker to the end of the close marker.
    public var range: Range<Int> { openMarker.lowerBound..<closeMarker.upperBound }

    /// The lengths of the parts without their position: two scans of a text that was only moved in the file give
    /// equal shapes.
    public var shape: [Int] {
        [
            openMarker.count, baseMarker?.count ?? -1, separator.count, closeMarker.count, ours.count,
            base?.count ?? -1, theirs.count,
        ]
    }
}

/// Finds the conflict markers Git writes into a file (`<<<<<<<`, `=======`, `>>>>>>>`, and `|||||||` for the
/// `diff3` style) in the text of a note.
///
/// A marker counts only at the very start of a line, with seven characters followed by a space or the end of the
/// line (`=======` stands alone). Lines in a code block, in display math, in the frontmatter or in a `%% comment %%`
/// are not markers: a note about Git may show them. A conflict that is not complete (no separator or no closing
/// marker) is not reported, and a new opening marker abandons the one before it. Stray markers are ignored.
public enum ConflictMarkers {
    private enum Kind { case open, base, separator, close }

    private struct Marker {
        var kind: Kind
        var range: Range<Int>
        var line: Int
        /// The offset after the line terminator (the start of the next line).
        var next: Int
    }

    /// The conflicts in `text`, in order.
    public static func scan(_ text: String) -> [MergeConflict] {
        let markers = candidates(in: Array(text.utf16))
        guard !markers.isEmpty else { return [] }
        let excluded = excludedRanges(in: text)
        return conflicts(from: markers.filter { !isExcluded($0.range.lowerBound, in: excluded) })
    }

    // MARK: Lines

    private static func candidates(in units: [UInt16]) -> [Marker] {
        var result: [Marker] = []
        var start = 0
        var line = 0
        let count = units.count
        while start < count {
            var end = start
            while end < count, units[end] != 10, units[end] != 13 { end += 1 }
            var next = end
            if next < count {
                next += units[next] == 13 && next + 1 < count && units[next + 1] == 10 ? 2 : 1
            }
            if end - start >= 7, let kind = kind(of: units, from: start, to: end) {
                result.append(Marker(kind: kind, range: start..<end, line: line, next: next))
            }
            start = next
            line += 1
        }
        return result
    }

    private static func kind(of units: [UInt16], from start: Int, to end: Int) -> Kind? {
        let first = units[start]
        let kind: Kind
        switch first {
        case 0x3C: kind = .open  // <
        case 0x7C: kind = .base  // |
        case 0x3D: kind = .separator  // =
        case 0x3E: kind = .close  // >
        default: return nil
        }
        for offset in start..<(start + 7) where units[offset] != first { return nil }
        if kind == .separator { return end - start == 7 ? kind : nil }
        return end - start == 7 || units[start + 7] == 0x20 ? kind : nil
    }

    // MARK: Code

    private static func excludedRanges(in text: String) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for token in MarkdownTokenizer(text).tokens {
            switch token.kind {
            case .codeBlock, .codeFence, .codeLanguage, .indentedCode, .mathBlock, .frontmatter,
                .frontmatterDelimiter, .frontmatterKey, .comment:
                ranges.append(token.range)
            default:
                break
            }
        }
        return ranges
    }

    private static func isExcluded(_ offset: Int, in ranges: [Range<Int>]) -> Bool {
        ranges.contains { $0.contains(offset) }
    }

    // MARK: Conflicts

    private static func conflicts(from markers: [Marker]) -> [MergeConflict] {
        var result: [MergeConflict] = []
        var open: Marker?
        var base: Marker?
        var separator: Marker?
        for marker in markers {
            switch marker.kind {
            case .open:
                open = marker
                base = nil
                separator = nil
            case .base:
                if open != nil, base == nil, separator == nil { base = marker }
            case .separator:
                if open != nil, separator == nil { separator = marker }
            case .close:
                guard let start = open, let middle = separator else { continue }
                let oursEnd = base?.range.lowerBound ?? middle.range.lowerBound
                result.append(
                    MergeConflict(
                        openMarker: start.range, baseMarker: base?.range, separator: middle.range,
                        closeMarker: marker.range, ours: start.next..<max(start.next, oursEnd),
                        base: base.map { $0.next..<max($0.next, middle.range.lowerBound) },
                        theirs: middle.next..<max(middle.next, marker.range.lowerBound), line: start.line))
                open = nil
                base = nil
                separator = nil
            }
        }
        return result
    }
}
