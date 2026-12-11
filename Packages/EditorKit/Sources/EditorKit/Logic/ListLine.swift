import Foundation

/// A line that is a list item (`- `, `* `, `+ `, `1. `), optionally a task (`[ ]`), optionally in a quote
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
            guard i + 1 < count, units[i + 1] == 0x20 else { return nil }
            nextMarker = String(decoding: units[i...(i + 1)], as: UTF16.self)
            markerEnd = i + 2
        } else {
            var digitsEnd = i
            while digitsEnd < count, units[digitsEnd] >= 0x30, units[digitsEnd] <= 0x39 { digitsEnd += 1 }
            // CommonMark: at most nine digits.
            guard digitsEnd > i, digitsEnd - i <= 9, digitsEnd + 1 < count, units[digitsEnd] == 0x2E,
                units[digitsEnd + 1] == 0x20,
                let number = Int(String(decoding: units[i..<digitsEnd], as: UTF16.self))
            else { return nil }
            nextMarker = "\(number + 1). "
            markerEnd = digitsEnd + 2
        }
        var contentStart = markerEnd
        var checkbox: Range<Int>?
        let hasBox =
            contentStart + 2 < count && units[contentStart] == 0x5B && units[contentStart + 2] == 0x5D
            && (contentStart + 3 == count || units[contentStart + 3] == 0x20)
        if hasBox {
            checkbox = contentStart..<(contentStart + 3)
            nextMarker += "[ ] "
            contentStart = min(count, contentStart + 4)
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
}

func lineShape(of line: String) -> LineShape {
    let units = Array(line.utf16)
    var index = 0
    var depth = 0
    var width = 0
    while true {
        width = 0
        while index < units.count, units[index] == 0x20 || units[index] == 0x09 {
            width += units[index] == 0x09 ? 4 : 1
            index += 1
        }
        guard index < units.count, units[index] == 0x3E else { break }
        depth += 1
        index += 1
        if index < units.count, units[index] == 0x20 { index += 1 }
    }
    return LineShape(quoteDepth: depth, indent: width, isBlank: index >= units.count)
}

func isBlank(_ line: String) -> Bool {
    line.utf16.allSatisfy { $0 == 0x20 || $0 == 0x09 }
}
