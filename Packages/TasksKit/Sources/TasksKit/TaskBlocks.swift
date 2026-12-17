import Foundation

// The block helpers of the scanner that `MarkdownKit` has too (tables, setext underlines, `${toc}`): the two have
// to agree on what a line is, or a task that the editor shows would be missing in the list.

/// The number of lines that the frontmatter of the note takes (0 without one), as in `MarkdownKit`: it starts with a
/// `---` on the first line (after a BOM) and ends with the next `---` or `...`. One that is never closed is plain
/// text. A task in it (a YAML block scalar) is no task: the lines stay in place, only the scan starts after them.
func frontmatterLength(of lines: [SourceLine]) -> Int {
    guard let first = lines.first?.content else { return 0 }
    let bom = first.first == "\u{FEFF}" ? 1 : 0
    guard isFrontmatterBoundary(first, from: bom, closing: false) else { return 0 }
    for number in lines.indices.dropFirst() where isFrontmatterBoundary(lines[number].content, from: 0, closing: true) {
        return number + 1
    }
    return 0
}

/// `---` (opening), or `---` / `...` (closing), with only spaces after it.
private func isFrontmatterBoundary(_ s: Scalars, from: Int, closing: Bool) -> Bool {
    guard s.count >= from + 3 else { return false }
    let head = s[from]
    guard head == "-" || (closing && head == ".") else { return false }
    return s[from + 1] == head && s[from + 2] == head && s[(from + 3)...].allSatisfy(isSpace)
}

/// An ATX heading (`#` to `######` and a space or the line end) at `i`.
func isHeading(_ s: Scalars, at i: Int) -> Bool {
    guard s[i] == "#" else { return false }
    var end = i
    while end < s.count, s[end] == "#" { end += 1 }
    return end - i <= 6 && (end == s.count || isSpace(s[end]))
}

/// `---`, `***` or `___` (three or more, spaces allowed between) and nothing else on the line.
func isThematicBreak(_ s: Scalars, from: Int) -> Bool {
    guard from < s.count, s[from] == "-" || s[from] == "*" || s[from] == "_" else { return false }
    var count = 0
    for scalar in s[from...] {
        if scalar == s[from] {
            count += 1
        } else if !isSpace(scalar) {
            return false
        }
    }
    return count >= 3
}

/// A setext underline: `=` or `-` characters only, then spaces.
func isSetextUnderline(_ s: Scalars, at i: Int) -> Bool {
    guard i < s.count, s[i] == "=" || s[i] == "-" else { return false }
    var end = i
    while end < s.count, s[end] == s[i] { end += 1 }
    return s[end...].allSatisfy(isSpace)
}

/// `${toc}` and nothing else on the line.
func isTocLine(_ s: Scalars, from i: Int) -> Bool {
    guard i + 6 <= s.count, s[i] == "$", s[i + 1] == "{", s[i + 2] == "t", s[i + 3] == "o", s[i + 4] == "c",
        s[i + 5] == "}"
    else { return false }
    return s[(i + 6)...].allSatisfy(isSpace)
}

/// A line that starts an HTML block of type 2 (CommonMark): `<!--` at `i`, which is at most three spaces in. The
/// block, a comment, ends with the first line that contains `-->` (the start line too), or with the end of the
/// document or of its container. Nothing in it is Markdown.
func startsHTMLComment(_ s: Scalars, at i: Int) -> Bool {
    i + 3 < s.count && s[i] == "<" && s[i + 1] == "!" && s[i + 2] == "-" && s[i + 3] == "-"
}

/// Whether `s[from...]` contains `-->`, which ends an HTML comment block.
func closesHTMLComment(_ s: Scalars, from: Int) -> Bool {
    var i = from
    while i + 2 < s.count {
        if s[i] == "-", s[i + 1] == "-", s[i + 2] == ">" { return true }
        i += 1
    }
    return false
}

/// Positions of unescaped `|` in `s[from...]`.
private func unescapedPipes(_ s: Scalars, from: Int) -> [Int] {
    var result: [Int] = []
    var i = from
    while i < s.count {
        if s[i] == "\\" {
            i += 2
        } else {
            if s[i] == "|" { result.append(i) }
            i += 1
        }
    }
    return result
}

/// The cell texts of a table row as scalar ranges (leading and trailing `|` are optional), nil without a pipe.
private func tableCells(_ s: Scalars, from: Int) -> [Range<Int>]? {
    let pipes = unescapedPipes(s, from: from)
    guard !pipes.isEmpty else { return nil }
    let bounds = [from - 1] + pipes + [s.count]
    var cells: [Range<Int>] = []
    for k in 0..<(bounds.count - 1) {
        var lo = bounds[k] + 1
        var hi = bounds[k + 1]
        while lo < hi, isSpace(s[lo]) { lo += 1 }
        while hi > lo, isSpace(s[hi - 1]) { hi -= 1 }
        let edge = k == 0 || k == bounds.count - 2
        if lo == hi, edge { continue }
        cells.append(lo..<hi)
    }
    return cells.isEmpty ? nil : cells
}

/// Number of cells in a table row, nil without any pipe.
func tableCellCount(_ s: Scalars, from: Int) -> Int? { tableCells(s, from: from)?.count }

/// Number of cells when `s[from...]` is a table delimiter row (`| --- | :-: |`), else nil.
func delimiterCellCount(_ s: Scalars, from: Int) -> Int? {
    guard let cells = tableCells(s, from: from) else { return nil }
    for cell in cells {
        var k = cell.lowerBound
        if k < cell.upperBound, s[k] == ":" { k += 1 }
        let dashStart = k
        while k < cell.upperBound, s[k] == "-" { k += 1 }
        guard k > dashStart else { return nil }
        if k < cell.upperBound, s[k] == ":" { k += 1 }
        guard k == cell.upperBound else { return nil }
    }
    return cells.count
}

