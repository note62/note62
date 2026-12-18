import Foundation

extension EditorCommands {
    /// What one level of indentation is.
    static let indentUnit = "    "

    // MARK: Enter

    static func newline(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard selection.length == 0, context.lineKind == .plain || context.lineKind == .table else { return nil }
        if let edit = TableRows.enterKey(in: text, selection: selection, context: context) { return edit }
        let parts = text.lineParts(at: selection.location)
        let line = text.substring(with: parts.content)
        guard let item = ListLine.parse(line) else { return nil }
        let caret = selection.location - parts.content.location
        // A caret in the marker or before it: Enter does what it always does.
        guard caret >= item.contentStart || (item.contentStart >= item.length && caret >= item.length) else {
            return nil
        }
        let rest = (line as NSString).substring(from: min(item.contentStart, item.length))
        if isBlank(rest) {
            // An empty item ends the list: the marker goes away, a quote prefix stays.
            let start = parts.content.location + item.indentStart
            return TextEdit(
                range: NSRange(location: start, length: parts.content.length - item.indentStart), replacement: "",
                selection: NSRange(location: start, length: 0))
        }
        let insert = "\n" + item.prefix + item.nextMarker
        return TextEdit(
            range: NSRange(location: selection.location, length: 0), replacement: insert,
            selection: NSRange(location: selection.location + (insert as NSString).length, length: 0))
    }

    // MARK: Tab

    static func indent(in text: NSString, selection: NSRange, context: EditorContext, outdent: Bool) -> TextEdit? {
        if context.lineKind == .table {
            return TableNavigation.move(
                in: text, selection: selection, forward: !outdent, isLastTableLine: context.isLastTableLine)
        }
        guard context.lineKind == .plain else { return nil }
        var replacements: [Replacement] = []
        for parts in lineRanges(in: text, selection: selection) {
            let line = text.substring(with: parts.content)
            guard let item = ListLine.parse(line) else { continue }
            let start = parts.content.location + item.indentStart
            if !outdent {
                replacements.append(Replacement(range: NSRange(location: start, length: 0), text: indentUnit))
            } else if item.indentLength > 0 {
                let units = Array(line.utf16)
                var remove = 0
                if units[item.indentStart] == 0x09 {
                    remove = 1
                } else {
                    let limit = min(indentUnit.count, item.indentLength)
                    while remove < limit && units[item.indentStart + remove] == 0x20 { remove += 1 }
                }
                replacements.append(Replacement(range: NSRange(location: start, length: remove), text: ""))
            }
        }
        return combined(replacements, in: text, selection: selection)
    }

    // MARK: ⌥↑ / ⌥↓

    /// A block of whole lines: the lines and, for a list item, the deeper lines below it.
    private struct Block {
        var first: Int
        var last: Int
    }

    /// All lines of the text as ranges (with an empty last one after a final line break); a move is rare, so the
    /// linear cost does not matter.
    private static func allLines(of text: NSString) -> [(full: NSRange, content: NSRange)] {
        var lines: [(full: NSRange, content: NSRange)] = []
        var position = 0
        repeat {
            let parts = text.lineParts(at: position)
            lines.append(parts)
            position = parts.full.location + parts.full.length
        } while position < text.length
        if text.length > 0, text.character(at: text.length - 1) == 0x0A || text.character(at: text.length - 1) == 0x0D {
            lines.append((NSRange(location: text.length, length: 0), NSRange(location: text.length, length: 0)))
        }
        return lines
    }

    /// The line where the sibling above the item at `first` starts, passing over its children (also when blank
    /// lines separate them), or `nil` when the item is the first one of its parent.
    private static func previousSibling(before first: Int, base: LineShape, shapes: [LineShape]) -> Int? {
        func isChild(_ index: Int) -> Bool {
            shapes[index].isDescendant(of: base)
        }
        var previous = first - 1
        var passedChild = false
        while previous > 0 {
            var candidate = previous
            while candidate > 0, shapes[candidate].isBlank { candidate -= 1 }
            guard isChild(candidate) else {
                // Blank lines between the children and their parent belong to the block.
                if passedChild, shapes[previous].isBlank { previous = candidate }
                break
            }
            passedChild = true
            previous = candidate - 1
        }
        let sibling = shapes[previous]
        guard !sibling.isBlank, sibling.quoteDepth == base.quoteDepth, sibling.indent == base.indent else {
            return nil
        }
        return previous
    }

