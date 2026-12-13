import Foundation
import MarkdownKit

/// A line that is a list item (`- `, `* `, `+ `, `1. `, `1) `), optionally a task (`[ ]`), optionally in a quote
/// (`> `). All offsets are UTF-16 offsets from the start of the line.
struct ListLine: Equatable {
    /// Where the whitespace in front of the marker starts (after the quote markers).
    var indentStart: Int
    /// Where the marker starts.
    var markerStart: Int
    /// The text before the marker (indent and quote markers), repeated on the next line.
    var prefix: String
    /// The marker of the next item: the same bullet, or the next number, and an open checkbox for a task.
    var nextMarker: String
    /// Range of `[ ]` (the three characters), if the item is a task.
    var checkbox: Range<Int>?
    /// Where the text of the item starts (after the marker, the space and the checkbox).
    var contentStart: Int
    /// Length of the line without its terminator.
    var length: Int

    var indentLength: Int { markerStart - indentStart }

    /// The `[ ]` of a task as `MarkdownKit` finds it (any spaces or tabs after the marker, the same states): the
    /// item is tokenized from its marker on, since a line alone would be taken for indented code.
    private static func checkboxRange(in units: [UInt16], markerStart: Int, markerEnd: Int) -> Range<Int>? {
        let item = String(decoding: units[markerStart...], as: UTF16.self)
        guard
            let token = MarkdownTokenizer(item).tokens.first(where: { token in
                if case .taskCheckbox = token.kind { return true }
                return false
            })
        else { return nil }
        let range = (token.range.lowerBound + markerStart)..<(token.range.upperBound + markerStart)
        let between = units[markerEnd..<range.lowerBound]
        guard range.lowerBound >= markerEnd, between.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else { return nil }
        return range
    }

    static func parse(_ line: String) -> ListLine? {
        let units = Array(line.utf16)
        let count = units.count
        var i = 0
        var indentStart = 0
        while true {
            let runStart = i
            while i < count, units[i] == 0x20 || units[i] == 0x09 { i += 1 }
            if i < count, units[i] == 0x3E {
                i += 1
                if i < count, units[i] == 0x20 { i += 1 }
                indentStart = i
                continue
            }
            indentStart = runStart
            break
        }
        let markerStart = i
        var nextMarker: String
        var markerEnd: Int
        if i < count, units[i] == 0x2D || units[i] == 0x2A || units[i] == 0x2B {
            guard i + 1 < count, units[i + 1] == 0x20 || units[i + 1] == 0x09 else { return nil }
            nextMarker = String(decoding: units[i...(i + 1)], as: UTF16.self)
            markerEnd = i + 2
        } else {
            var digitsEnd = i
            while digitsEnd < count, units[digitsEnd] >= 0x30, units[digitsEnd] <= 0x39 { digitsEnd += 1 }
            // CommonMark: at most nine digits.
            guard digitsEnd > i, digitsEnd - i <= 9, digitsEnd + 1 < count,
                units[digitsEnd] == 0x2E || units[digitsEnd] == 0x29,
                units[digitsEnd + 1] == 0x20 || units[digitsEnd + 1] == 0x09,
                let number = Int(String(decoding: units[i..<digitsEnd], as: UTF16.self))
            else { return nil }
            let delimiter = units[digitsEnd] == 0x29 ? ")" : "."
            nextMarker = "\(number + 1)\(delimiter) "
            markerEnd = digitsEnd + 2
        }
        var contentStart = markerEnd
        var checkbox: Range<Int>?
        if let box = checkboxRange(in: units, markerStart: markerStart, markerEnd: markerEnd) {
            checkbox = box
            nextMarker += "[ ] "
            contentStart = box.upperBound
            while contentStart < count, units[contentStart] == 0x20 || units[contentStart] == 0x09 { contentStart += 1 }
        }
        return ListLine(
            indentStart: indentStart, markerStart: markerStart,
            prefix: String(decoding: units[0..<markerStart], as: UTF16.self), nextMarker: nextMarker,
            checkbox: checkbox, contentStart: contentStart, length: count)
    }
}

/// The width of the leading whitespace of a line in columns (a tab counts as four).
func leadingWidth(of line: String) -> Int {
    var width = 0
    for unit in line.utf16 {
        if unit == 0x20 {
            width += 1
        } else if unit == 0x09 {
            width += 4
        } else {
            break
        }
    }
    return width
}

/// How a line sits in the block structure: in how many quotes, how far indented after them.
struct LineShape: Equatable {
    var quoteDepth: Int
    /// The width of the whitespace after the quote markers in columns (a tab counts as four).
    var indent: Int
    /// Nothing but quote markers and whitespace.
    var isBlank: Bool
    /// The whitespace width in front of each quote marker and then of the content (`quoteDepth + 1` values, the
    /// last one is `indent`), so a quote inside a list item (`  > text` under `- item`) shows how deep it sits.
    var indents: [Int] = []

    /// Whether the line belongs to the item of `base`: in the same quote or in one opened inside the item, and
    /// indented deeper than the item at the level of the item.
    func isDescendant(of base: LineShape) -> Bool {
        !isBlank && quoteDepth >= base.quoteDepth && indents.indices.contains(base.quoteDepth)
            && indents[base.quoteDepth] > base.indent
    }
}

func lineShape(of line: String) -> LineShape {
    let units = Array(line.utf16)
    var index = 0
    var depth = 0
    var width = 0
    var indents: [Int] = []
    while true {
        width = 0
        while index < units.count, units[index] == 0x20 || units[index] == 0x09 {
            width += units[index] == 0x09 ? 4 : 1
            index += 1
        }
        indents.append(width)
        guard index < units.count, units[index] == 0x3E else { break }
        depth += 1
        index += 1
        if index < units.count, units[index] == 0x20 { index += 1 }
    }
    return LineShape(quoteDepth: depth, indent: width, isBlank: index >= units.count, indents: indents)
}

func isBlank(_ line: String) -> Bool {
    line.utf16.allSatisfy { $0 == 0x20 || $0 == 0x09 }
}