/// What the line after a link reference definition may add to it (the same as `DefinitionStage` of `MarkdownKit`).
enum PendingDefinition {
    /// Nothing: the definition is complete, or the line is none.
    case closed
    /// `[label]:` ended its line, the destination is on the next one.
    case destination
    /// The definition has no title, a line that is only a title adds it.
    case title
}

extension DocumentScan {
    /// How many of the open containers this line continues; moves `cursor` past their markers and indentation.
    func matchContainers(_ s: Scalars, _ cursor: inout Cursor) -> Int {
        var matched = 0
        for container in stack {
            let next = skipSpaces(s, cursor)
            if container.isQuote {
                guard next.index < s.count, s[next.index] == ">", next.column - cursor.column <= 3 else { break }
                cursor = step(s, next)
                if cursor.index < s.count, isSpace(s[cursor.index]) { cursor = step(s, cursor) }
            } else if next.index >= s.count {
                // a blank line continues list items
            } else if next.column >= cursor.column + container.content {
                cursor = move(s, cursor, toColumn: cursor.column + container.content)
            } else {
                break
            }
            matched += 1
        }
        return matched
    }

    /// The next line is the delimiter row of a table whose header (this line) has `cells` cells: it continues all
    /// containers that are open after this line, opens none and has the same number of cells.
    func delimiterFollows(_ number: Int, _ cells: Int) -> Bool {
        guard number + 1 < lines.count else { return false }
        let next = lines[number + 1].content
        var cursor = Cursor()
        guard matchContainers(next, &cursor) == stack.count else { return false }
        let first = skipSpaces(next, cursor)
        guard first.index < next.count else { return false }
        if first.column - cursor.column < 4, !isThematicBreak(next, from: first.index) {
            if next[first.index] == ">" { return false }
            if let end = scanBulletEnd(next, from: first.index), end == next.count || isSpace(next[end]) {
                return false
            }
        }
        return delimiterCellCount(next, from: first.index) == cells
    }

    // MARK: Definitions over lines

    /// Whether the text at `from` of the line starts a link reference definition: `[label]: /url "title"`, or
    /// `[label]:` and the destination on the next line. Records the label and what the next line may add.
    mutating func startsDefinition(_ number: Int, from: Int, startsItem: Bool) -> Bool {
        let s = lines[number].content
        if let definition = referenceDefinitionKey(s, from: from, startsItem: startsItem) {
            definedLabels.insert(definition.key)
            pendingDefinition = definition.hasTitle ? .closed : .title
            return true
        }
        guard let key = referenceDefinitionOpeningKey(s, from: from, startsItem: startsItem),
            nextLineIsDestination(number)
        else { return false }
        definedLabels.insert(key)
        pendingDefinition = .destination
        return true
    }

    /// A line after a definition that adds its destination or its title (see `MarkdownKit`, `continueDefinition`).
    /// Returns whether it is one (and has been processed).
    mutating func continuesDefinition(_ number: Int, _ cursor: Cursor, _ stage: PendingDefinition) -> Bool {
        guard let next = definitionPartEnd(number, cursor, stage) else { return false }
        attach(number)
        previousParagraph = false
        pendingDefinition = next
        return true
    }

    /// The next line is the destination of the definition `[label]:` on this line.
    private func nextLineIsDestination(_ number: Int) -> Bool {
        guard number + 1 < lines.count else { return false }
        var cursor = Cursor()
        guard matchContainers(lines[number + 1].content, &cursor) == stack.count else { return false }
        return definitionPartEnd(number + 1, cursor, .destination) != nil
    }

    /// What the line after this one may add when this line (behind `cursor`) is the destination or the title of a
    /// definition, nil when it is not: it has to be text of the paragraph that the definition was, with no `%%`.
    private func definitionPartEnd(_ number: Int, _ cursor: Cursor, _ stage: PendingDefinition) -> PendingDefinition? {
        let s = lines[number].content
        let first = skipSpaces(s, cursor)
        guard first.index < s.count, markers[number].isEmpty else { return nil }
        var next = PendingDefinition.closed
        if stage == .destination {
            guard let line = referenceDestinationLine(s, from: first.index), !isWikiDestination(s, line.range) else {
                return nil
            }
            if !line.hasTitle { next = .title }
        } else if !isReferenceTitleLine(s, from: first.index) {
            return nil
        }
        return continuesParagraph(number, cursor) ? next : nil
    }

    /// The line, which continues all open containers, is plain text after a paragraph line: it starts no block and
    /// is no setext underline.
    private func continuesParagraph(_ number: Int, _ cursor: Cursor) -> Bool {
        let s = lines[number].content
        let first = skipSpaces(s, cursor)
        let i = first.index
        if isFootnoteDefinition(s, i) { return false }
        guard first.column - cursor.column < 4 else { return true }
        if s[i] == ">" || isThematicBreak(s, from: i) || isSetextUnderline(s, at: i) || isHeading(s, at: i) {
            return false
        }
        if opensFence(s, from: i) != nil || startsHTMLComment(s, at: i) { return false }
        if !ignoredMath.contains(number), mathOpening(s, at: i) != nil { return false }
        guard let end = scanBulletEnd(s, from: i), end == s.count || isSpace(s[end]) else { return true }
        // An empty item and an ordered one that does not start with 1 cannot interrupt a paragraph.
        return s[end...].allSatisfy(isSpace) || orderedNumber(s, from: i, end: end).map { $0 != 1 } ?? false
    }
}