    static func moveLines(in text: NSString, selection: NSRange, down: Bool) -> TextEdit? {
        let selected = lineRanges(in: text, selection: selection)
        let lines = allLines(of: text)
        guard let firstIndex = lines.firstIndex(where: { $0.full.location == selected[0].full.location }) else {
            return nil
        }
        let texts = lines.map { text.substring(with: $0.content) }
        let shapes = texts.map { lineShape(of: $0) }
        var block = Block(first: firstIndex, last: firstIndex + selected.count - 1)
        guard block.last < lines.count, lines[block.first].full.length > 0 else { return nil }
        let isItem = ListLine.parse(texts[block.first]) != nil
        let base = shapes[block.first]
        /// The line is in the same quote as `shape` and indented deeper (a sub-item or its text).
        func isChild(_ index: Int, of shape: LineShape) -> Bool {
            guard index < lines.count else { return false }
            return shapes[index].isDescendant(of: shape)
        }
        func extendChildren(_ block: Block) -> Block {
            guard ListLine.parse(texts[block.last]) != nil else { return block }
            var result = block
            let shape = shapes[block.last]
            while true {
                // Children may be separated from the item by blank lines (a loose list).
                var next = result.last + 1
                while next < lines.count, shapes[next].isBlank, lines[next].full.length > 0 { next += 1 }
                guard isChild(next, of: shape) else { break }
                result.last = next
            }
            return result
        }
        block = extendChildren(block)

        let other: Block
        if down {
            let next = block.last + 1
            guard next < lines.count, lines[next].full.length > 0 else { return nil }
            if isItem {
                let sibling = shapes[next]
                guard !sibling.isBlank, sibling.quoteDepth == base.quoteDepth, sibling.indent == base.indent else {
                    return nil
                }
                other = extendChildren(Block(first: next, last: next))
            } else {
                other = Block(first: next, last: next)
            }
        } else {
            var previous = block.first - 1
            guard previous >= 0 else { return nil }
            if isItem {
                guard let sibling = previousSibling(before: block.first, base: base, shapes: shapes) else { return nil }
                previous = sibling
            }
            other = Block(first: previous, last: block.first - 1)
        }

        let (earlier, later) = down ? (block, other) : (other, block)
        let start = lines[earlier.first].full.location
        let end = lines[later.last].full.location + lines[later.last].full.length
        let earlierRange = NSRange(
            location: start, length: lines[earlier.last].full.location + lines[earlier.last].full.length - start)
        let laterRange = NSRange(
            location: earlierRange.location + earlierRange.length,
            length: end - earlierRange.location - earlierRange.length)
        var first = text.substring(with: earlierRange)
        var second = text.substring(with: laterRange)
        // The last line of the text may have no terminator: it moves to the front and gives it to the other one.
        if lineTerminator(of: second).isEmpty {
            let terminator = lineTerminator(of: first)
            first = (first as NSString).substring(to: (first as NSString).length - (terminator as NSString).length)
            second += terminator
        }
        let moved = down ? earlierRange : laterRange
        let newStart = down ? start + (second as NSString).length : start
        let shift = newStart - moved.location
        // The moved block that gave its terminator away is shorter now; the selection stays inside it.
        let movedEnd = down ? newStart + (first as NSString).length : Int.max
        let newLocation = selection.location + shift
        let newLength = max(0, min(selection.length, movedEnd - newLocation))
        return TextEdit(
            range: NSRange(location: start, length: end - start), replacement: second + first,
            selection: NSRange(location: newLocation, length: newLength))
    }
}

/// Tab and ⇧Tab in a table row.
enum TableNavigation {
    /// The positions of the `|` of a line that are not escaped.
    static func pipes(in line: [UInt16]) -> [Int] {
        var result: [Int] = []
        var index = 0
        while index < line.count {
            if line[index] == 0x5C {
                index += 2
                continue
            }
            if line[index] == 0x7C { result.append(index) }
            index += 1
        }
        return result
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

    /// The cells of a row: the ranges between the pipes (the outer pipes are optional).
    static func cells(of line: [UInt16]) -> [Range<Int>] {
        let pipes = pipes(in: line)
        guard let firstPipe = pipes.first, let lastPipe = pipes.last else { return [] }
        var separators = pipes
        if line[0..<firstPipe].contains(where: { !isSpace($0) }) { separators.insert(-1, at: 0) }
        if line[(lastPipe + 1)...].contains(where: { !isSpace($0) }) { separators.append(line.count) }
        return zip(separators, separators.dropFirst()).map { ($0 + 1)..<$1 }
    }

    /// The part of a cell to select: its text without the spaces around it, or a caret in an empty cell.
    static func target(in cell: Range<Int>, of line: [UInt16]) -> NSRange {
        var lower = cell.lowerBound
        var upper = cell.upperBound
        while lower < upper, isSpace(line[lower]) { lower += 1 }
        while upper > lower, isSpace(line[upper - 1]) { upper -= 1 }
        if lower == upper {
            let hasSpace = cell.lowerBound < cell.upperBound && isSpace(line[cell.lowerBound])
            return NSRange(location: hasSpace ? cell.lowerBound + 1 : cell.lowerBound, length: 0)
        }
        return NSRange(location: lower, length: upper - lower)
    }

    static func isDelimiterRow(_ line: [UInt16]) -> Bool {
        let meaningful = line.filter { !isSpace($0) }
        return meaningful.contains(0x2D) && meaningful.allSatisfy { $0 == 0x7C || $0 == 0x2D || $0 == 0x3A }
    }

    /// How many characters in front of the row belong to its containers (quotes, a list marker, indentation).
    static func prefixLength(of line: String) -> Int {
        if let item = ListLine.parse(line) { return item.markerStart + (item.contentStart - item.markerStart) }
        var index = 0
        let units = Array(line.utf16)
        while index < units.count {
            if units[index] == 0x20 || units[index] == 0x09 {
                index += 1
            } else if units[index] == 0x3E {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    /// A row without its container prefix.
    private struct Row {
        var cells: [Range<Int>]
        var units: [UInt16]
        /// How far the prefix reaches.
        var offset: Int
    }

    private static func row(_ text: NSString, _ content: NSRange) -> Row {
        let line = text.substring(with: content)
        let offset = min(prefixLength(of: line), line.utf16.count)
        let units = Array(line.utf16.dropFirst(offset))
        return Row(cells: cells(of: units), units: units, offset: offset)
    }

    private static func select(_ cell: Range<Int>, of row: Row, at start: Int) -> TextEdit {
        let target = target(in: cell, of: row.units)
        return .moveSelection(to: NSRange(location: start + row.offset + target.location, length: target.length))
    }

    static func move(in text: NSString, selection: NSRange, forward: Bool, isLastTableLine: Bool = false) -> TextEdit? {
        let parts = text.lineParts(at: selection.location)
        let current = row(text, parts.content)
        guard !current.cells.isEmpty else { return nil }
        let caret = selection.location - parts.content.location - current.offset
        let index = current.cells.firstIndex { caret <= $0.upperBound } ?? current.cells.count - 1
        if forward, index + 1 < current.cells.count {
            return select(current.cells[index + 1], of: current, at: parts.content.location)
        }
        if !forward, index > 0 { return select(current.cells[index - 1], of: current, at: parts.content.location) }
        // The last cell of the last row of the table: Tab adds a row (before looking at the line below, which may be
        // a heading or another table).
        if forward, isLastTableLine, let edit = TableRows.append(in: text, selection: selection) { return edit }
        // Another row: the next or the previous one, never the delimiter row. A line outside the quote of the table
        // is no row of it, whatever it contains.
        let depth = lineShape(of: text.substring(with: parts.content)).quoteDepth
        var probe = forward ? parts.full.location + parts.full.length : parts.full.location - 1
        while probe >= 0, probe < text.length {
            let rowParts = text.lineParts(at: probe)
            let neighbor = row(text, rowParts.content)
            if neighbor.cells.isEmpty || lineShape(of: text.substring(with: rowParts.content)).quoteDepth != depth {
                break
            }
            if isDelimiterRow(neighbor.units) {
                probe = forward ? rowParts.full.location + rowParts.full.length : rowParts.full.location - 1
                continue
            }
            let cell = forward ? neighbor.cells[0] : neighbor.cells[neighbor.cells.count - 1]
            return select(cell, of: neighbor, at: rowParts.content.location)
        }
        // The first or the last cell of the table: the key is handled and nothing moves.
        return .moveSelection(to: selection)
    }
}

/// The line terminator at the end of `text`, or an empty string.
func lineTerminator(of text: String) -> String {
    let units = Array(text.utf16.suffix(2))
    if units == [0x0D, 0x0A] { return "\r\n" }
    if units.last == 0x0A { return "\n" }
    if units.last == 0x0D { return "\r" }
    return ""
}
